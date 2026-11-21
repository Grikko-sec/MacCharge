import Foundation
import Testing
import MacChargeDischargeIPC
@testable import MacCharge

/// Intentionally allows replies after disconnect to model already-queued XPC callbacks.
@MainActor private final class DelayedDischargeTransport: DischargeTransport {
    var installed = true
    var onDisconnect: (() -> Void)?
    var requests: [DischargeOperation] = []
    var replies: [CheckedContinuation<DischargeReply, Error>] = []
    var disconnects = 0
    func request(_ operation: DischargeOperation) async throws -> DischargeReply {
        guard installed else { throw DischargeClientError.unavailable }
        requests.append(operation)
        return try await withCheckedThrowingContinuation { replies.append($0) }
    }
    func disconnect() { disconnects += 1 }
    func reply(_ value: DischargeReply) { replies.removeFirst().resume(returning: value) }
    func fail(_ error: Error) { replies.removeFirst().resume(throwing: error) }
}
private func dischargeReply(_ phase: String = "idle", verified: Bool = false, target: Int? = nil) -> DischargeReply {
    .init(phase: phase, hardwareVerified: verified, target: target, error: nil)
}

@Test @MainActor func startupStatusReadIsNotCancelledBeforeChargeOwnershipLoads() async throws {
    let transport = DelayedDischargeTransport()
    let recovery = MemoryDischargeRecoveryStore()
    let service = DischargeService(transport: transport, recovery: recovery)
    let refresh = Task { await service.refresh() }
    try await waitForRequests(1, transport)
    service.observe(nil, status: .stopped, ownershipValid: false)
    #expect(transport.disconnects == 0 && service.isBusy)
    #expect(!recovery.pending)
    transport.reply(dischargeReply())
    await refresh.value
    #expect(service.phase == "idle" && !service.hasPendingSession && service.errorMessage == nil)
}

@Test @MainActor func failedReadOnlyStatusDoesNotInventHardwareRecoveryIntent() async throws {
    let transport = DelayedDischargeTransport()
    let recovery = MemoryDischargeRecoveryStore()
    let service = DischargeService(transport: transport, recovery: recovery)
    let refresh = Task { await service.refresh() }
    try await waitForRequests(1, transport)
    transport.fail(DischargeClientError.connection)
    await refresh.value
    #expect(!recovery.pending && service.phase == "idle" && !service.hasPendingSession)
    #expect(service.errorMessage != nil)
}
@MainActor private func waitForRequests(_ count: Int, _ transport: DelayedDischargeTransport) async throws {
    for _ in 0..<1000 {
        if transport.requests.count >= count { return }
        await Task.yield()
    }
    throw DischargeClientError.timeout
}

@Test @MainActor func dischargeCancellationDiscardsLateBeginAndRequiresRecoveryAcknowledgement() async throws {
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore())
    let begin = Task { await service.begin(target: 80, trial: true) }
    try await waitForRequests(1, transport)
    #expect(!(await service.stop()))
    #expect(!service.isBusy && service.phase == "recoveryRequired" && !service.hardwareVerified)
    transport.reply(dischargeReply("verifying", target: 80))
    await begin.value
    #expect(service.phase == "recoveryRequired" && !service.isBusy)
    let refresh = Task { await service.refresh() }
    try await waitForRequests(2, transport)
    transport.reply(dischargeReply())
    await refresh.value
    #expect(service.phase == "idle" && !service.hasPendingSession && service.errorMessage == nil)
}

@Test @MainActor func dischargeUnsafeObservationPreemptsPendingObserverAndNeverRenews() async throws {
    let transport = DelayedDischargeTransport()
    let timestamp = Date(timeIntervalSince1970: 1000)
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore(), now: { timestamp })
    let begin = Task { await service.begin(target: 80, trial: true) }
    try await waitForRequests(1, transport)
    transport.reply(dischargeReply("verifying", target: 80)); await begin.value
    let battery = BatterySnapshot(timestamp: timestamp, percentage: 90)
    service.observe(battery, status: .current, ownershipValid: true)
    try await waitForRequests(2, transport)
    // Sleep can arrive while the observer is suspended awaiting status.
    service.observe(battery, status: .stopped, ownershipValid: true)
    #expect(service.phase == "recoveryRequired" && transport.disconnects == 1)
    transport.reply(dischargeReply("active", verified: true, target: 80))
    for _ in 0..<20 { await Task.yield() }
    #expect(transport.requests == [.begin(80, true), .status])
    #expect(service.phase == "recoveryRequired" && !service.hardwareVerified)
}

@Test @MainActor func dischargeLateOperationCannotClearNewOperationBusyFlag() async throws {
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore())
    let begin = Task { await service.begin(target: 80, trial: true) }
    try await waitForRequests(1, transport)
    service.disconnect()
    let refresh = Task { await service.refresh() }
    try await waitForRequests(2, transport)
    transport.reply(dischargeReply("verifying", target: 80)); await begin.value
    #expect(service.isBusy && service.phase == "recoveryRequired")
    transport.reply(dischargeReply()); await refresh.value
    #expect(!service.isBusy && service.phase == "idle")
}

@Test @MainActor func dischargeTimeoutAndUnexpectedDisconnectInvalidateVerification() async throws {
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore())
    let initial = Task { await service.refresh() }
    try await waitForRequests(1, transport)
    transport.reply(dischargeReply(verified: true)); await initial.value
    #expect(service.hardwareVerified)
    let begin = Task { await service.begin(target: 85, trial: false) }
    try await waitForRequests(2, transport)
    transport.fail(DischargeClientError.timeout); await begin.value
    #expect(!service.hardwareVerified && service.phase == "recoveryRequired" && !service.isBusy)
    #expect(service.errorMessage == DischargeClientError.timeout.localizedDescription)
    let refresh = Task { await service.refresh() }
    try await waitForRequests(3, transport)
    transport.reply(dischargeReply(verified: true)); await refresh.value
    transport.onDisconnect?()
    #expect(!service.hardwareVerified && service.phase == "idle")
}

@Test @MainActor func dischargeFutureSampleAndInvalidReplyFailClosed() async throws {
    let transport = DelayedDischargeTransport()
    let timestamp = Date(timeIntervalSince1970: 1000)
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore(), now: { timestamp })
    let begin = Task { await service.begin(target: 80, trial: true) }
    try await waitForRequests(1, transport)
    transport.reply(dischargeReply("verifying", target: 80)); await begin.value
    let battery = BatterySnapshot(timestamp: timestamp.addingTimeInterval(1), percentage: 90)
    service.observe(battery, status: .current, ownershipValid: true)
    #expect(service.phase == "recoveryRequired" && transport.requests.count == 1)
    let refresh = Task { await service.refresh() }
    try await waitForRequests(2, transport)
    transport.reply(dischargeReply("active", verified: false, target: 80)); await refresh.value
    #expect(service.phase == "recoveryRequired" && !service.hardwareVerified)
}

@Test @MainActor func dischargeUninstalledHelperAndUnverifiedStartNeverSendCommands() async {
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore())
    await service.begin(target: 80, trial: false)
    await service.begin(target: 50, trial: true)
    transport.installed = false
    await service.begin(target: 80, trial: true)
    #expect(transport.requests.isEmpty && service.phase == "idle")
    #expect(!(service.errorMessage ?? "").isEmpty)
}

@Test func dischargeResponseCancellationBeforeContinuationIgnoresLateSuccess() async {
    let response = DischargeResponse()
    response.finish(.failure(CancellationError()))
    do {
        let _: DischargeReply = try await withCheckedThrowingContinuation { continuation in
            response.install(continuation)
            response.finish(.success(dischargeReply()))
        }
        Issue.record("Cancelled response unexpectedly succeeded")
    } catch { #expect(error is CancellationError) }
}


@MainActor final class MemoryDischargeRecoveryStore: DischargeRecoveryStoring {
    var pending = false
    var failSave = false
    func setPending(_ value: Bool) throws {
        if failSave { throw DischargeClientError.recoveryStorage }
        pending = value
    }
}

@Test @MainActor func dischargeRecoveryIntentSurvivesRestartUntilIdleAcknowledgement() async throws {
    let recovery = MemoryDischargeRecoveryStore()
    recovery.pending = true
    let transport = DelayedDischargeTransport()
    transport.installed = false
    let restarted = DischargeService(transport: transport, recovery: recovery)
    #expect(restarted.phase == "recoveryRequired")
    await restarted.begin(target: 80, trial: true)
    #expect(transport.requests.isEmpty)
    #expect(!(await restarted.stop()))
    #expect(recovery.pending && restarted.phase == "recoveryRequired")
    transport.installed = true
    let refresh = Task { await restarted.refresh() }
    try await waitForRequests(1, transport)
    transport.reply(dischargeReply()); await refresh.value
    #expect(!recovery.pending && restarted.phase == "idle")
}

@Test @MainActor func dischargeCannotStartWithoutDurableRecoveryIntent() async {
    let recovery = MemoryDischargeRecoveryStore()
    recovery.failSave = true
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: recovery)
    await service.begin(target: 80, trial: true)
    #expect(transport.requests.isEmpty && !service.hardwareVerified)
    #expect(service.errorMessage == DischargeClientError.recoveryStorage.localizedDescription)
}

@Test @MainActor func failedRecoveryClearDoesNotAcknowledgeIdle() async throws {
    let recovery = MemoryDischargeRecoveryStore(); recovery.pending = true
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: recovery)
    let refresh = Task { await service.refresh() }
    try await waitForRequests(1, transport)
    recovery.failSave = true
    transport.reply(dischargeReply()); await refresh.value
    #expect(recovery.pending && service.phase == "recoveryRequired")
}

@Test @MainActor func pendingInstallationBlocksNewTrialDespiteVerifiedHardware() async throws {
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore())
    let refresh = Task { await service.refresh() }
    try await waitForRequests(1, transport)
    transport.reply(.init(phase: "idle", hardwareVerified: true, target: nil, error: nil, installationPending: true))
    await refresh.value
    await service.begin(target: 80, trial: true)
    #expect(service.installationPending && transport.requests == [.status])
}

@Test @MainActor func legacyHelperCanAcknowledgeRecoveryButCannotStartNewDischarge() async throws {
    let legacy = try JSONDecoder().decode(DischargeReply.self, from: Data("{\"phase\":\"idle\",\"hardwareVerified\":true,\"target\":null,\"error\":null}".utf8))
    let transport = DelayedDischargeTransport()
    let service = DischargeService(transport: transport, recovery: MemoryDischargeRecoveryStore())
    let refresh = Task { await service.refresh() }
    try await waitForRequests(1, transport)
    transport.reply(legacy); await refresh.value
    #expect(service.requiresHelperUpdate && !service.hardwareVerified)
    await service.begin(target: 80, trial: true)
    #expect(transport.requests == [.status])
}

@Test @MainActor func malformedPersistentDischargeIntentFailsClosed() {
    let name = "MacChargeTests.discharge-marker.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("broken", forKey: "dischargeRecoveryRequired")
    let recovery = DischargeRecoveryPreferences(defaults: defaults)
    #expect(recovery.pending)
    defaults.set(false, forKey: "dischargeRecoveryRequired")
    #expect(!recovery.pending)
}
