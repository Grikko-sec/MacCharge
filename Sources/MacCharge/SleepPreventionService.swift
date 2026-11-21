import Combine
import Foundation
import IOKit.pwr_mgt

@MainActor
final class SleepPreventionService: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var errorMessage: String?
    private var assertion: IOPMAssertionID?
    private let create: () -> (IOReturn, IOPMAssertionID)
    private let release: (IOPMAssertionID) -> IOReturn
    private let now: () -> Date
    init(now: @escaping () -> Date = Date.init, create: @escaping () -> (IOReturn, IOPMAssertionID) = {
        var identifier: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), "MacCharge · 목표 잔량까지 충전 중" as CFString, &identifier)
        return (result, identifier)
    }, release: @escaping (IOPMAssertionID) -> IOReturn = { IOPMAssertionRelease($0) }) {
        self.now = now
        self.create = create
        self.release = release
    }
    func update(enabled: Bool, snapshot: BatterySnapshot?, status: MonitorStatus, target: Int) {
        let shouldHold = enabled && (0...100).contains(target) &&
            snapshot?.isFresh(at: now()) == true && status == .current && snapshot?.adapterConnected == true &&
            snapshot?.state == .charging && snapshot?.percentage.map { $0 < target } == true
        if !shouldHold { stop(); return }
        guard assertion == nil else { return }
        let (result, identifier) = create()
        guard result == kIOReturnSuccess else {
            errorMessage = "유휴 잠자기 방지를 시작할 수 없습니다. 코드 \(result)"
            return
        }
        assertion = identifier
        isActive = true
        errorMessage = nil
    }
    func stop() {
        guard let assertion else {
            if errorMessage != nil { errorMessage = nil }
            return
        }
        let result = release(assertion)
        guard result == kIOReturnSuccess else {
            errorMessage = "유휴 잠자기 방지를 해제하지 못했습니다. 코드 \(result)"
            return
        }
        self.assertion = nil
        isActive = false
        errorMessage = nil
    }
    isolated deinit { if let assertion { _ = release(assertion) } }
}
