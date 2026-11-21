import Foundation

/// The hardware adapter must expose only CHIE's validated one-byte hex_ value.
/// There is deliberately no arbitrary key, path, command, or byte API here.
@MainActor
public protocol DischargeHardware: AnyObject {
    func readAdapterInhibited() throws -> Bool
    func setAdapterInhibited(_ inhibited: Bool) throws
    func readBattery() throws -> DischargeBatteryReading
}
public struct DischargeBatteryReading: Sendable {
    public let percentage: Int?
    public let adapterConnected: Bool?
    public let drawingBatteryPower: Bool
    public let age: TimeInterval
    public init(percentage: Int?, adapterConnected: Bool?, drawingBatteryPower: Bool, age: TimeInterval) {
        self.percentage = percentage; self.adapterConnected = adapterConnected
        self.drawingBatteryPower = drawingBatteryPower; self.age = age
    }
    public init(percentage: Int?, adapterConnected: Bool?, isCharging: Bool?, currentMA: Int?, age: TimeInterval) {
        // AC presence and battery current are independent. Native charge-limit
        // drain and CHIE can draw from the pack while IOPS still labels AC.
        let drawing = isCharging == false && currentMA.map { (-100_000 ... -11).contains($0) } == true
        self.init(percentage: percentage, adapterConnected: adapterConnected, drawingBatteryPower: drawing, age: age)
    }
    public var isFresh: Bool { age.isFinite && age >= 0 && age <= 10 && percentage.map { (0...100).contains($0) } == true }
}
public struct DischargeJournal: Codable, Equatable, Sendable {
    public let version: Int
    public let target: Int
    public init(target: Int) { self.version = 1; self.target = target }
    public var isValid: Bool { version == 1 && [80, 85, 90, 95].contains(target) }
}
@MainActor
public protocol DischargeJournalStore: AnyObject {
    /// Must fail closed on malformed records. Save durably BEFORE inhibiting AC.
    func load() throws -> DischargeJournal?
    func save(_ journal: DischargeJournal) throws
    func clear() throws
}
public enum DischargeMode: Sendable { case compatibilityTrial, discharge }
public enum DischargePhase: String, Sendable { case idle, verifying, active, recoveryRequired }
public enum DischargeFailure: Error, Equatable, LocalizedError {
    case invalidTarget, busy, unsafeStart, staleBattery, leaseExpired, absoluteTimeout
    case verificationFailed, ownershipLost, recoveryRequired, invalidClock, notVerified
    public var errorDescription: String? {
        switch self {
        case .invalidTarget: "검증된 방전 목표는 80·85·90·95%입니다."
        case .busy: "방전 또는 복원이 이미 진행 중입니다."
        case .unsafeStart: "전원을 연결하고 목표보다 높은 최신 배터리 잔량을 확인하세요. 외부 방전 제어가 없어야 합니다."
        case .staleBattery: "최신 배터리 정보를 확인할 수 없어 방전을 중단했습니다."
        case .leaseExpired: "앱 연결 갱신이 끊겨 전원 사용을 복원했습니다."
        case .absoluteTimeout: "최대 방전 시간이 지나 전원 사용을 복원했습니다."
        case .verificationFailed: "배터리 전원 사용을 확인하지 못해 전원 사용을 복원했습니다."
        case .ownershipLost: "외부 제어 변경을 감지했습니다. 방전 제어를 중단합니다."
        case .recoveryRequired: "이전 전원 제어 복원이 필요합니다."
        case .invalidClock: "시간 정보를 확인할 수 없어 방전을 중단합니다."
        case .notVerified: "먼저 3초 제어·복원 호환성 시험을 통과해야 합니다."
        }
    }
}

/// Root-helper state machine, driven by a five-second active-only watchdog.
/// Uptime is used for leases; app-provided samples or timestamps are never trusted.
/// No hardware code runs unless a caller explicitly invokes begin/recover.
@MainActor
public final class DischargeEngine {
    public private(set) var phase: DischargePhase = .idle
    public private(set) var target: Int?
    public private(set) var lastError: String?
    public private(set) var verifiedThisSession = false
    public private(set) var hardwareVerified = false
    private var mode: DischargeMode = .compatibilityTrial
    private let hardware: any DischargeHardware
    private let journal: any DischargeJournalStore
    private let uptime: () -> TimeInterval
    private var startedAt: TimeInterval = 0
    private var lastRenewal: TimeInterval = 0
    private var ownsChange = false
    public init(hardware: any DischargeHardware, journal: any DischargeJournalStore,
                uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.hardware = hardware; self.journal = journal; self.uptime = uptime
    }
    public var needsWatchdog: Bool { phase != .idle }
    /// Connection loss, sleep and control failures revoke permission to auto-start.
    /// A fresh, explicitly requested compatibility trial is required afterwards.
    public func invalidateCompatibility() {
        hardwareVerified = false
        verifiedThisSession = false
    }

    /// Recovery never clears another controller's inhibit without our own journal.
    public func recover() throws {
        guard phase == .idle || phase == .recoveryRequired else { throw DischargeFailure.busy }
        do {
            guard let saved = try journal.load() else {
                if ownsChange { throw DischargeFailure.recoveryRequired }
                phase = .idle; return
            }
            guard saved.isValid else { throw DischargeFailure.recoveryRequired }
            ownsChange = true; target = saved.target; phase = .recoveryRequired
            try stop()
        } catch {
            invalidateCompatibility()
            phase = .recoveryRequired; lastError = error.localizedDescription; throw error
        }
    }
    public func begin(target requested: Int, mode: DischargeMode = .compatibilityTrial) throws {
        let previousError = lastError
        do { try beginValidated(target: requested, mode: mode) }
        catch {
            if phase == .idle || phase == .recoveryRequired {
                invalidateCompatibility()
                if lastError == previousError { lastError = error.localizedDescription }
            }
            throw error
        }
    }
    private func beginValidated(target requested: Int, mode: DischargeMode) throws {
        guard [80, 85, 90, 95].contains(requested) else { throw DischargeFailure.invalidTarget }
        guard phase == .idle else { throw DischargeFailure.busy }
        guard mode == .compatibilityTrial || hardwareVerified else { throw DischargeFailure.notVerified }
        self.mode = mode
        guard try journal.load() == nil else { phase = .recoveryRequired; throw DischargeFailure.recoveryRequired }
        let clock = uptime()
        guard clock.isFinite && clock >= 0 else { throw DischargeFailure.invalidClock }
        let battery = try hardware.readBattery()
        guard battery.isFresh, battery.adapterConnected == true, battery.percentage! > requested,
              try !hardware.readAdapterInhibited() else { throw DischargeFailure.unsafeStart }
        if mode == .compatibilityTrial { invalidateCompatibility() }
        try journal.save(DischargeJournal(target: requested))
        target = requested; ownsChange = true; startedAt = clock; lastRenewal = clock
        phase = .verifying; lastError = nil; verifiedThisSession = false
        do {
            try hardware.setAdapterInhibited(true)
            guard try hardware.readAdapterInhibited() else { throw DischargeFailure.verificationFailed }
        } catch {
            let failure = error
            invalidateCompatibility()
            do { try stop() } catch { lastError = "적용 실패: \(failure.localizedDescription) / 복원 실패: \(error.localizedDescription)"; throw error }
            lastError = failure.localizedDescription; throw failure
        }
    }
    public func renew() throws {
        guard phase == .verifying || phase == .active else { throw DischargeFailure.recoveryRequired }
        // An expired lease cannot be revived by a delayed queued renewal.
        try checkClock()
        lastRenewal = uptime()
    }
    public func tick() throws {
        guard needsWatchdog else { return }
        if phase == .recoveryRequired { try recover(); return }
        do {
            try checkClock()
            guard try hardware.readAdapterInhibited() else {
                // Another controller already released AC. Clear OUR journal only.
                ownsChange = false; phase = .recoveryRequired
                try journal.clear(); phase = .idle; target = nil
                throw DischargeFailure.ownershipLost
            }
            let battery = try hardware.readBattery()
            guard battery.isFresh else { throw DischargeFailure.staleBattery }
            if let target, battery.percentage! <= target { try stop(); return }
            if phase == .verifying, uptime() - startedAt >= 3 {
                guard battery.drawingBatteryPower else { throw DischargeFailure.verificationFailed }
                verifiedThisSession = true
                if mode == .compatibilityTrial {
                    try stop()
                    hardwareVerified = true
                    return
                }
                phase = .active
            }
        } catch {
            let failure = error
            invalidateCompatibility()
            if ownsChange {
                do { try stop() } catch { lastError = "방전 중단: \(failure.localizedDescription) / 복원 실패: \(error.localizedDescription)"; throw error }
            }
            lastError = failure.localizedDescription; throw failure
        }
    }
    /// Call before sleep acknowledgement, connection invalidation, normal quit,
    /// explicit cancel, or removal. A failed restore retains its durable journal.
    public func stop() throws {
        guard ownsChange else { return }
        phase = .recoveryRequired
        do {
            if try hardware.readAdapterInhibited() { try hardware.setAdapterInhibited(false) }
            guard try !hardware.readAdapterInhibited() else { throw DischargeFailure.recoveryRequired }
            try journal.clear()
            ownsChange = false; target = nil; phase = .idle; lastError = nil
        } catch { invalidateCompatibility(); lastError = error.localizedDescription; throw error }
    }
    private func checkClock() throws {
        let clock = uptime()
        let failure: DischargeFailure?
        if !clock.isFinite || clock < lastRenewal || clock < startedAt { failure = .invalidClock }
        else if clock - startedAt >= 4 * 60 * 60 { failure = .absoluteTimeout }
        else if clock - lastRenewal >= 15 { failure = .leaseExpired }
        else { failure = nil }
        if let failure {
            invalidateCompatibility()
            do { try stop() } catch { lastError = "시간 제한 중 복원 실패: \(error.localizedDescription)"; throw error }
            lastError = failure.localizedDescription; throw failure
        }
    }
}
