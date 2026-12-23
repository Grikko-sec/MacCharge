import AppKit
import Foundation
import Testing
@testable import MacCharge

func sample(_ percent: Int = 80, adapter: Bool = true) -> BatterySnapshot {
    BatterySnapshot(timestamp: Date(), percentage: percent,
                    state: adapter ? .notCharging : .discharging, adapterConnected: adapter)
}

@MainActor
// Unit fixtures model successful persistence explicitly; they never require
// access to the user's Library/Preferences from the managed test sandbox.
func testPreferences() -> PreferencesService {
    let defaults = isolatedDefaults()
    return PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
}

@Test func decoderSeparatesPercentAndMAh() {
    let snapshot = BatteryDecoder.decode(power: ["Current Capacity": 80, "Max Capacity": 100], registry: ["CurrentCapacity": 80, "MaxCapacity": 100], timestamp: Date())
    #expect(snapshot.percentage == 80)
    #expect(snapshot.currentCapacityMAh == nil)
    #expect(snapshot.maximumCapacityMAh == nil)
}

@Test func decoderReadsMacOS27NestedCapacityAndPackTemperature() {
    let snapshot = BatteryDecoder.decode(power: ["Current Capacity": 80, "Max Capacity": 100, "Power Source State": "AC Power", "Is Charging": false],
        registry: ["BatteryData": ["AppleRawCurrentCapacity": 6587, "FullChargeCapacity": 8479, "DesignCapacity": 8579], "CycleCount": 177],
        pack: ["BatteryData": ["Temperature": 2723]], timestamp: Date())
    #expect(snapshot.currentCapacityMAh == 6587)
    #expect(snapshot.maximumCapacityMAh == 8479)
    #expect(snapshot.designCapacityMAh == 8579)
    #expect(snapshot.cycleCount == 177)
    #expect(snapshot.temperatureCelsius == 27.23)
    #expect(snapshot.state == .notCharging)
}

@Test func decoderLegacyCapacityAndMissingValues() {
    let legacy = BatteryDecoder.decode(power: [:], registry: ["MaxCapacity": 5200, "CurrentCapacity": 2300], timestamp: Date())
    #expect(legacy.maximumCapacityMAh == 5200)
    #expect(legacy.currentCapacityMAh == 2300)
    let missing = BatteryDecoder.decode(power: [:], registry: nil, timestamp: Date())
    #expect(missing.percentage == nil)
    #expect(missing.state == .unknown)
    #expect(missing.temperatureCelsius == nil)
    #expect(!missing.warnings.isEmpty)
}

@Test func decoderRejectsMalformedAndSentinelValues() {
    let value = BatteryDecoder.decode(power: ["Current Capacity": true, "Max Capacity": 100, "Is Charging": true, "Time to Full Charge": 65535], registry: ["CycleCount": -1, "AppleRawMaxCapacity": 0, "Temperature": Double.nan], timestamp: Date())
    #expect(value.percentage == nil)
    #expect(value.cycleCount == nil)
    #expect(value.minutesToFull == nil)
    #expect(value.maximumCapacityMAh == nil)
    #expect(value.temperatureCelsius == nil)
}

@Test func decoderStateAndTimeValidity() {
    let charging = BatteryDecoder.decode(power: ["Is Charging": true, "Time to Full Charge": 42, "Time to Empty": 250], registry: [:], timestamp: Date())
    #expect(charging.state == .charging)
    #expect(charging.minutesToFull == 42)
    #expect(charging.minutesToEmpty == nil)
    let discharging = BatteryDecoder.decode(power: ["Is Charging": false, "Power Source State": "Battery Power", "Time to Empty": 125, "Time to Full Charge": 20], registry: [:], timestamp: Date())
    #expect(discharging.state == .discharging)
    #expect(discharging.minutesToEmpty == 125)
    #expect(discharging.minutesToFull == nil)
    let full = BatteryDecoder.decode(power: ["Is Charging": false, "Is Charged": true], registry: [:], timestamp: Date())
    #expect(full.state == .fullyCharged)
    let unpluggedFull = BatteryDecoder.decode(power: ["Is Charging": false, "Is Charged": true,
        "Power Source State": "Battery Power", "Time to Empty": 240], registry: [:], timestamp: Date())
    #expect(unpluggedFull.state == .discharging)
    #expect(unpluggedFull.minutesToEmpty == 240)
    let unknown = BatteryDecoder.decode(power: ["Current Capacity": 100, "Max Capacity": 100], registry: [:], timestamp: Date())
    #expect(unknown.state == .unknown) // 100% alone does not prove charged.
}

@Test func decoderPreservesIOPSPrecedenceWhenRegistryDisagrees() {
    let ac = BatteryDecoder.decode(
        power: ["Power Source State": "AC Power", "Is Charging": true, "Time to Full Charge": 42],
        registry: ["ExternalConnected": false, "IsCharging": false], timestamp: Date())
    #expect(ac.adapterConnected == true)
    #expect(ac.state == .charging)
    #expect(ac.minutesToFull == 42)

    let battery = BatteryDecoder.decode(
        power: ["Power Source State": "Battery Power", "Is Charging": false, "Time to Empty": 125],
        registry: ["ExternalConnected": true, "IsCharging": true], timestamp: Date())
    #expect(battery.adapterConnected == false)
    #expect(battery.state == .discharging)
    #expect(battery.minutesToEmpty == 125)

    let stopped = BatteryDecoder.decode(
        power: ["Power Source State": "AC Power", "Is Charging": true, "Is Charged": true],
        registry: ["ExternalConnected": true, "IsCharging": false, "FullyCharged": false], timestamp: Date())
    #expect(stopped.state == .charging)
}

@Test func decoderTrustsRawUnplugBeforeIOPSButNeverRawConnectedOverIOPS() {
    let unplugged = BatteryDecoder.decode(
        power: ["Power Source State": "AC Power", "Is Charging": false],
        registry: ["ExternalConnected": true, "AppleRawExternalConnected": false, "IsCharging": false], timestamp: Date())
    #expect(unplugged.adapterConnected == false)
    #expect(unplugged.state == .discharging)

    // Forced discharge keeps the cable and its adapter details attached, even
    // if the raw flag drops: IOPS decides, never the early-unplug path.
    let forced = BatteryDecoder.decode(
        power: ["Power Source State": "AC Power", "Is Charging": false],
        registry: ["ExternalConnected": true, "AppleRawExternalConnected": false, "IsCharging": false,
                   "AdapterDetails": ["Watts": 96]], timestamp: Date())
    #expect(forced.adapterConnected == true)
    #expect(forced.state == .notCharging)
}

@MainActor
@Test func monitorHidesCurrentMeasuredBeforeThePowerChange() async throws {
    let start = Date()
    func reading(_ adapter: Bool, _ current: Int, measuredAfter offset: TimeInterval?) -> BatterySnapshot {
        var value = BatterySnapshot(timestamp: Date(), percentage: 80, state: adapter ? .notCharging : .discharging,
                                    adapterConnected: adapter)
        value.currentMA = current
        value.gaugeUpdatedAt = offset.map { start.addingTimeInterval($0) }
        return value
    }
    let source = FakeReader([
        .success(reading(false, -595, measuredAfter: -30)),
        .success(reading(true, -613, measuredAfter: 0)),     // measured at the plug instant
        .success(reading(true, -613, measuredAfter: 0)),     // gauge not re-measured yet
        .success(reading(true, 0, measuredAfter: 60)),       // first AC measurement
        .success(reading(true, -900, measuredAfter: 120)),   // real drain on AC is still shown
        .success(reading(true, -700, measuredAfter: nil))])  // no UpdateTime: keep value
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: source, interval: 60, powerCenter: power, installPowerNotifications: false)
    monitor.start()
    try await settle { monitor.snapshot?.currentMA == -595 }
    for expected: Int? in [nil, nil, 0, -900, -700] {
        let reads = await source.reads
        power.post(name: .batteryPowerSourceChanged, object: nil)
        while await source.reads == reads { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(monitor.snapshot?.adapterConnected == true)
        #expect(monitor.snapshot?.currentMA == expected)
        #expect(monitor.snapshot?.isDrawingBatteryPower == ((expected ?? 0) < -10))
    }
    monitor.stop()
}

@Test func decoderUsesRegistryFlagsOnlyWhenIOPSFlagsAreUnavailable() {
    let disconnected = BatteryDecoder.decode(
        power: [:], registry: ["ExternalConnected": false, "IsCharging": false], timestamp: Date())
    #expect(disconnected.adapterConnected == false)
    #expect(disconnected.state == .discharging)
    let connected = BatteryDecoder.decode(
        power: [:], registry: ["ExternalConnected": true, "IsCharging": false, "FullyCharged": false], timestamp: Date())
    #expect(connected.adapterConnected == true)
    #expect(connected.state == .notCharging)
}

@Test func systemLimitParsingRequiresManualReason() {
    #expect(SystemLimitParser.parse("No battery level limits set\n") == .disabled)
    #expect(SystemLimitParser.parse("{ chargeSocLimitReason = manualChargeLimit; chargeSocLimitSoc = 85; }") == .limit(85))
    #expect(SystemLimitParser.parse("{ chargeSocLimitReason = thermal; chargeSocLimitSoc = 90; }") == .unrecognized)
    #expect(SystemLimitParser.parse("failure") == .unrecognized)
}

@MainActor
@Test func visibilityPersistenceAndReachability() {
    let defaults = isolatedDefaults()
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(!preferences.showDockIcon && preferences.showMenuBarIcon)
    #expect(!preferences.setVisibility(dock: false, menuBar: false))
    #expect(preferences.setVisibility(dock: true, menuBar: false))
    let restored = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(restored.showDockIcon && !restored.showMenuBarIcon)
    #expect(!restored.setVisibility(dock: false, menuBar: false))
}

@MainActor
@Test func preferenceMigrationAndLimitPersistence() {
    let defaults = isolatedDefaults()
    defaults.set(20, forKey: "chargeLimit")
    defaults.set("Sailing", forKey: "requestedChargeState")
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(preferences.loadPolicy().limit == 50)
    preferences.save(ChargePolicy(limit: 85, isEnabled: true))
    #expect(defaults.object(forKey: "requestedChargeState") == nil)
    #expect(preferences.loadPolicy() == ChargePolicy(limit: 85, isEnabled: true))
}

actor FakeReader: BatteryReading {
    var results: [Result<BatterySnapshot, BatteryReadError>]
    var reads = 0
    init(_ values: [Result<BatterySnapshot, BatteryReadError>]) { results = values }
    func read() throws -> BatterySnapshot {
        reads += 1
        guard !results.isEmpty else { throw BatteryReadError.unavailable }
        return try results.removeFirst().get()
    }
}

@MainActor
func settle(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Asynchronous state did not settle")
}

@MainActor
@Test func monitorDetectsACDisconnectSleepWakeAndStops() async throws {
    let source = FakeReader([.success(sample()), .success(sample(79, adapter: false)), .success(sample(78, adapter: false))])
    let workspace = NotificationCenter()
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: source, interval: 60, workspaceCenter: workspace, powerCenter: power, installPowerNotifications: false)
    monitor.start()
    monitor.start() // idempotent
    try await settle { monitor.status == .current }
    power.post(name: .batteryPowerSourceChanged, object: nil)
    try await settle { monitor.snapshot?.adapterConnected == false }
    #expect(monitor.lastAdapterChange != nil)
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    #expect(monitor.status == .sleeping)
    let count = await source.reads
    monitor.refresh()
    try await Task.sleep(for: .milliseconds(20))
    #expect(await source.reads == count)
    workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    try await settle { monitor.snapshot?.percentage == 78 }
    #expect(monitor.lastWake != nil)
    monitor.stop()
    power.post(name: .batteryPowerSourceChanged, object: nil)
    #expect(monitor.status == .stopped)
    #expect(await source.reads == 3)
}

@MainActor
@Test func monitorPreservesPreviousValueAndRecoversFromFailure() async throws {
    let source = FakeReader([.success(sample()), .failure(.unavailable), .success(sample(81))])
    let monitor = BatteryMonitor(reader: source, interval: 60, installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: testPreferences(), compatibility: testCompatibility())
    monitor.start()
    try await settle { monitor.status == .current }
    monitor.refresh()
    try await settle { if case .failed = monitor.status { return true }; return false }
    #expect(model.percentageText == "80%")
    #expect(model.isStale)
    #expect(model.menuBarText.contains("⚠︎"))
    #expect(model.statusMessage?.contains("마지막 성공 값") == true)
    monitor.refresh()
    try await settle { monitor.status == .current }
    #expect(!model.isStale && model.percentageText == "81%")
    monitor.stop()
}

@MainActor
@Test func missingDataRendersNAAndNeverPolicyState() async throws {
    let source = FakeReader([.success(BatterySnapshot(timestamp: Date()))])
    let monitor = BatteryMonitor(reader: source, interval: 60, installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: testPreferences(), compatibility: testCompatibility())
    monitor.start()
    try await settle { monitor.status == .current }
    for title in ["충전율", "현재 용량", "최대 충전 용량", "사이클 수", "배터리 온도", "배터리 건강 상태", "충전 완료까지"] {
        #expect(model.details.first { $0.title == title }?.value == "N/A")
    }
    model.setLimit(90)
    #expect(model.actualStateText == "Unknown")
    monitor.stop()
}

@MainActor
@Test func popoverStateMatchesMenuIconWhenACAttachedPackSupplies() async throws {
    var draining = sample(81, adapter: true); draining.currentMA = -1331
    var holding = sample(80, adapter: true); holding.currentMA = 0
    let source = FakeReader([.success(draining), .success(holding)])
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: source, interval: 60, powerCenter: power, installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: testPreferences(), compatibility: testCompatibility())
    monitor.start()
    try await settle { monitor.snapshot?.percentage == 81 }
    #expect(model.actualStateText == "배터리 사용 중")
    #expect(model.stateExplanation == "외부 전원 연결됨 · 배터리 전력을 사용하고 있습니다.")
    power.post(name: .batteryPowerSourceChanged, object: nil)
    try await settle { monitor.snapshot?.percentage == 80 }
    #expect(model.actualStateText == "충전 중지")
    #expect(model.stateExplanation == "외부 전원 연결됨 · 시스템이 충전하지 않는 상태입니다.")
    monitor.stop()
}

@MainActor
@Test func adapterConnectDisconnectReconnectRefreshesUIAutomatically() async throws {
    let source = FakeReader([.success(sample(80, adapter: false)), .success(sample(80, adapter: true)), .success(sample(79, adapter: false)), .success(sample(79, adapter: true))])
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: source, interval: 60, powerCenter: power, installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: testPreferences(), compatibility: testCompatibility())
    monitor.start()
    try await settle { monitor.status == .current }
    #expect(model.adapterText == "Disconnected")
    for connected in [true, false, true] {
        power.post(name: .batteryPowerSourceChanged, object: nil)
        try await settle { monitor.snapshot?.adapterConnected == connected }
        #expect(model.adapterText == (connected ? "Connected" : "Disconnected"))
        #expect(monitor.lastAdapterChange != nil)
    }
    #expect(await source.reads == 4)
    #expect(model.policy.limit == 80)
    monitor.stop()
}

@MainActor
@Test func batteryPercentageCheckboxPersistsIndependentlyOfIconVisibility() {
    let defaults = isolatedDefaults()
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(preferences.showBatteryPercentage)
    preferences.setShowBatteryPercentage(false)
    #expect(preferences.showMenuBarIcon)
    #expect(!preferences.showBatteryPercentage)
    let restored = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(!restored.showBatteryPercentage)
    restored.setShowBatteryPercentage(true)
    #expect(defaults.bool(forKey: "showBatteryPercentage"))
}

@MainActor
@Test func referenceMenuArtworkIsBundledAtRequestedSize() throws {
    for state in MenuBarBatteryIcon.State.allCases {
        let image = try #require(MenuBarBatteryIcon.image(for: state))
        #expect(image.size == NSSize(width: 27.5, height: 16))
        #expect(image.isTemplate)
        #expect(image.representations.contains { $0.pixelsWide == 55 && $0.pixelsHigh == 32 })
    }
    #expect(MenuBarBatteryIcon.make(percentage: 80, isCharging: false, adapterConnected: true) === MenuBarBatteryIcon.image(for: .holding))
    #expect(MenuBarBatteryIcon.make(percentage: 80, isCharging: true, adapterConnected: true) === MenuBarBatteryIcon.image(for: .charging))
    #expect(MenuBarBatteryIcon.make(percentage: 80, isCharging: false, adapterConnected: false) === MenuBarBatteryIcon.image(for: .unplugged))
    #expect(MenuBarBatteryIcon.make(percentage: 82, isCharging: false, adapterConnected: true, isDischarging: true) === MenuBarBatteryIcon.image(for: .unplugged))
    #expect(MenuBarBatteryIcon.make(percentage: 82, isCharging: true, adapterConnected: true, isDischarging: true) === MenuBarBatteryIcon.image(for: .charging))
}

@Test func batteryDrainOnACSelectsMinusFromObservedCurrent() {
    var snapshot = BatterySnapshot(timestamp: Date(), percentage: 82, state: .notCharging, adapterConnected: true)
    #expect(!snapshot.isDrawingBatteryPower)
    snapshot.currentMA = -1846
    #expect(snapshot.isDrawingBatteryPower)
    snapshot.state = .charging
    #expect(!snapshot.isDrawingBatteryPower)
    snapshot.state = .notCharging
    snapshot.currentMA = -5
    #expect(!snapshot.isDrawingBatteryPower)
}

@MainActor
@Test func menuArtworkKeepsReferenceInteriorClearAtEveryChargeLevel() throws {
    for level in [0, 20, 80, 100] {
        let image = MenuBarBatteryIcon.make(percentage: level, isCharging: false, adapterConnected: true)
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        // Interior whitespace must stay clear: adding capacity fill here
        // introduced the unwanted lines seen in the menu-bar regression.
        #expect(bitmap.colorAt(x: 6, y: 20)!.alphaComponent == 0)
        #expect(bitmap.colorAt(x: 23, y: 15)!.alphaComponent == 0)
        #expect(bitmap.colorAt(x: 30, y: 15)!.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 25, y: 15)!.alphaComponent == 0)
        let shellAlpha = bitmap.colorAt(x: 3, y: 15)!.alphaComponent
        #expect(shellAlpha > 0.55 && shellAlpha < 0.65)
        #expect(bitmap.colorAt(x: 15, y: 15)!.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 43, y: 15)!.alphaComponent == 0)
    }
    #expect(MenuBarBatteryIcon.make(percentage: nil, isCharging: false).isTemplate)
}

actor SuspendedBatteryReader: BatteryReading {
    private var first: CheckedContinuation<BatterySnapshot, Never>?
    private var started: CheckedContinuation<Void, Never>?
    private(set) var reads = 0
    func read() async -> BatterySnapshot {
        reads += 1
        guard reads == 1 else { return sample(79, adapter: false) }
        return await withCheckedContinuation {
            first = $0
            started?.resume()
            started = nil
        }
    }
    func waitUntilStarted() async {
        if reads > 0 { return }
        await withCheckedContinuation { started = $0 }
    }
    func releaseFirst() {
        first?.resume(returning: sample())
        first = nil
    }
}

@MainActor
@Test func powerEventsDuringReadCoalesceIntoImmediateFollowup() async throws {
    let reader = SuspendedBatteryReader()
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: reader, interval: 60, powerCenter: power, installPowerNotifications: false)
    monitor.start()
    await reader.waitUntilStarted()
    for _ in 0..<10 { power.post(name: .batteryPowerSourceChanged, object: nil) }
    await reader.releaseFirst()
    try await settle { monitor.snapshot?.adapterConnected == false }
    #expect(await reader.reads == 2)
    #expect(monitor.lastAdapterChange != nil)
    monitor.stop()
}

@MainActor
@Test func stopDiscardsQueuedPowerEventsAndLateRead() async throws {
    let reader = SuspendedBatteryReader()
    let monitor = BatteryMonitor(reader: reader, interval: 60, installPowerNotifications: false)
    monitor.start()
    await reader.waitUntilStarted()
    monitor.refresh()
    monitor.stop()
    await reader.releaseFirst()
    try await Task.sleep(for: .milliseconds(20))
    #expect(monitor.status == .stopped)
    #expect(monitor.snapshot == nil)
    #expect(await reader.reads == 1)
}

@Test func telemetryUsesActualUnitsAndPreservesNegativeBatteryPower() {
    let value = BatteryDecoder.decode(power: ["Power Source State": "AC Power"], registry: [
        "InstantAmperage": -31, "Voltage": 12233,
        "PowerTelemetryData": ["BatteryPower": -379, "SystemLoad": 40629, "SystemPowerIn": 40250,
                               "SystemCurrentIn": 2015, "SystemVoltageIn": 19977],
        "AdapterDetails": ["Current": 4800, "AdapterVoltage": 20000, "Watts": 96]
    ], timestamp: Date())
    #expect(value.currentMA == -31)
    #expect(value.voltageMV == 12233)
    #expect(value.batteryPowerWatts == -0.379)
    #expect(value.systemLoadWatts == 40.629)
    #expect(value.adapterInputWatts == 40.25)
    #expect(value.adapterRatedWatts == 96)
    #expect(value.currentCapacityMAh == nil)
}

@Test func telemetryDoesNotInventPowerOrReuseDisconnectedAdapterRatings() {
    let value = BatteryDecoder.decode(power: ["Power Source State": "Battery Power"],
        registry: ["Amperage": -100, "Voltage": 12000, "AdapterDetails": ["Watts": 96]], timestamp: Date())
    #expect(value.currentMA == -100)
    #expect(value.batteryPowerWatts == nil)
    #expect(value.adapterRatedWatts == nil)
    let invalid = BatteryDecoder.decode(power: [:], registry: ["Amperage": true, "Voltage": 999999999,
        "PowerTelemetryData": ["SystemLoad": -1, "BatteryPower": Double.nan]], timestamp: Date())
    #expect(invalid.currentMA == nil && invalid.voltageMV == nil)
    #expect(invalid.systemLoadWatts == nil && invalid.batteryPowerWatts == nil)
}

@MainActor
@Test func sessionTelemetryIsBoundedAndPreservesMissingMeasurements() {
    let telemetry = SessionTelemetry(maximumSamples: 3)
    for index in 0..<5 { telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: Double(index * 5)), percentage: 80)) }
    #expect(telemetry.samples.count == 3)
    #expect(telemetry.samples.first?.timestamp == Date(timeIntervalSince1970: 10))
    #expect(telemetry.samples.allSatisfy { $0.systemPower == nil && $0.temperature == nil })
    telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: 21), percentage: 99))
    #expect(telemetry.samples.last?.percentage == 80)
    #expect(telemetry.resources.residentBytes != nil)
}

@Test @MainActor func optionalPopoverPreferencesPersistIndependently() {
    let defaults = isolatedDefaults()
    let preferences = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(preferences.showPopoverPowerFlow && preferences.showPopoverBatteryStats)
    preferences.setPopoverDisplay(powerFlow: false, batteryStats: true)
    let loaded = PreferencesService(defaults: defaults, synchronize: { true }, applyDockVisibility: { _ in })
    #expect(!loaded.showPopoverPowerFlow && loaded.showPopoverBatteryStats)
    #expect(loaded.showBatteryPercentage && loaded.showMenuBarIcon)
}

@Test @MainActor func sessionTelemetryDropsOldSamplesAfterLongSleep() {
    let telemetry = SessionTelemetry()
    telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: 0), percentage: 85))
    telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: 5), percentage: 85))
    telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: 3600), percentage: 80))
    #expect(telemetry.samples.count == 1)
    #expect(telemetry.samples.first?.percentage == 80)
}


@MainActor func testCompatibility() -> CompatibilityService {
    CompatibilityService(observeApplications: false, probe: { ChargeCompatibility(nativeSupported: true) })
}

@MainActor
@Test func heatAlertFiresOncePerOverheatAndRearmsAfterCooling() async throws {
    func reading(_ celsius: Double) -> BatterySnapshot {
        var value = sample(80, adapter: true); value.temperatureCelsius = celsius; return value
    }
    let temperatures: [Double] = [35, 41, 42.5, 39, 41, 37.9, 40.2]
    let source = FakeReader(temperatures.map { .success(reading($0)) })
    let power = NotificationCenter()
    let monitor = BatteryMonitor(reader: source, interval: 60, powerCenter: power, installPowerNotifications: false)
    let preferences = testPreferences()
    preferences.setTemperatureWarning(enabled: true, threshold: 40)
    var alerts: [Double] = []
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller(FakeChargeBackend(), preferences: preferences),
        notifyHeat: { celsius, _ in alerts.append(celsius) })
    model.start()
    try await settle { monitor.snapshot?.temperatureCelsius == 35 }
    for expected in temperatures.dropFirst() {
        power.post(name: .batteryPowerSourceChanged, object: nil)
        try await settle { monitor.snapshot?.temperatureCelsius == expected }
    }
    // 41 alerts; 42.5, 39 (not 2°C below) and the second 41 stay quiet;
    // 37.9 re-arms, so 40.2 alerts again.
    #expect(alerts == [41, 40.2])
    model.stop()
}

@MainActor
@Test func heatAlertStaysQuietWhenDisabled() async throws {
    var hot = sample(80, adapter: true); hot.temperatureCelsius = 45
    let monitor = BatteryMonitor(reader: FakeReader([.success(hot)]), interval: 60, installPowerNotifications: false)
    var alerts = 0
    let preferences = testPreferences()
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller(FakeChargeBackend(), preferences: preferences),
        notifyHeat: { _, _ in alerts += 1 })
    model.start()
    try await settle { monitor.snapshot?.temperatureCelsius == 45 }
    try await Task.sleep(for: .milliseconds(20))
    #expect(alerts == 0)
    model.stop()
}

@Test func decoderTreatsTopOffAtFullAsChargedLikeMacOS() {
    func decode(_ percent: Int, finishing: Bool) -> BatterySnapshot {
        BatteryDecoder.decode(power: ["Current Capacity": percent, "Max Capacity": 100, "Power Source State": "AC Power",
                                      "Is Charging": true, "Is Finishing Charge": finishing],
                              registry: ["ExternalConnected": true, "IsCharging": true, "FullyCharged": false], timestamp: Date())
    }
    // Measured: 100%, Is Charging 1, Is Finishing Charge 1, ~500 mA while macOS shows "충전 완료됨".
    #expect(decode(100, finishing: true).state == .fullyCharged)
    #expect(decode(99, finishing: true).state == .charging)
    #expect(decode(100, finishing: false).state == .charging)
}

@Test func sleepBlockersListOnlyWhatKeepsTheMacAwake() {
    let raw: [NSNumber: [[String: Any]]] = [
        553: [["AssertType": "PreventUserIdleSystemSleep", "AssertName": "Powerd - Prevent sleep while display is on",
               "Process Name": "powerd", "GlobalUniqueID": NSNumber(value: 1)],
              ["AssertType": "UserIsActive", "AssertName": "lidopen", "Process Name": "powerd"]],
        737: [["AssertType": "PreventUserIdleSystemSleep", "AssertName": "com.apple.audio.context.preventuseridlesleep",
               "Process Name": "coreaudiod", "AssertionOnBehalfOfPID": NSNumber(value: 1262),
               "ResourcesUsed": ["audio-out", "AppleUSBAudioEngine:KT_USB_AUDIO"], "GlobalUniqueID": NSNumber(value: 2)]],
        900: [["AssertType": "PreventSystemSleep", "AssertName": "Exporting photos", "GlobalUniqueID": NSNumber(value: 3)],
              ["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "Video", "Process Name": "Player"]],
    ]
    let names: [Int32: String] = [1262: "Music", 900: "Lightroom"]
    let blockers = SleepBlockers.decode(raw, name: { names[$0] })
    #expect(blockers.map(\.process) == ["Lightroom", "Music · coreaudiod"])
    #expect(blockers.map(\.reason) == ["Exporting photos", "오디오 출력"])
}

@Test func batteryHealthLogKeepsOneRecordPerDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 9)))
    func reading(_ date: Date, _ maximum: Int?, cycles: Int = 182) -> BatterySnapshot {
        var value = BatterySnapshot(timestamp: date, percentage: 80)
        value.maximumCapacityMAh = maximum; value.designCapacityMAh = 8579; value.cycleCount = cycles
        return value
    }
    let first = try #require(BatteryHealthLog.adding(reading(morning, 8468), to: [], calendar: calendar))
    #expect(first.count == 1)
    #expect(abs(first[0].healthPercentage - 98.706) < 0.01)
    // Same reading later that day: nothing to save. A new value that day replaces it.
    #expect(BatteryHealthLog.adding(reading(morning.addingTimeInterval(3600), 8468), to: first, calendar: calendar) == nil)
    let replaced = try #require(BatteryHealthLog.adding(reading(morning.addingTimeInterval(7200), 8460), to: first, calendar: calendar))
    #expect(replaced.count == 1 && replaced[0].maximumCapacityMAh == 8460)
    let nextDay = try #require(BatteryHealthLog.adding(reading(morning.addingTimeInterval(86_400), 8455, cycles: 183), to: replaced, calendar: calendar))
    #expect(nextDay.map(\.cycleCount) == [182, 183])
    // Missing capacity or an earlier day never changes the history.
    #expect(BatteryHealthLog.adding(reading(morning, nil), to: nextDay, calendar: calendar) == nil)
    #expect(BatteryHealthLog.adding(reading(morning.addingTimeInterval(-86_400), 8500), to: nextDay, calendar: calendar) == nil)
    // Capped at the oldest end.
    let full = (0..<BatteryHealthLog.capacity).map {
        BatteryHealthRecord(day: morning.addingTimeInterval(Double($0 - 2000) * 86_400), maximumCapacityMAh: 8500, designCapacityMAh: 8579, cycleCount: $0)
    }
    let capped = try #require(BatteryHealthLog.adding(reading(morning, 8468), to: full, calendar: calendar))
    #expect(capped.count == BatteryHealthLog.capacity && capped.first?.cycleCount == 1)
}

@MainActor
@Test func batteryHealthHistoryPersistsAcrossLaunches() async throws {
    let preferences = testPreferences()
    var value = sample(80, adapter: true); value.maximumCapacityMAh = 8468; value.designCapacityMAh = 8579; value.cycleCount = 182
    let monitor = BatteryMonitor(reader: FakeReader([.success(value)]), interval: 60, installPowerNotifications: false)
    let model = BatteryViewModel(monitor: monitor, preferences: preferences,
        compatibility: testCompatibility(), controller: controller(FakeChargeBackend(), preferences: preferences))
    model.start()
    try await settle { model.healthHistory.count == 1 }
    model.stop()
    #expect(preferences.batteryHealthHistory == model.healthHistory)
}
