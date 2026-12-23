import Foundation
import Testing
@testable import MacCharge

actor FakeChargeBackend: ChargeControlling {
    var configuration: NativeChargeConfiguration
    var writes: [NativeChargeConfiguration] = []
    var reads = 0
    var failNextWrite = false
    var mismatchNextWrite = false
    var mismatchConfiguration = NativeChargeConfiguration(enabled: true, limit: 90)
    init(_ configuration: NativeChargeConfiguration = NativeChargeConfiguration(enabled: false, limit: 80)) {
        self.configuration = configuration
    }
    func read() -> NativeChargeConfiguration { reads += 1; return configuration }
    func write(_ value: NativeChargeConfiguration) throws -> NativeChargeConfiguration {
        writes.append(value)
        if failNextWrite {
            failNextWrite = false
            throw ChargeControlError.verificationFailed
        }
        if mismatchNextWrite {
            mismatchNextWrite = false
            configuration = mismatchConfiguration
            return configuration
        }
        configuration = value
        return value
    }
    func changeExternally(_ value: NativeChargeConfiguration) { configuration = value }
    func failWrite() { failNextWrite = true }
    func mismatchWrite(_ value: NativeChargeConfiguration = .init(enabled: true, limit: 90)) {
        mismatchNextWrite = true; mismatchConfiguration = value
    }
}

@MainActor
func controller(_ backend: FakeChargeBackend, preferences: PreferencesService? = nil,
                report: ChargeCompatibility = ChargeCompatibility(nativeSupported: true)) -> ChargeController {
    ChargeController(backend: backend, preferences: preferences ?? testPreferences(), compatibility: { report })
}

@MainActor
@Test func startupAndWakeRefreshNeverWrite() async {
    let backend = FakeChargeBackend()
    let service = controller(backend)
    await service.refresh()
    await service.refresh()
    #expect(await backend.writes.isEmpty)
    #expect(!service.isManaged)
}

@MainActor
@Test func chargeApplyVerifiesAndRestoresOriginalSettings() async {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    #expect(service.isManaged)
    #expect(service.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
    #expect(preferences.controlSession?.original == NativeChargeConfiguration(enabled: false, limit: 80))
    #expect(preferences.loadPolicy().isEnabled)
    await service.apply(limit: 90)
    #expect(preferences.controlSession?.original.limit == 80)
    await service.restore()
    #expect(!service.isManaged)
    #expect(preferences.controlSession == nil)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
}

@MainActor
@Test func conflictBlocksEveryWrite() async {
    let backend = FakeChargeBackend()
    let service = controller(backend, report: ChargeCompatibility(nativeSupported: true, competingApps: ["AlDente"]))
    await service.apply(limit: 85)
    #expect(await backend.writes.isEmpty)
    #expect(service.errorMessage?.contains("AlDente") == true)
}

@MainActor
@Test func unsupportedLimitsAndHardwareBlockEveryWrite() async {
    let backend = FakeChargeBackend()
    let service = controller(backend)
    for limit in [50, 79, 81, 101] { await service.apply(limit: limit) }
    #expect(await backend.writes.isEmpty)
    let unsupported = controller(backend, report: ChargeCompatibility(nativeSupported: false))
    await unsupported.apply(limit: 80)
    #expect(await backend.writes.isEmpty)
}

@MainActor
@Test func nativeSystemLimitMustNotBeOverwritten() async {
    let backend = FakeChargeBackend(NativeChargeConfiguration(enabled: true, limit: 85))
    let service = controller(backend)
    await service.apply(limit: 90)
    #expect(await backend.writes.isEmpty)
    #expect(service.errorMessage?.contains("macOS") == true)
}

@MainActor
@Test func failedWriteRollsBackAndClearsOwnership() async {
    let backend = FakeChargeBackend()
    await backend.failWrite()
    let preferences = testPreferences()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    #expect(!service.isManaged)
    #expect(preferences.controlSession == nil)
    #expect(service.message.contains("복원 완료"))
    #expect(await backend.writes.count == 1) // It never changed; avoid a redundant restore write.
}

@MainActor
@Test func readBackMismatchRollsBack() async {
    let backend = FakeChargeBackend()
    await backend.mismatchWrite(.init(enabled: false, limit: 85)) // Known partial native write.
    let service = controller(backend)
    await service.apply(limit: 85)
    #expect(!service.isManaged)
    #expect(service.errorMessage != nil)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
}

@MainActor
@Test func externallyChangedConfigurationIsNotOverwritten() async {
    let backend = FakeChargeBackend()
    let service = controller(backend)
    await service.apply(limit: 85)
    await backend.changeExternally(NativeChargeConfiguration(enabled: true, limit: 95))
    await service.refresh()
    #expect(!service.isManaged)
    await service.restore()
    #expect(await backend.writes.count == 1)
    #expect(service.hasRecoveryRecord)
    #expect(service.errorMessage?.contains("다른 앱") == true)
}

@MainActor
@Test func persistedOwnershipRecoversWithoutWriting() async {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let first = controller(backend, preferences: preferences)
    await first.apply(limit: 85)
    let restored = controller(backend, preferences: preferences)
    await restored.refresh()
    #expect(restored.isManaged)
    #expect(await backend.writes.count == 1)
}

@MainActor
@Test func explicitTakeoverAfterExternalChangeStartsANewRestorableSession() async {
    for external in [NativeChargeConfiguration(enabled: false, limit: 100),
                     NativeChargeConfiguration(enabled: true, limit: 95)] {
        let backend = FakeChargeBackend()
        let preferences = testPreferences()
        let service = controller(backend, preferences: preferences)
        await service.apply(limit: 80)
        await backend.changeExternally(external)
        // Relaunch must detect the change without silently undoing it.
        let relaunched = controller(backend, preferences: preferences)
        await relaunched.refresh()
        #expect(relaunched.requiresOwnershipTakeover)
        #expect(!relaunched.isManaged)
        await relaunched.apply(limit: 80)
        #expect(await backend.writes.count == 1)
        let model = BatteryViewModel(preferences: preferences,
            compatibility: testCompatibility(), controller: relaunched)
        #expect(model.requiresSystemSettingTakeover)
        await model.applyLimit(takeOverSystemSetting: model.requiresSystemSettingTakeover)
        #expect(relaunched.isManaged && !relaunched.requiresOwnershipTakeover)
        #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 80))
        #expect(preferences.controlSession?.original == external)
        await relaunched.restore()
        #expect(await backend.configuration == external)
        #expect(!relaunched.hasRecoveryRecord)
    }
}

@MainActor
@Test func explicitTakeoverStillBlocksCompetingAppsAndInterruptedWrites() async throws {
    let preferences = testPreferences()
    try preferences.persistControlSession(ChargeControlSession(original: .init(enabled: false, limit: 100),
        expected: .init(enabled: true, limit: 80), needsRecovery: true))
    let backend = FakeChargeBackend(.init(enabled: false, limit: 100))
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 80, takeOverSystemSetting: true)
    #expect(await backend.writes.isEmpty)
    #expect(preferences.controlSession?.needsRecovery == true)
    let competing = controller(backend, preferences: preferences,
        report: ChargeCompatibility(nativeSupported: true, competingApps: ["AlDente"]))
    await competing.apply(limit: 80, takeOverSystemSetting: true)
    #expect(await backend.writes.isEmpty)
    #expect(competing.errorMessage?.contains("AlDente") == true)
}

@MainActor
@Test func corruptRecoveryRecordBlocksControl() async {
    let defaults = isolatedDefaults()
    defaults.set(Data("broken record".utf8), forKey: "chargeControlSession")
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    let backend = FakeChargeBackend()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    await service.restore()
    #expect(await backend.writes.isEmpty)
    #expect(service.errorMessage?.contains("복원 기록") == true)
    #expect(preferences.hasCorruptRecoveryRecord)
}

@MainActor
@Test func interruptedTransactionCanRestoreKnownIntermediateState() async throws {
    let preferences = testPreferences()
    try preferences.persistControlSession(ChargeControlSession(
        original: NativeChargeConfiguration(enabled: false, limit: 80),
        expected: NativeChargeConfiguration(enabled: true, limit: 85), needsRecovery: true))
    let backend = FakeChargeBackend(NativeChargeConfiguration(enabled: true, limit: 80))
    let service = controller(backend, preferences: preferences)
    await service.refresh()
    #expect(!service.isManaged)
    #expect(await backend.writes.isEmpty)
    await service.restore()
    #expect(preferences.controlSession == nil)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
}

@MainActor
@Test func hundredPercentUsesNativeDisableAndRestoresOwnedOriginal() async {
    let original = NativeChargeConfiguration(enabled: true, limit: 80)
    let backend = FakeChargeBackend(original)
    let preferences = testPreferences()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 100, takeOverSystemSetting: true)
    #expect(service.isManaged)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 100))
    #expect(preferences.controlSession?.original == original)
    await service.restore()
    #expect(await backend.configuration == original)
    #expect(preferences.controlSession == nil)
}

@MainActor
@Test func semanticallyInvalidAndWrongTypeRecoveryRecordsBlockWrites() async throws {
    let invalid = [
        ChargeControlSession(original: .init(enabled: false, limit: 79), expected: .init(enabled: true, limit: 85)),
        ChargeControlSession(original: .init(enabled: true, limit: 100), expected: .init(enabled: true, limit: 85)),
        ChargeControlSession(original: .init(enabled: false, limit: 80), expected: .init(enabled: true, limit: 100)),
        ChargeControlSession(original: .init(supported: false, enabled: false, limit: 80), expected: .init(enabled: true, limit: 85))
    ]
    var records: [Any] = try invalid.map { try JSONEncoder().encode($0) }
    records.append("not data")
    for record in records {
        let defaults = isolatedDefaults()
        defaults.set(record, forKey: "chargeControlSession")
        let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
        let backend = FakeChargeBackend()
        let service = controller(backend, preferences: preferences)
        #expect(preferences.hasCorruptRecoveryRecord)
        #expect(service.hasRecoveryRecord)
        await service.apply(limit: 85)
        await service.restore()
        #expect(await backend.writes.isEmpty)
        #expect(service.errorMessage?.contains("복원 기록") == true)
        #expect(defaults.object(forKey: "chargeControlSession") != nil)
    }
}

@MainActor
@Test func disableWithoutOwnershipClearsOnlyRequestedPolicy() async {
    let preferences = testPreferences()
    preferences.save(ChargePolicy(limit: 90, isEnabled: true))
    let backend = FakeChargeBackend(.init(enabled: true, limit: 85))
    let service = controller(backend, preferences: preferences)
    await service.restore()
    #expect(!preferences.loadPolicy().isEnabled)
    #expect(preferences.loadPolicy().limit == 90)
    #expect(await backend.writes.isEmpty)
    #expect(await backend.configuration.limit == 85)
}

@MainActor
@Test func conflictRefreshReplacesPreviousError() async {
    let backend = FakeChargeBackend()
    let service = controller(backend, report: ChargeCompatibility(nativeSupported: true, competingApps: ["AlDente"]))
    await service.apply(limit: 79)
    #expect(service.errorMessage != nil)
    await service.refresh()
    #expect(service.errorMessage == nil)
    #expect(service.message.contains("AlDente"))
    #expect(await backend.writes.isEmpty)
}

@MainActor
final class ControlTestClock {
    var date = Date(timeIntervalSince1970: 1_000)
}

@MainActor
@Test func periodicAndAdapterChecksDetectExternalChangesWithoutWriting() async throws {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    let reader = FakeReader([.success(sample()), .success(sample(81)), .success(sample(82)), .success(sample(82, adapter: false))])
    let monitor = BatteryMonitor(reader: reader, interval: 60, installPowerNotifications: false)
    let clock = ControlTestClock()
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller,
        controlRefreshInterval: 60, now: { clock.date })
    model.start()
    try await settle { monitor.status == .current && !controller.isBusy }
    // Let the coalesced start task complete before testing throttling.
    await Task.yield()
    let baseline = await backend.reads
    await backend.changeExternally(.init(enabled: true, limit: 95))
    clock.date += 30
    monitor.refresh()
    try await settle { monitor.snapshot?.percentage == 81 }
    try await Task.sleep(for: .milliseconds(20))
    #expect(await backend.reads == baseline)
    clock.date += 31
    monitor.refresh()
    try await settle { controller.errorMessage?.contains("다른 앱") == true }
    #expect(!controller.isManaged)
    #expect(await backend.reads == baseline + 1)
    let afterPeriodic = await backend.reads
    monitor.refresh()
    try await settle { monitor.snapshot?.adapterConnected == false }
    try await Task.sleep(for: .milliseconds(20))
    #expect(await backend.reads == afterPeriodic + 1)
    #expect(await backend.writes.count == 1) // only explicit initial apply
    model.stop()
}

@MainActor
@Test func inconsistentNativeConfigurationIsNeverCapturedOrWritten() async {
    let backend = FakeChargeBackend(.init(enabled: true, limit: 100))
    let preferences = testPreferences()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85, takeOverSystemSetting: true)
    #expect(await backend.writes.isEmpty)
    #expect(!service.hasRecoveryRecord)
    #expect(service.errorMessage?.contains("복원") == true)
}

@MainActor
@Test func dashboardKeepsRequestedAndLastReadLimitsSeparate() async {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    let model = BatteryViewModel(preferences: preferences,
        compatibility: testCompatibility(), controller: controller)
    model.setLimit(90)
    #expect(model.policy.limit == 90)
    #expect(model.nativeLimitText == "85% · 켜짐")
    #expect(model.hasPendingLimit)
    #expect(model.policyStatusText.contains("Not Applied"))
    #expect(model.controlReadText != "N/A")
    await model.refreshAll()
    #expect(await backend.writes.count == 1)
    #expect(model.policy.limit == 90)
    #expect(model.nativeLimitText == "85% · 켜짐")
}

@Test func nativeBackendRejectsInvalidConfigurationBeforeLaunchingTool() async {
    let backend = NativePowerBackend(toolURL: URL(fileURLWithPath: "/nonexistent/MacChargePower"))
    for value in [NativeChargeConfiguration(enabled: true, limit: 100),
                  NativeChargeConfiguration(supported: false, enabled: true, limit: 85)] {
        do {
            _ = try await backend.write(value)
            Issue.record("Invalid native configuration was accepted")
        } catch ChargeControlError.invalidConfiguration {
            // Validated before any process is launched or native API is called.
        } catch { Issue.record("Unexpected error: \(error)") }
    }
}

@MainActor @Test func failedApplyPreservesUnknownThirdConfigurationInsteadOfRollingItBack() async {
    let backend = FakeChargeBackend()
    await backend.mismatchWrite()
    let service = controller(backend)
    await service.apply(limit: 85)
    #expect(await backend.writes.count == 1)
    #expect(await backend.configuration.limit == 90)
    #expect(service.hasRecoveryRecord && !service.isManaged)
}

@MainActor @Test func unsupportedOriginalConfigurationIsRejectedBeforeWriting() async {
    let backend = FakeChargeBackend(.init(supported: false, enabled: false, limit: 80))
    let service = controller(backend)
    await service.apply(limit: 85)
    #expect(await backend.writes.isEmpty)
    #expect(!service.hasRecoveryRecord && !service.isManaged)
}

@MainActor @Test func failedRecoveryPersistencePreventsNativeWrite() async {
    let defaults = isolatedDefaults()
    let preferences = PreferencesService(defaults: defaults, synchronize: { false }, applyDockVisibility: { _ in })
    let backend = FakeChargeBackend()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    #expect(await backend.writes.isEmpty)
    #expect(!service.isManaged && !service.hasRecoveryRecord)
    #expect(service.errorMessage == ChargeControlError.recoveryStorage.localizedDescription)
}

@MainActor @Test func failedRecoveryClearRetainsRecordAndRetryAvoidsRedundantHardwareWrite() async {
    let defaults = isolatedDefaults()
    var canSynchronize = true
    let preferences = PreferencesService(defaults: defaults, synchronize: { canSynchronize }, applyDockVisibility: { _ in })
    let backend = FakeChargeBackend()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    #expect(service.isManaged)
    canSynchronize = false
    await service.restore()
    #expect(service.hasRecoveryRecord && !service.isManaged)
    #expect(service.errorMessage == ChargeControlError.recoveryStorage.localizedDescription)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
    canSynchronize = true
    await service.restore()
    #expect(!service.hasRecoveryRecord && service.errorMessage == nil)
    #expect(await backend.writes.count == 2)
}

@MainActor @Test func interruptedSecondApplyCanRestoreFromThePreviousManagedLimit() async throws {
    let preferences = testPreferences()
    let original = NativeChargeConfiguration(enabled: false, limit: 80)
    let previous = NativeChargeConfiguration(enabled: true, limit: 85)
    try preferences.persistControlSession(ChargeControlSession(original: original,
        expected: .init(enabled: true, limit: 90), needsRecovery: true, previous: previous))
    let backend = FakeChargeBackend(previous)
    let service = controller(backend, preferences: preferences)
    await service.refresh()
    #expect(!service.isManaged && service.hasRecoveryRecord)
    await service.restore()
    #expect(!service.hasRecoveryRecord)
    #expect(await backend.configuration == original)
}

@Test func legacyChargeRecoveryRecordDecodesWithoutPreviousField() throws {
    let data = Data("{\"original\":{\"supported\":true,\"enabled\":false,\"limit\":80},\"expected\":{\"supported\":true,\"enabled\":true,\"limit\":85},\"needsRecovery\":true}".utf8)
    let session = try JSONDecoder().decode(ChargeControlSession.self, from: data)
    #expect(session.previous == nil && session.isValid)
    #expect(session.permitsRestoration(from: .init(enabled: false, limit: 85)))
    #expect(!session.permitsRestoration(from: .init(supported: false, enabled: false, limit: 80)))
}

@MainActor @Test func alreadyCancelledApplyDoesNotSendANewNativeChange() async {
    let backend = FakeChargeBackend()
    let service = controller(backend)
    let applying = Task { await service.apply(limit: 85) }
    applying.cancel()
    await applying.value
    #expect(await backend.writes.isEmpty)
    #expect(!service.hasRecoveryRecord && !service.isManaged)
}

@MainActor @Test func cancellationAfterJournalPreparationRestoresOnlyThePreviousJournal() async {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    let originalJournal = preferences.controlSession
    var sawPreparedJournal = false
    await service.apply(limit: 90, mayApply: {
        if preferences.controlSession?.expected.limit == 90 {
            sawPreparedJournal = true
            return false
        }
        return true
    })
    #expect(sawPreparedJournal)
    #expect(await backend.writes.count == 1)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 85))
    #expect(preferences.controlSession == originalJournal)
    #expect(preferences.loadPolicy().limit == 85)
}

@MainActor @Test func failedJournalUndoAfterCancellationKeepsRecoverablePreviousValue() async {
    let defaults = isolatedDefaults()
    var canSynchronize = true
    let preferences = PreferencesService(defaults: defaults, synchronize: { canSynchronize }, applyDockVisibility: { _ in })
    let backend = FakeChargeBackend()
    let service = controller(backend, preferences: preferences)
    await service.apply(limit: 85)
    await service.apply(limit: 90, mayApply: {
        if preferences.controlSession?.expected.limit == 90 {
            canSynchronize = false
            return false
        }
        return true
    })
    #expect(await backend.writes.count == 1)
    #expect(service.hasRecoveryRecord && preferences.controlSession?.needsRecovery == true)
    #expect(preferences.controlSession?.previous == NativeChargeConfiguration(enabled: true, limit: 85))
    canSynchronize = true
    await service.restore()
    #expect(!service.hasRecoveryRecord)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 80))
}

@Test func osUpdateCheckFlagsOnlyUnreadableControlOrAChangedOwnedLimit() {
    let managed = NativeChargeConfiguration(enabled: true, limit: 80)
    let session = ChargeControlSession(original: .init(enabled: false, limit: 100), expected: managed)
    #expect(OSUpdateCheck.evaluate(configuration: nil, session: session) == .controlUnavailable)
    #expect(OSUpdateCheck.evaluate(configuration: nil, session: nil) == .controlUnavailable)
    #expect(OSUpdateCheck.evaluate(configuration: managed, session: session) == nil)
    #expect(OSUpdateCheck.evaluate(configuration: .init(enabled: false, limit: 100), session: session) == .limitChanged(expected: 80))
    // Never applied by MacCharge, or recovery pending: nothing owned to compare.
    #expect(OSUpdateCheck.evaluate(configuration: .init(enabled: false, limit: 100), session: nil) == nil)
    var recovering = session; recovering.needsRecovery = true
    #expect(OSUpdateCheck.evaluate(configuration: .init(enabled: false, limit: 100), session: recovering) == nil)
}

@MainActor
@Test func osUpdateNotifiesOncePerVersionAndClearsWhenResolvedWithoutWriting() async throws {
    let backend = FakeChargeBackend()
    let defaults = isolatedDefaults()
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 80)
    preferences.markOSVersionChecked("macOS 27.2.1")
    // The update reset the native limit.
    await backend.changeExternally(.init(enabled: false, limit: 100))
    var notified: [OSUpdateCheck.Finding] = []
    let clock = ControlTestClock()
    func makeModel(_ version: String) -> BatteryViewModel {
        BatteryViewModel(
            monitor: BatteryMonitor(reader: FakeReader([.success(sample()), .success(sample())]), interval: 60,
                                    installPowerNotifications: false),
            preferences: preferences, compatibility: testCompatibility(), controller: controller,
            controlRefreshInterval: 60, now: { clock.date }, osVersion: version, notifyOSUpdate: { notified.append($0) })
    }
    let writes = await backend.writes.count
    let model = makeModel("macOS 27.3")
    model.start()
    try await settle { model.osUpdateFinding != nil }
    #expect(notified == [.limitChanged(expected: 80)])
    #expect(preferences.lastCheckedOSVersion == "macOS 27.3")
    #expect(model.warnings.contains { $0.contains("80% 제한") })
    #expect(await backend.writes.count == writes) // never rewrites on its own
    // The user re-applies; the next periodic read clears the warning silently.
    await backend.changeExternally(.init(enabled: true, limit: 80))
    clock.date += 61
    model.monitor.refresh()
    try await settle { model.osUpdateFinding == nil }
    #expect(notified.count == 1)
    model.stop()
    // Same version on the next launch: no repeat notification.
    let relaunched = makeModel("macOS 27.3")
    relaunched.start()
    try await settle { relaunched.monitor.status == .current && !controller.isBusy }
    try await Task.sleep(for: .milliseconds(50))
    #expect(notified.count == 1)
    relaunched.stop()
}

@MainActor
@Test func popoverEditsAutoApplyOnceWithTheFinalValue() async throws {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 80)
    let compatibility = testCompatibility()
    _ = await compatibility.refresh()
    let model = BatteryViewModel(
        monitor: BatteryMonitor(reader: FakeReader([.success(sample())]), interval: 60, installPowerNotifications: false),
        preferences: preferences, compatibility: compatibility, controller: controller)
    model.start()
    try await settle { model.monitor.status == .current && !controller.isBusy }
    let before = await backend.writes.count
    for value in [85, 90, 95, 90] { model.setLimitAndApplySoon(value, after: .milliseconds(80)) }
    try await settle { controller.configuration?.limit == 90 && !controller.isBusy }
    try await Task.sleep(for: .milliseconds(150))
    #expect(await backend.writes == Array(await backend.writes.prefix(before)) + [.init(enabled: true, limit: 90)])
    // Re-selecting the registered value does not rewrite hardware.
    model.setLimitAndApplySoon(90, after: .milliseconds(20))
    try await Task.sleep(for: .milliseconds(150))
    #expect(await backend.writes.count == before + 1)
    model.stop()
}

@MainActor
@Test func popoverEditsNeverAutoTakeOverAnExternalSetting() async throws {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 80)
    await backend.changeExternally(.init(enabled: true, limit: 95))
    let compatibility = testCompatibility()
    _ = await compatibility.refresh()
    let model = BatteryViewModel(
        monitor: BatteryMonitor(reader: FakeReader([.success(sample())]), interval: 60, installPowerNotifications: false),
        preferences: preferences, compatibility: compatibility, controller: controller)
    model.start()
    try await settle { controller.errorMessage != nil && !controller.isBusy }
    #expect(model.requiresSystemSettingTakeover)
    let before = await backend.writes.count
    model.setLimitAndApplySoon(85, after: .milliseconds(20))
    try await Task.sleep(for: .milliseconds(150))
    #expect(await backend.writes.count == before)
    model.stop()
}

@MainActor
@Test func chargeBehaviorDescribesWhatMacOSDoesNext() async throws {
    var made = 0.0
    func reading(_ percent: Int, _ state: ChargeState, adapter: Bool = true, current: Int = 0) -> BatterySnapshot {
        made += 0.001 // distinct timestamps so each sample's arrival is observable
        return BatterySnapshot(timestamp: Date().addingTimeInterval(made), percentage: percent, state: state,
                               adapterConnected: adapter, currentMA: current)
    }
    let cases: [(BatterySnapshot, String?)] = [
        (reading(80, .notCharging), "곧 85%까지 충전 (최대 약 1분)"),
        (reading(84, .notCharging), "곧 85%까지 충전 (최대 약 1분)"),
        (reading(82, .charging, current: 3000), "85%까지 충전 중"),
        (reading(85, .notCharging), "상한 85% 도달 · 충전 중지"),
        (reading(88, .notCharging, current: -1300), "상한 85%까지 배터리 사용 중"),
        (reading(83, .discharging, adapter: false, current: -900), "배터리 사용 중 · 연결하면 85%까지 충전"),
        (reading(90, .charging, current: 3000), "macOS 보정 충전 중 · 100%까지"),
        (reading(100, .fullyCharged, current: 500), "100% 충전 완료 · 이후 85%로 관리"),
    ]
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: FakeReader(cases.map { .success($0.0) }), interval: 60, powerCenter: power,
                                 installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller)
    model.start()
    #expect(model.appliedLimit == 85)
    for (index, (snapshot, expected)) in cases.enumerated() {
        if index > 0 { power.post(name: .batteryPowerSourceChanged, object: nil) }
        try await settle { monitor.snapshot?.timestamp == snapshot.timestamp }
        #expect(model.chargeBehaviorText == expected, "case \(index)")
    }
    model.stop()
    // Unlimited (100% / released): no marker and no behavior line.
    await controller.apply(limit: 100)
    #expect(model.appliedLimit == nil)
    #expect(model.chargeBehaviorText == nil)
}

@MainActor
@Test func popoverStepsStayOnTheNativeGridAndApply() async throws {
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    let compatibility = testCompatibility()
    _ = await compatibility.refresh()
    let model = BatteryViewModel(
        monitor: BatteryMonitor(reader: FakeReader([.success(sample())]), interval: 60, installPowerNotifications: false),
        preferences: preferences, compatibility: compatibility, controller: controller)
    model.start()
    try await settle { model.monitor.status == .current && !controller.isBusy }
    model.stepLimit(by: -5)
    #expect(model.policy.limit == 80)
    model.stepLimit(by: -5)
    #expect(model.policy.limit == 80) // floor of the native grid
    try await settle { controller.configuration?.limit == 80 && !controller.isBusy }
    model.setLimit(50) // legacy off-grid value steps from the 80% floor
    model.stepLimit(by: 5)
    #expect(model.policy.limit == 85)
    model.stop()
}

@MainActor
@Test func managedStateStatesTheRegisteredLimit() async {
    let backend = FakeChargeBackend()
    let controller = controller(backend)
    await controller.apply(limit: 80)
    #expect(controller.message == "충전 제한 적용 중 · 80%")
    await controller.refresh()
    #expect(controller.message == "충전 제한 적용 중 · 80%")
    await controller.apply(limit: 100)
    #expect(controller.message == "충전 제한 없음 · 100%")
}

@MainActor
@Test func chargerStartWindowShowsChargingOnlyBelowLimit() async throws {
    let start = Date()
    func reading(_ at: TimeInterval, _ percent: Int, _ state: ChargeState, adapter: Bool = true) -> BatterySnapshot {
        BatterySnapshot(timestamp: start.addingTimeInterval(at), percentage: percent, state: state, adapterConnected: adapter)
    }
    let cases: [(BatterySnapshot, Bool, String)] = [
        (reading(0, 77, .discharging, adapter: false), false, "방전 중"),
        (reading(1, 77, .notCharging), true, "충전 중"),        // chip still holding after attach
        (reading(60, 77, .notCharging), true, "충전 중"),
        (reading(95, 77, .notCharging), false, "충전 중지"),    // window over: report what hardware does
        (reading(96, 77, .charging), true, "충전 중"),
        (reading(100, 85, .discharging, adapter: false), false, "방전 중"),
        (reading(101, 85, .notCharging), false, "충전 중지"),   // at the limit macOS will not charge
    ]
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: FakeReader(cases.map { .success($0.0) }), interval: 60, powerCenter: power,
                                 installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller)
    model.start()
    for (index, (snapshot, charging, text)) in cases.enumerated() {
        if index > 0 { power.post(name: .batteryPowerSourceChanged, object: nil) }
        try await settle { monitor.snapshot?.timestamp == snapshot.timestamp }
        #expect(model.displaysCharging == charging, "case \(index)")
        #expect(model.actualStateText == text, "case \(index)")
    }
    model.stop()
}

@MainActor
@Test func calibrationRequestOverridesTheLimitTextAndAlertsOnce() async throws {
    let start = Date()
    func reading(_ at: TimeInterval, _ percent: Int, _ state: ChargeState, calibration: Bool?) -> BatterySnapshot {
        var value = BatterySnapshot(timestamp: start.addingTimeInterval(at), percentage: percent, state: state, adapterConnected: true)
        value.calibrationRequested = calibration
        return value
    }
    // (sample, behavior text, shows charging, calibrating)
    let cases: [(BatterySnapshot, String, Bool, Bool)] = [
        (reading(0, 85, .notCharging, calibration: false), "상한 85% 도달 · 충전 중지", false, false),
        (reading(1, 85, .notCharging, calibration: true), "곧 100%까지 macOS 보정 충전 (최대 약 1분)", false, true),
        (reading(60, 85, .charging, calibration: true), "macOS 보정 충전 중 · 100%까지", true, true),
        (reading(70, 92, .charging, calibration: true), "macOS 보정 충전 중 · 100%까지", true, true),
        (reading(80, 100, .fullyCharged, calibration: true), "100% 충전 완료 · 이후 85%로 관리", false, false),
        (reading(90, 100, .fullyCharged, calibration: false), "100% 충전 완료 · 이후 85%로 관리", false, false),
        (reading(95, 85, .notCharging, calibration: true), "곧 100%까지 macOS 보정 충전 (최대 약 1분)", false, true),
        // Without the signal, charging at the limit is the normal limit charge.
        (reading(99, 84, .charging, calibration: nil), "85%까지 충전 중", true, false),
    ]
    let backend = FakeChargeBackend()
    let preferences = testPreferences()
    let controller = controller(backend, preferences: preferences)
    await controller.apply(limit: 85)
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: FakeReader(cases.map { .success($0.0) }), interval: 60, powerCenter: power,
                                 installPowerNotifications: false)
    var alerts: [Int] = []
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller, notifyCalibration: { alerts.append($0) })
    model.start()
    for (index, (snapshot, text, charging, calibrating)) in cases.enumerated() {
        if index > 0 { power.post(name: .batteryPowerSourceChanged, object: nil) }
        try await settle { monitor.snapshot?.timestamp == snapshot.timestamp }
        #expect(model.chargeBehaviorText == text, "case \(index)")
        #expect(model.displaysCharging == charging, "case \(index)")
        #expect(model.isCalibrating == calibrating, "case \(index)")
    }
    // One alert per request: re-armed only after powerd cleared it (case 5).
    #expect(alerts == [85, 85])
    model.stop()
}

@MainActor
@Test func shortcutAppliesOnTheNativeGridAndNeverTakesOver() async throws {
    func model(_ backend: FakeChargeBackend) -> BatteryViewModel {
        let preferences = testPreferences()
        return BatteryViewModel(
            monitor: BatteryMonitor(reader: FakeReader([.success(sample())]), interval: 60, installPowerNotifications: false),
            preferences: preferences, compatibility: testCompatibility(), controller: controller(backend, preferences: preferences))
    }
    let backend = FakeChargeBackend()
    let managed = model(backend)
    #expect(await managed.applyLimitFromShortcut(90) != nil) // not started yet
    managed.start()
    try await settle { !managed.controller.isBusy }
    #expect(await managed.applyLimitFromShortcut(90) == nil)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: true, limit: 90))
    #expect(managed.policy.limit == 90 && managed.controller.isManaged)
    #expect(await managed.applyLimitFromShortcut(100) == nil)
    #expect(await backend.configuration == NativeChargeConfiguration(enabled: false, limit: 100))
    let writes = await backend.writes.count
    #expect(await managed.applyLimitFromShortcut(83) != nil)
    #expect(await backend.writes.count == writes)
    managed.stop()

    // A limit someone else registered in macOS needs the app's explicit takeover.
    let foreign = FakeChargeBackend(NativeChargeConfiguration(enabled: true, limit: 85))
    let unmanaged = model(foreign)
    unmanaged.start()
    try await settle { unmanaged.controller.configuration != nil && !unmanaged.controller.isBusy }
    let refusal = await unmanaged.applyLimitFromShortcut(95)
    #expect(refusal?.contains("인계·적용") == true)
    #expect(await foreign.writes.isEmpty)
    unmanaged.stop()
}
