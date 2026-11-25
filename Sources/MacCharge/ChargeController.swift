import Combine
import Foundation

@MainActor
final class ChargeController: ObservableObject {
    @Published private(set) var configuration: NativeChargeConfiguration?
    @Published private(set) var lastReadAt: Date?
    @Published private(set) var isBusy = false
    @Published private(set) var isManaged = false
    @Published private(set) var message = "Not Applied · 상태 확인 중"
    @Published private(set) var errorMessage: String?
    private let backend: any ChargeControlling
    private let preferences: PreferencesService
    private let compatibility: () async -> ChargeCompatibility

    init(backend: any ChargeControlling = NativePowerBackend(), preferences: PreferencesService,
         compatibility: @escaping () async -> ChargeCompatibility) {
        self.backend = backend
        self.preferences = preferences
        self.compatibility = compatibility
    }
    var hasRecoveryRecord: Bool { preferences.controlSession != nil || preferences.hasCorruptRecoveryRecord }
    var requiresOwnershipTakeover: Bool {
        guard let current = configuration, let session = preferences.controlSession,
              !session.needsRecovery else { return false }
        return current != session.expected
    }

    /// Launch and wake never write hardware. Native configuration persists itself;
    /// externally changed settings pause ownership rather than fighting another app.
    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let report = await compatibility()
            record(try await backend.read())
            guard report.competingApps.isEmpty else {
                isManaged = false
                errorMessage = nil
                message = report.summary
                return
            }
            guard !preferences.hasCorruptRecoveryRecord else { throw ChargeControlError.corruptRecovery }
            if let session = preferences.controlSession {
                guard !session.needsRecovery else { throw ChargeControlError.recoveryRequired }
                guard configuration == session.expected else { throw ChargeControlError.externalChange }
                isManaged = true
                message = Self.managedMessage(session.expected)
            } else {
                isManaged = false
                message = "Not Applied"
            }
            errorMessage = nil
        } catch {
            isManaged = false
            errorMessage = error.localizedDescription
            message = "Not Applied · 상태 확인 실패"
        }
    }

    /// Charge stop at the registered limit is device-verified (build 20–24), so the
    /// managed state states the limit rather than a pending-verification caveat.
    static func managedMessage(_ configuration: NativeChargeConfiguration) -> String {
        configuration.enabled ? "충전 제한 적용 중 · \(configuration.limit)%" : "충전 제한 없음 · 100%"
    }

    func apply(limit: Int, takeOverSystemSetting: Bool = false, mayApply: (() -> Bool)? = nil) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        var recovery: ChargeControlSession?
        var originalSession: ChargeControlSession?
        var writeStarted = false
        do {
            try requireApplyPermission(mayApply)
            guard [80, 85, 90, 95, 100].contains(limit) else { throw ChargeControlError.unsupportedLimit }
            try await requireExclusiveAccess()
            try requireApplyPermission(mayApply)
            guard !preferences.hasCorruptRecoveryRecord else { throw ChargeControlError.corruptRecovery }
            let current = try await backend.read()
            record(current)
            try requireApplyPermission(mayApply)
            originalSession = preferences.controlSession
            var original = originalSession?.original ?? current
            if let session = preferences.controlSession {
                guard !session.needsRecovery else { throw ChargeControlError.recoveryRequired }
                if current != session.expected {
                    guard takeOverSystemSetting else { throw ChargeControlError.externalChange }
                    // Explicit user takeover starts a new session. Restore the
                    // newly observed setting, not a stale pre-external value.
                    original = current
                }
            } else if current.enabled && !takeOverSystemSetting {
                throw ChargeControlError.conflict("macOS의 충전 상한 \(current.limit)%가 활성화되어 있습니다. 시스템 배터리 설정에서 해제한 뒤 적용하세요.")
            }
            guard current.isRestorable else {
                throw ChargeControlError.conflict("기존 시스템 상한을 정확히 복원할 수 없어 제어를 차단했습니다.")
            }
            let expected = NativeChargeConfiguration(enabled: limit < 100, limit: limit)
            var session = ChargeControlSession(original: original, expected: expected, needsRecovery: true, previous: current)
            try preferences.persistControlSession(session)
            recovery = session
            try requireApplyPermission(mayApply)
            message = "설정 등록 및 다시 읽기 확인 중…"
            writeStarted = true
            let result = try await backend.write(expected)
            guard result == expected, try await backend.read() == expected else { throw ChargeControlError.verificationFailed }
            session.needsRecovery = false
            try preferences.persistControlSession(session)
            record(result)
            isManaged = true
            var policy = preferences.loadPolicy()
            policy.isEnabled = true
            policy.limit = limit
            preferences.save(policy)
            message = Self.managedMessage(expected)
        } catch {
            isManaged = false
            errorMessage = error is CancellationError ? "충전 설정 변경이 취소되었습니다. 복원 기록을 확인하세요." : error.localizedDescription
            message = "Not Applied · 제어 실패"
            if recovery != nil && !writeStarted {
                // No native write was dispatched. Undo only the prepared journal;
                // never restore hardware just because a pending request stopped.
                do {
                    if let originalSession { try preferences.persistControlSession(originalSession) }
                    else { try preferences.clearControlSession() }
                    message = "설정 변경 취소 · 새 충전 쓰기 없음"
                } catch {
                    message = "설정 변경 취소 · 복원 기록 확인 필요"
                    errorMessage = (errorMessage ?? "") + " 기록 복구 실패: " + error.localizedDescription
                }
            } else if let recovery {
                do {
                    try await requireExclusiveAccess()
                    let current = try await backend.read()
                    record(current)
                    guard recovery.permitsRestoration(from: current) else { throw ChargeControlError.externalChange }
                    let restored = current == recovery.original ? current : try await backend.write(recovery.original)
                    guard restored == recovery.original, try await backend.read() == recovery.original else {
                        throw ChargeControlError.verificationFailed
                    }
                    record(restored)
                    try preferences.clearControlSession()
                    var policy = preferences.loadPolicy()
                    policy.isEnabled = false
                    preferences.save(policy)
                    message = "제어 실패 · 이전 시스템 설정 복원 완료"
                } catch {
                    message = "제어 실패 · 복원 필요"
                    errorMessage = (errorMessage ?? "") + " 복원 실패: " + error.localizedDescription
                }
            }
        }
    }

    /// Disable restores the captured original settings instead of assuming 100%.
    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        guard !preferences.hasCorruptRecoveryRecord else {
            errorMessage = ChargeControlError.corruptRecovery.localizedDescription
            message = "복원 기록 오류 · 시스템 배터리 설정에서 확인하세요"
            return
        }
        guard let session = preferences.controlSession else {
            isManaged = false
            var policy = preferences.loadPolicy()
            policy.isEnabled = false
            preferences.save(policy)
            message = "Not Applied"
            return
        }
        do {
            try await requireExclusiveAccess()
            let current = try await backend.read()
            record(current)
            guard session.permitsRestoration(from: current) else { throw ChargeControlError.externalChange }
            let restored = current == session.original ? current : try await backend.write(session.original)
            guard restored == session.original, try await backend.read() == session.original else {
                throw ChargeControlError.verificationFailed
            }
            record(restored)
            isManaged = false
            try preferences.clearControlSession()
            var policy = preferences.loadPolicy()
            policy.isEnabled = false
            preferences.save(policy)
            message = "Not Applied · 이전 시스템 설정 복원 완료"
        } catch {
            isManaged = false
            message = "복원 필요 · 앱을 삭제하지 마세요"
            errorMessage = error.localizedDescription
        }
    }
    private func requireApplyPermission(_ permission: (() -> Bool)?) throws {
        try Task.checkCancellation()
        guard permission?() ?? true else { throw CancellationError() }
    }
    private func record(_ configuration: NativeChargeConfiguration) {
        self.configuration = configuration
        lastReadAt = Date()
    }
    private func requireExclusiveAccess() async throws {
        let report = await compatibility()
        guard report.competingApps.isEmpty else { throw ChargeControlError.conflict(report.summary) }
        guard report.canApply else { throw ChargeControlError.unsupportedHardware }
    }
}
