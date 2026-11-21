import Combine
import Foundation

struct TopUpSession: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case starting, active, restoreNeeded }
    let returnLimit: Int
    var phase: Phase
    var isValid: Bool { [80, 85, 90, 95].contains(returnLimit) }
}

/// Temporary 100% policy. Retains the controller's original recovery record and
/// returns to the managed limit on a real AC disconnect or an explicit cancel.
@MainActor
final class TopUpService: ObservableObject {
    @Published private(set) var session: TopUpSession?
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    private let controller: ChargeController
    private let preferences: PreferencesService
    private var previousAdapter: Bool?
    private var restoreTask: Task<Void, Never>?
    private var generation = 0
    private var observationsSuspended = false
    private var restoreAfterStart = false
    private let now: () -> Date
    var hasPendingSession: Bool { session != nil || preferences.hasCorruptTopUpRecord }

    init(controller: ChargeController, preferences: PreferencesService, now: @escaping () -> Date = Date.init) {
        self.now = now
        self.controller = controller
        self.preferences = preferences
        session = preferences.topUpSession
        if preferences.hasCorruptTopUpRecord {
            errorMessage = "Top Up 기록을 읽을 수 없습니다. 충전 설정 복원을 먼저 실행하세요."
        } else if let saved = session, saved.phase == .starting {
            update(TopUpSession(returnLimit: saved.returnLimit, phase: .restoreNeeded))
        }
        if let session {
            // A crash after applying 100% can precede restoring the normal
            // requested-policy preference. The journal retains that base limit.
            var policy = preferences.loadPolicy()
            policy.limit = session.returnLimit
            preferences.save(policy)
        }
    }
    var statusText: String {
        guard let session else { return preferences.hasCorruptTopUpRecord ? "복원 기록 확인 필요" : "꺼짐" }
        switch session.phase {
        case .starting: return "100% 상한 설정 중"
        case .active: return "100%까지 충전 · 전원 분리 시 \(session.returnLimit)%로 복원"
        case .restoreNeeded: return "\(session.returnLimit)% 상한 복원 필요"
        }
    }
    func resetObservation() {
        generation += 1
        previousAdapter = nil
        observationsSuspended = true
        restoreAfterStart = false
        restoreTask?.cancel(); restoreTask = nil
    }
    func resumeObservation() {
        observationsSuspended = false
        previousAdapter = nil
    }
    func canStart(policy: ChargePolicy, snapshot: BatterySnapshot?, status: MonitorStatus) -> Bool {
        !observationsSuspended && !hasPendingSession && !isBusy && !controller.isBusy && controller.isManaged &&
        policy.isEnabled && [80, 85, 90, 95].contains(policy.limit) &&
        controller.configuration == NativeChargeConfiguration(enabled: true, limit: policy.limit) &&
        status == .current && snapshot?.adapterConnected == true && snapshot?.percentage != nil
        && snapshot?.isFresh(at: now(), maximumAge: 15) == true
    }
    func start(policy: ChargePolicy, snapshot: BatterySnapshot?, status: MonitorStatus) async {
        guard canStart(policy: policy, snapshot: snapshot, status: status) else {
            errorMessage = "전원을 연결하고 80~95% 상한을 먼저 적용하세요. 최신 배터리 정보와 충돌 없는 상태가 필요합니다."
            return
        }
        guard !Task.isCancelled else { return }
        let token = generation
        isBusy = true
        errorMessage = nil
        defer {
            isBusy = false
            let needsRestore = restoreAfterStart
            restoreAfterStart = false
            if needsRestore, generation == token, !Task.isCancelled, !observationsSuspended,
               let active = session, active.phase == .active,
               update(TopUpSession(returnLimit: active.returnLimit, phase: .restoreNeeded)) {
                scheduleRestoration(generation: token)
            }
        }
        previousAdapter = true
        restoreAfterStart = false
        guard update(TopUpSession(returnLimit: policy.limit, phase: .starting)) else { return }
        await controller.apply(limit: 100, mayApply: {
            self.generation == token && !self.observationsSuspended
        })
        guard generation == token, !Task.isCancelled else {
            preferences.save(ChargePolicy(limit: policy.limit, isEnabled: controller.isManaged))
            guard update(controller.hasRecoveryRecord ? TopUpSession(returnLimit: policy.limit, phase: .restoreNeeded) : nil) else { return }
            errorMessage = "Top Up 처리가 중단되었습니다. 충전 설정을 확인하고 원래 상한을 복원하세요."
            return
        }
        if controller.isManaged && controller.configuration == NativeChargeConfiguration(enabled: false, limit: 100) {
            preferences.save(policy) // Requested normal limit remains separate from temporary 100%.
            update(TopUpSession(returnLimit: policy.limit, phase: .active))
        } else {
            preferences.save(ChargePolicy(limit: policy.limit, isEnabled: controller.isManaged))
            guard update(controller.hasRecoveryRecord ? TopUpSession(returnLimit: policy.limit, phase: .restoreNeeded) : nil) else { return }
            errorMessage = controller.errorMessage ?? "Top Up 적용을 확인할 수 없습니다."
        }
    }
    func observe(_ sample: BatterySnapshot, status: MonitorStatus) {
        guard !observationsSuspended, status == .current, sample.isFresh(at: now(), maximumAge: 15) else { return }
        let previous = previousAdapter
        previousAdapter = sample.adapterConnected
        if isBusy {
            if session?.phase == .starting, sample.adapterConnected == false { restoreAfterStart = true }
            return
        }
        guard let activeSession = session, activeSession.phase == .active else { return }
        if !controller.isBusy, controller.isManaged,
           controller.configuration != NativeChargeConfiguration(enabled: false, limit: 100) {
            guard update(TopUpSession(returnLimit: activeSession.returnLimit, phase: .restoreNeeded)) else { return }
            errorMessage = "마지막 등록값이 임시 100%와 다릅니다. 원래 상한을 확인하고 Top Up 종료를 실행하세요."
            return
        }
        if !controller.isBusy && !controller.isManaged && (controller.lastReadAt != nil || controller.errorMessage != nil) {
            guard update(TopUpSession(returnLimit: activeSession.returnLimit, phase: .restoreNeeded)) else { return }
            errorMessage = controller.errorMessage ?? "충전 제어 소유권을 확인할 수 없습니다. 원래 상한 복원 전에 충전 설정을 확인하세요."
            return
        }
        guard sample.adapterConnected == false else { return }
        guard update(TopUpSession(returnLimit: activeSession.returnLimit, phase: .restoreNeeded)) else { return }
        guard previous == true else {
            // Do not infer a live disconnect from the initial launch sample.
            // Show recovery on launch instead of writing silently.
            errorMessage = "앱이 꺼진 동안 전원이 분리되었습니다. 원래 상한 복원을 실행하세요."
            return
        }
        scheduleRestoration(generation: generation)
    }
    private func scheduleRestoration(generation token: Int) {
        restoreTask = Task { [weak self] in
            guard let self, self.generation == token, !Task.isCancelled, !self.observationsSuspended else { return }
            await self.cancel()
        }
    }
    func cancel() async {
        guard !observationsSuspended, !isBusy, !Task.isCancelled, let session else { return }
        let token = generation
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        guard update(TopUpSession(returnLimit: session.returnLimit, phase: .restoreNeeded)) else { return }
        // A read-only periodic check may already be in flight at unplug.
        for _ in 0..<300 {
            if !controller.isBusy { break }
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { errorMessage = "복원 대기가 중단되었습니다. 원래 상한 복원이 필요합니다."; return }
            guard generation == token else { return }
        }
        guard !controller.isBusy else {
            errorMessage = "충전 설정 처리가 아직 끝나지 않았습니다. 잠시 후 복원을 다시 시도하세요."
            return
        }
        guard generation == token, !Task.isCancelled else { return }
        await controller.refresh()
        guard generation == token, !Task.isCancelled else { return }
        if preferences.controlSession?.needsRecovery == true {
            await controller.restore()
        } else if controller.isManaged && controller.configuration == NativeChargeConfiguration(enabled: true, limit: session.returnLimit) {
            // Activation was interrupted before 100% was applied: no write needed.
        } else if controller.isManaged && controller.configuration == NativeChargeConfiguration(enabled: false, limit: 100) {
            await controller.apply(limit: session.returnLimit, mayApply: {
                self.generation == token && !self.observationsSuspended
            })
        } else {
            errorMessage = controller.errorMessage ?? "다른 제어 또는 외부 변경으로 복원을 중단했습니다. 충전 설정을 확인하세요."
            return
        }
        guard generation == token, !Task.isCancelled else { return }
        if controller.isManaged && controller.configuration == NativeChargeConfiguration(enabled: true, limit: session.returnLimit) {
            preferences.save(ChargePolicy(limit: session.returnLimit, isEnabled: true))
            update(nil)
        } else if !controller.hasRecoveryRecord {
            preferences.save(ChargePolicy(limit: session.returnLimit, isEnabled: false))
            if update(nil) { errorMessage = controller.errorMessage }
        } else {
            errorMessage = controller.errorMessage ?? "원래 상한을 복원하지 못했습니다. 다시 시도하세요."
        }
    }
    /// Called only after the core controller has restored and cleared ownership.
    func clearAfterSystemRestore(allowCorrupt: Bool = false) {
        guard !isBusy, !controller.hasRecoveryRecord, !preferences.hasCorruptTopUpRecord || allowCorrupt else { return }
        guard update(nil) else { return }
        generation += 1
        previousAdapter = nil; restoreAfterStart = false
        restoreTask?.cancel(); restoreTask = nil
        errorMessage = nil
    }
    @discardableResult private func update(_ value: TopUpSession?) -> Bool {
        do {
            if let value { try preferences.persistTopUpSession(value) }
            else { try preferences.clearTopUpSession() }
            session = value
            return true
        } catch {
            if let retained = session ?? preferences.topUpSession {
                session = TopUpSession(returnLimit: retained.returnLimit, phase: .restoreNeeded)
            }
            errorMessage = error.localizedDescription
            return false
        }
    }
}
