import Foundation
import Testing
@testable import MacCharge

@MainActor
func managedTopUpFixture() async -> (FakeChargeBackend, PreferencesService, ChargeController, TopUpService) {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    return (backend, preferences, controller, TopUpService(controller: controller, preferences: preferences))
}

@MainActor
@Test func topUpPreservesNormalPolicyAndOriginalRecovery() async {
    let (backend, preferences, controller, topUp) = await managedTopUpFixture()
    let original = preferences.controlSession?.original
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    #expect(topUp.session?.phase == .active)
    #expect(controller.configuration == NativeChargeConfiguration(enabled: false, limit: 100))
    #expect(preferences.loadPolicy().limit == 85)
    #expect(preferences.controlSession?.original == original)
    await topUp.cancel()
    #expect(topUp.session == nil)
    #expect(controller.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
    #expect(preferences.controlSession?.original == original)
    await controller.restore()
    #expect(await backend.configuration == original)
}

@MainActor
@Test func topUpHoldsFullChargeUntilActualDisconnect() async throws {
    let (backend, preferences, controller, topUp) = await managedTopUpFixture()
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    var full = sample(100)
    full.state = .fullyCharged
    topUp.observe(full, status: .current)
    #expect(topUp.session?.phase == .active)
    #expect(await backend.writes.count == 2)
    topUp.observe(sample(100, adapter: false), status: .current)
    try await settle { topUp.session == nil }
    #expect(controller.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
    #expect(await backend.writes.count == 3)
}

@MainActor
@Test func topUpReloadUnpluggedRequiresExplicitRestore() async {
    let (backend, preferences, controller, topUp) = await managedTopUpFixture()
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    let restored = TopUpService(controller: controller, preferences: preferences)
    restored.observe(sample(80, adapter: false), status: .current)
    #expect(restored.session?.phase == .restoreNeeded)
    #expect(await backend.writes.count == 2)
    await restored.cancel()
    #expect(restored.session == nil)
    #expect(await backend.configuration.limit == 85)
}

@MainActor
@Test func topUpWillNotOverwriteExternalChange() async {
    let (backend, preferences, core, topUp) = await managedTopUpFixture()
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    await backend.changeExternally(.init(enabled: true, limit: 95))
    await core.refresh()
    topUp.observe(sample(), status: .current)
    #expect(topUp.session?.phase == .restoreNeeded)
    #expect(await backend.writes.count == 2)
    await topUp.cancel()
    #expect(topUp.session?.phase == .restoreNeeded)
    #expect(topUp.errorMessage != nil)
    #expect(await backend.writes.count == 2)
    #expect(await backend.configuration.limit == 95)
}

@MainActor
@Test func topUpRejectsStaleMissingAndUnpluggedSamples() async {
    let (backend, preferences, _, topUp) = await managedTopUpFixture()
    #expect(!topUp.canStart(policy: preferences.loadPolicy(), snapshot: sample(), status: .failed("error")))
    #expect(!topUp.canStart(policy: preferences.loadPolicy(), snapshot: nil, status: .current))
    let old = BatterySnapshot(timestamp: Date(timeIntervalSinceNow: -60), percentage: 80, state: .notCharging, adapterConnected: true)
    #expect(!topUp.canStart(policy: preferences.loadPolicy(), snapshot: old, status: .current))
    #expect(!topUp.canStart(policy: preferences.loadPolicy(), snapshot: sample(80, adapter: false), status: .current))
    await topUp.start(policy: preferences.loadPolicy(), snapshot: nil, status: .current)
    #expect(topUp.session == nil)
    #expect(await backend.writes.count == 1)
}

@MainActor
@Test func interruptedTopUpBeforeNativeWriteClearsWithoutChangingBase() async throws {
    let (backend, preferences, controller, _) = await managedTopUpFixture()
    try preferences.persistTopUpSession(TopUpSession(returnLimit: 85, phase: .starting))
    let topUp = TopUpService(controller: controller, preferences: preferences)
    #expect(topUp.session?.phase == .restoreNeeded)
    await topUp.cancel()
    #expect(topUp.session == nil)
    #expect(await backend.writes.count == 1)
    #expect(controller.isManaged)
}

@MainActor
@Test func temperatureWarningPersistsAndRequiresFreshMeasuredTemperature() async throws {
    let defaults = UserDefaults(suiteName: "MacChargeTests.\(UUID().uuidString)")!
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    preferences.setTemperatureWarning(enabled: true, threshold: 42)
    let restored = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(restored.temperatureWarningEnabled)
    #expect(restored.temperatureWarningThreshold == 42)
    var hot = sample()
    hot.temperatureCelsius = 43
    let reader = FakeReader([.success(hot), .failure(.unavailable), .success(sample())])
    let monitor = BatteryMonitor(reader: reader, interval: 60, installPowerNotifications: false)
    let model = BatteryViewModel(discharge: testDischargeService(), monitor: monitor, preferences: preferences,
        compatibility: testCompatibility())
    monitor.start()
    try await settle { monitor.status == .current }
    #expect(model.temperatureWarning?.contains("43.0") == true)
    monitor.refresh()
    try await settle { if case .failed = monitor.status { return true }; return false }
    #expect(model.temperatureWarning == nil)
    monitor.refresh()
    try await settle { monitor.status == .current }
    #expect(model.temperatureWarning == nil)
    monitor.stop()
}

@MainActor
@Test func topUpFailedActivationRestoresOriginalAndDoesNotLeaveActiveMode() async {
    let (backend, preferences, controller, topUp) = await managedTopUpFixture()
    await backend.failWrite()
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    #expect(!topUp.hasPendingSession)
    #expect(topUp.errorMessage != nil)
    #expect(!controller.isManaged)
    #expect(!preferences.loadPolicy().isEnabled)
    #expect(preferences.loadPolicy().limit == 85)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
}

@MainActor
@Test func corruptedTopUpBlocksOrdinaryChangesUntilOriginalSettingsRestored() async throws {
    let (backend, preferences, _, _) = await managedTopUpFixture()
    let defaults = UserDefaults(suiteName: "MacChargeTests.\(UUID().uuidString)")!
    let record = try #require(preferences.controlSession)
    defaults.set(try JSONEncoder().encode(record), forKey: "chargeControlSession")
    defaults.set(Data("invalid".utf8), forKey: "topUpSession")
    let corruptPreferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    let core = controller(backend, preferences: corruptPreferences)
    await core.refresh()
    let model = BatteryViewModel(discharge: testDischargeService(), preferences: corruptPreferences,
        compatibility: testCompatibility(), controller: core)
    #expect(model.topUp.hasPendingSession)
    await model.applyLimit()
    #expect(await backend.writes.count == 1)
    await model.restoreChargeSettings()
    #expect(!model.topUp.hasPendingSession)
    #expect(!core.hasRecoveryRecord)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
}

@MainActor
@Test func viewModelPowerNotificationRestoresTopUpOnceWithoutPeriodicRace() async throws {
    let (backend, preferences, core, _) = await managedTopUpFixture()
    let power = NotificationCenter()
    let reader = FakeReader([.success(sample()), .success(sample(80, adapter: false))])
    let monitor = BatteryMonitor(reader: reader, interval: 60, powerCenter: power, installPowerNotifications: false)
    let model = BatteryViewModel(discharge: testDischargeService(), monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: core)
    model.start()
    try await settle { monitor.status == .current && !core.isBusy }
    await model.startTopUp()
    #expect(model.topUp.session?.phase == .active)
    power.post(name: .batteryPowerSourceChanged, object: nil)
    try await settle { model.topUp.session == nil }
    #expect(await backend.writes.count == 3)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
    model.stop()
}

@MainActor
private final class TopUpConflictState { var apps: [String] = [] }

@MainActor
@Test func topUpConflictDefersRestorationAndRetriesWithoutLosingOriginal() async {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let conflict = TopUpConflictState()
    let core = ChargeController(backend: backend, preferences: preferences, compatibility: {
        ChargeCompatibility(nativeSupported: true, competingApps: conflict.apps)
    })
    await core.apply(limit: 85)
    let original = preferences.controlSession?.original
    let topUp = TopUpService(controller: core, preferences: preferences)
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    conflict.apps = ["AlDente"]
    await topUp.cancel()
    #expect(topUp.session?.phase == .restoreNeeded)
    #expect(topUp.errorMessage != nil)
    #expect(await backend.writes.count == 2)
    #expect(preferences.controlSession?.original == original)
    conflict.apps = []
    await topUp.cancel()
    #expect(topUp.session == nil)
    #expect(await backend.configuration.limit == 85)
    #expect(preferences.controlSession?.original == original)
}

@MainActor
@Test func interruptedTopUpAfterHundredPercentWriteRecoversNormalPreferenceWithoutWriting() async throws {
    let (backend, preferences, core, topUp) = await managedTopUpFixture()
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    preferences.save(ChargePolicy(limit: 100, isEnabled: true))
    try preferences.persistTopUpSession(TopUpSession(returnLimit: 85, phase: .starting))
    let recovered = TopUpService(controller: core, preferences: preferences)
    #expect(preferences.loadPolicy().limit == 85)
    #expect(recovered.session?.phase == .restoreNeeded)
    #expect(await backend.writes.count == 2)
    await recovered.cancel()
    #expect(recovered.session == nil)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
}

private actor SuspendedTopUpBackend: ChargeControlling {
    var configuration = NativeChargeConfiguration(enabled: false, limit: 80)
    private var pauseNextRead = false
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var writes: [NativeChargeConfiguration] = []
    var isPaused: Bool { pending != nil }
    func pause() { pauseNextRead = true }
    func resume() { pending?.resume(); pending = nil }
    func read() async -> NativeChargeConfiguration {
        if pauseNextRead {
            pauseNextRead = false
            await withCheckedContinuation { pending = $0 }
        }
        return configuration
    }
    func write(_ value: NativeChargeConfiguration) -> NativeChargeConfiguration {
        writes.append(value); configuration = value; return value
    }
}

@Test @MainActor func cancelledTopUpRestoreWaitDoesNotWriteAfterControllerBecomesAvailable() async throws {
    let backend = SuspendedTopUpBackend()
    let preferences = testPreferences()
    let controller = ChargeController(backend: backend, preferences: preferences,
        compatibility: { ChargeCompatibility(nativeSupported: true) })
    await controller.apply(limit: 85)
    let topUp = TopUpService(controller: controller, preferences: preferences)
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    #expect(topUp.session?.phase == .active)
    let originalWrites = await backend.writes.count
    await backend.pause()
    let reading = Task { await controller.refresh() }
    for _ in 0..<1000 {
        if await backend.isPaused { break }
        await Task.yield()
    }
    guard await backend.isPaused else {
        reading.cancel(); Issue.record("Expected suspended read"); return
    }
    let cancelling = Task { await topUp.cancel() }
    for _ in 0..<1000 {
        if topUp.isBusy { break }
        await Task.yield()
    }
    cancelling.cancel()
    await cancelling.value
    await backend.resume()
    await reading.value
    #expect(await backend.writes.count == originalWrites)
    #expect(topUp.session?.phase == .restoreNeeded && !topUp.isBusy)
    #expect(preferences.topUpSession != nil && preferences.controlSession != nil)
}

@Test @MainActor func unplugDuringTopUpApplyRestoresAfterPendingWriteCompletes() async throws {
    let backend = SuspendedTopUpBackend()
    let preferences = testPreferences()
    let core = ChargeController(backend: backend, preferences: preferences,
        compatibility: { ChargeCompatibility(nativeSupported: true) })
    await core.apply(limit: 85)
    let topUp = TopUpService(controller: core, preferences: preferences)
    await backend.pause()
    let starting = Task { await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current) }
    for _ in 0..<1000 {
        if await backend.isPaused { break }
        await Task.yield()
    }
    #expect(await backend.isPaused)
    topUp.observe(sample(80, adapter: false), status: .current)
    await backend.resume()
    await starting.value
    try await settle { topUp.session == nil }
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
    #expect(await backend.writes.count == 3)
}

@Test @MainActor func failedTopUpIntentPersistenceDoesNotDisturbManagedBaseLimit() async {
    let defaults = UserDefaults(suiteName: "MacChargeTests.\(UUID().uuidString)")!
    let preferences = PreferencesService(defaults: defaults,
        synchronize: { defaults.object(forKey: "topUpSession") == nil }, applyDockVisibility: { _ in })
    let backend = FakeChargeBackend()
    let core = controller(backend, preferences: preferences)
    await core.apply(limit: 85)
    let topUp = TopUpService(controller: core, preferences: preferences)
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    #expect(core.isManaged && !topUp.hasPendingSession)
    #expect(await backend.writes.count == 1)
    #expect(topUp.errorMessage == ChargeControlError.recoveryStorage.localizedDescription)
}

@Test @MainActor func failedTopUpClearRetainsSessionUntilAcknowledgedRetry() async {
    let defaults = UserDefaults(suiteName: "MacChargeTests.\(UUID().uuidString)")!
    var rejectClear = false
    let preferences = PreferencesService(defaults: defaults,
        synchronize: { !(rejectClear && defaults.object(forKey: "topUpSession") == nil) }, applyDockVisibility: { _ in })
    let backend = FakeChargeBackend()
    let core = controller(backend, preferences: preferences)
    await core.apply(limit: 85)
    let topUp = TopUpService(controller: core, preferences: preferences)
    await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current)
    rejectClear = true
    await topUp.cancel()
    #expect(core.isManaged && topUp.hasPendingSession)
    #expect(topUp.session?.phase == .restoreNeeded)
    #expect(topUp.errorMessage == ChargeControlError.recoveryStorage.localizedDescription)
    let count = await backend.writes.count
    rejectClear = false
    await topUp.cancel()
    #expect(!topUp.hasPendingSession && topUp.errorMessage == nil)
    #expect(await backend.writes.count == count)
}

@Test @MainActor func staleActiveTopUpJournalDoesNotClaimHundredPercentWhenBaseAlreadyRestored() async throws {
    let (backend, preferences, core, _) = await managedTopUpFixture()
    // A crash may occur after applying the return limit but before clearing
    // the separate Top Up journal. Startup must reconcile without writing.
    try preferences.persistTopUpSession(TopUpSession(returnLimit: 85, phase: .active))
    let restarted = TopUpService(controller: core, preferences: preferences)
    restarted.observe(sample(), status: .current)
    #expect(restarted.session?.phase == .restoreNeeded)
    #expect(restarted.errorMessage != nil)
    #expect(await backend.writes.count == 1)
    await restarted.cancel()
    #expect(!restarted.hasPendingSession)
    #expect(await backend.writes.count == 1)
}

@Test @MainActor func stopBeforeTopUpWriteKeepsRecoveryWithoutSendingDelayedChange() async throws {
    let backend = SuspendedTopUpBackend()
    let preferences = testPreferences()
    let core = ChargeController(backend: backend, preferences: preferences,
        compatibility: { ChargeCompatibility(nativeSupported: true) })
    await core.apply(limit: 85)
    let topUp = TopUpService(controller: core, preferences: preferences)
    await backend.pause()
    let starting = Task { await topUp.start(policy: preferences.loadPolicy(), snapshot: sample(), status: .current) }
    for _ in 0..<1000 {
        if await backend.isPaused { break }
        await Task.yield()
    }
    #expect(await backend.isPaused)
    topUp.observe(sample(80, adapter: false), status: .current)
    topUp.resetObservation()
    await backend.resume()
    await starting.value
    #expect(topUp.session?.phase == .restoreNeeded)
    #expect(preferences.topUpSession?.phase == .restoreNeeded)
    #expect(await backend.writes.count == 1)
    // Suspended observation must not issue a new restore write.
    await topUp.cancel()
    #expect(await backend.writes.count == 1)
    topUp.resumeObservation()
    await topUp.cancel()
    #expect(!topUp.hasPendingSession)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
}
