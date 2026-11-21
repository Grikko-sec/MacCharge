import Combine
import Foundation
import MacChargeDischargeIPC

/// No privilege prompts or hardware access without an explicit installed helper.
/// A cancelled RPC never establishes recovery: only a subsequent helper reply can.
@MainActor final class DischargeService: ObservableObject {
    @Published private(set) var phase = "idle"
    @Published private(set) var hardwareVerified = false
    @Published private(set) var target: Int?
    @Published private(set) var installationPending = false
    @Published private(set) var requiresHelperUpdate = false
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    private let transport: any DischargeTransport
    private let now: () -> Date
    private let recovery: any DischargeRecoveryStoring
    private var lastObservation: Date?
    private var observationTask: Task<Void, Never>?
    private var generation = 0
    private var connected = false

    init(transport: any DischargeTransport = XPCDischargeTransport(),
         recovery: any DischargeRecoveryStoring = DischargeRecoveryPreferences(), now: @escaping () -> Date = Date.init) {
        self.transport = transport; self.recovery = recovery; self.now = now
        if recovery.pending { phase = "recoveryRequired" }
        transport.onDisconnect = { [weak self] in self?.connectionLost() }
    }
    var helperInstalled: Bool { transport.installed }
    var hasPendingSession: Bool { phase != "idle" || isBusy }
    var statusText: String {
        if phase == "recoveryRequired" { return "전원 사용 복원 확인 필요" }
        if !helperInstalled { return "Helper 미설치 · 실제 방전 미검증" }
        if installationPending { return "Helper 설치·업데이트 복구 필요" }
        if requiresHelperUpdate { return "Helper 업데이트 필요 · 새 방전 차단" }
        switch phase {
        case "verifying": return "배터리 전원 사용 확인 중"
        case "active": return "목표 \(target.map(String.init) ?? "N/A")%까지 방전 제어 중"
        default: return hardwareVerified ? "호환성 시험 통과 · 대기 중" : "3초 호환성 시험 필요"
        }
    }
    func begin(target: Int, trial: Bool) async {
        guard !isBusy, !installationPending, !requiresHelperUpdate, phase == "idle", [80, 85, 90, 95].contains(target), trial || hardwareVerified else { return }
        guard helperInstalled else { errorMessage = DischargeClientError.unavailable.localizedDescription; return }
        lastObservation = nil
        await perform(.begin(target, trial))
    }
    @discardableResult func stop() async -> Bool {
        if isBusy {
            disconnect()
            // Invalidation initiates root recovery, but is not its acknowledgement.
            return false
        }
        if phase == "idle" && !connected { return true }
        await perform(.stop)
        return phase == "idle" && errorMessage == nil
    }
    func refresh() async { guard !isBusy, helperInstalled else { return }; await perform(.status) }
    func observe(_ sample: BatterySnapshot?, status: MonitorStatus, ownershipValid: Bool) {
        // A read-only startup status request does not own a hardware change.
        // Begin persists intent before awaiting XPC, so it remains preemptible.
        guard phase != "idle" || recovery.pending else { return }
        let safe = status == .current && ownershipValid && sample?.isFresh(at: now()) == true
        // Safety events preempt a suspended status/renew RPC as well as begin.
        // Never let a queued observer mask sleep or loss of native ownership.
        if !safe {
            disconnect()
            return
        }
        guard !isBusy, observationTask == nil, let sample, lastObservation != sample.timestamp else { return }
        lastObservation = sample.timestamp
        let token = generation
        observationTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.observationTask = nil } }
            await self.perform(.status)
            guard !Task.isCancelled, self.generation == token else { return }
            if self.phase == "verifying" || self.phase == "active" {
                if self.requiresHelperUpdate || self.installationPending { await self.perform(.stop) }
                else { await self.perform(.renew) }
            }
        }
    }
    func disconnect() {
        let uncertain = phase != "idle" || recovery.pending
        generation += 1
        observationTask?.cancel(); observationTask = nil
        transport.disconnect(); connected = false
        isBusy = false; hardwareVerified = false; lastObservation = nil
        if uncertain || recovery.pending {
            try? recovery.setPending(true)
            phase = "recoveryRequired"
            errorMessage = DischargeClientError.connection.localizedDescription
        }
    }
    private func connectionLost() { disconnect() }
    private func perform(_ operation: DischargeOperation) async {
        guard !isBusy else { return }
        isBusy = true; errorMessage = nil
        let token = generation
        defer { if token == generation { isBusy = false } }
        do {
            if case .begin = operation { try recovery.setPending(true) }
            let value = try await transport.request(operation)
            guard token == generation else { return }
            try Task.checkCancellation()
            guard value.isValid else { throw DischargeClientError.invalidReply }
            try recovery.setPending(value.phase != "idle")
            connected = true
            installationPending = value.installationPending == true
            requiresHelperUpdate = value.installationPending == nil
            phase = value.phase; hardwareVerified = value.hardwareVerified && !requiresHelperUpdate; target = value.target; errorMessage = value.error
        } catch {
            guard token == generation else { return }
            disconnect()
            errorMessage = error.localizedDescription
        }
    }
}
