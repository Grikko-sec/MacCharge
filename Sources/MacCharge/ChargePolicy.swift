import AppKit
import Combine
import Foundation

struct ChargePolicy: Equatable, Sendable {
    var limit: Int = 80
    var isEnabled = false
}

struct ChargeControlSession: Codable, Equatable, Sendable {
    let original: NativeChargeConfiguration
    var expected: NativeChargeConfiguration
    var needsRecovery = false
    // Optional for records from earlier builds. Retains the last managed value
    // during a second apply, before the new native write has started.
    var previous: NativeChargeConfiguration? = nil

    var isValid: Bool {
        original.isRestorable && expected.isRestorable &&
            expected.enabled == (expected.limit < 100) && (previous?.isRestorable ?? true)
    }
    func permitsRestoration(from current: NativeChargeConfiguration) -> Bool {
        guard current.isRestorable else { return false }
        if current == original || current == expected { return true }
        guard needsRecovery else { return false }
        if current == previous { return true }
        // A native two-step write can stop between its limit and enable writes.
        return ([original.limit, expected.limit] + [previous?.limit].compactMap { $0 }).contains(current.limit)
    }
}

@MainActor
final class PreferencesService: ObservableObject {
    private let defaults: UserDefaults
    private let applyDockVisibility: (Bool) -> Void
    private let synchronizeDefaults: () -> Bool
    @Published private(set) var showDockIcon: Bool
    @Published private(set) var showMenuBarIcon: Bool
    @Published private(set) var showBatteryPercentage: Bool
    @Published private(set) var temperatureWarningEnabled: Bool
    @Published private(set) var temperatureWarningThreshold: Double
    @Published private(set) var keepAwakeUntilLimit: Bool
    @Published private(set) var showPopoverPowerFlow: Bool
    @Published private(set) var showPopoverBatteryStats: Bool

    init(defaults: UserDefaults = .standard, synchronize: (() -> Bool)? = nil, applyDockVisibility: @escaping (Bool) -> Void = {
        let policy: NSApplication.ActivationPolicy = $0 ? .regular : .accessory
        if NSApp?.activationPolicy() != policy { NSApp?.setActivationPolicy(policy) }
    }) {
        self.defaults = defaults
        self.synchronizeDefaults = synchronize ?? { defaults.synchronize() }
        self.applyDockVisibility = applyDockVisibility
        showPopoverPowerFlow = defaults.object(forKey: "showPopoverPowerFlow") == nil ? true : defaults.bool(forKey: "showPopoverPowerFlow")
        showPopoverBatteryStats = defaults.object(forKey: "showPopoverBatteryStats") == nil ? true : defaults.bool(forKey: "showPopoverBatteryStats")
        keepAwakeUntilLimit = defaults.bool(forKey: "keepAwakeUntilLimit")
        temperatureWarningEnabled = defaults.bool(forKey: "temperatureWarningEnabled")
        let storedThreshold = defaults.object(forKey: "temperatureWarningThreshold") as? Double ?? 40
        temperatureWarningThreshold = storedThreshold.isFinite ? min(50, max(30, storedThreshold)) : 40
        showBatteryPercentage = defaults.object(forKey: "showBatteryPercentage") == nil ? true : defaults.bool(forKey: "showBatteryPercentage")
        showDockIcon = defaults.bool(forKey: "showDockIcon")
        showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") == nil ? true : defaults.bool(forKey: "showMenuBarIcon")
        if !showDockIcon && !showMenuBarIcon { showMenuBarIcon = true }
    }
    func setTemperatureWarning(enabled: Bool, threshold: Double) {
        guard threshold.isFinite else { return }
        temperatureWarningEnabled = enabled
        temperatureWarningThreshold = min(50, max(30, threshold))
        defaults.set(enabled, forKey: "temperatureWarningEnabled")
        defaults.set(temperatureWarningThreshold, forKey: "temperatureWarningThreshold")
    }
    func setPopoverDisplay(powerFlow: Bool, batteryStats: Bool) {
        guard showPopoverPowerFlow != powerFlow || showPopoverBatteryStats != batteryStats else { return }
        showPopoverPowerFlow = powerFlow; showPopoverBatteryStats = batteryStats
        defaults.set(powerFlow, forKey: "showPopoverPowerFlow")
        defaults.set(batteryStats, forKey: "showPopoverBatteryStats")
    }
    func setKeepAwakeUntilLimit(_ enabled: Bool) {
        guard keepAwakeUntilLimit != enabled else { return }
        keepAwakeUntilLimit = enabled
        defaults.set(enabled, forKey: "keepAwakeUntilLimit")
    }
    func setShowBatteryPercentage(_ visible: Bool) {
        guard visible != showBatteryPercentage else { return }
        showBatteryPercentage = visible
        defaults.set(visible, forKey: "showBatteryPercentage")
    }
    var needsFirstLaunchPresentation: Bool { !defaults.bool(forKey: "hasPresentedSettings") }
    func markFirstLaunchPresented() { defaults.set(true, forKey: "hasPresentedSettings") }
    var batteryHealthHistory: [BatteryHealthRecord] {
        defaults.data(forKey: "batteryHealthHistory").flatMap { try? JSONDecoder().decode([BatteryHealthRecord].self, from: $0) } ?? []
    }
    func saveBatteryHealthHistory(_ records: [BatteryHealthRecord]) {
        defaults.set(try? JSONEncoder().encode(records), forKey: "batteryHealthHistory")
    }
    var lastCheckedOSVersion: String? { defaults.string(forKey: "lastCheckedOSVersion") }
    func markOSVersionChecked(_ version: String) { defaults.set(version, forKey: "lastCheckedOSVersion") }
    func applyAppearance() { applyDockVisibility(showDockIcon) }
    @discardableResult
    func setVisibility(dock: Bool, menuBar: Bool) -> Bool {
        guard dock || menuBar else { return false }
        guard dock != showDockIcon || menuBar != showMenuBarIcon else { return true }
        showDockIcon = dock
        showMenuBarIcon = menuBar
        defaults.set(dock, forKey: "showDockIcon")
        defaults.set(menuBar, forKey: "showMenuBarIcon")
        applyDockVisibility(dock)
        return true
    }
    func loadPolicy() -> ChargePolicy {
        let limit = defaults.object(forKey: "chargeLimit") == nil ? 80 : defaults.integer(forKey: "chargeLimit")
        return ChargePolicy(limit: min(100, max(50, limit)), isEnabled: defaults.bool(forKey: "chargeLimitEnabled"))
    }
    func save(_ policy: ChargePolicy) {
        defaults.set(min(100, max(50, policy.limit)), forKey: "chargeLimit")
        defaults.set(policy.isEnabled, forKey: "chargeLimitEnabled")
        defaults.removeObject(forKey: "requestedChargeState")
    }
    var hasCorruptRecoveryRecord: Bool { defaults.object(forKey: "chargeControlSession") != nil && controlSession == nil }
    var hasCorruptTopUpRecord: Bool { defaults.object(forKey: "topUpSession") != nil && topUpSession == nil }
    var topUpSession: TopUpSession? {
        guard let data = defaults.data(forKey: "topUpSession"),
              let value = try? JSONDecoder().decode(TopUpSession.self, from: data), value.isValid else { return nil }
        return value
    }
    func persistTopUpSession(_ session: TopUpSession) throws {
        guard session.isValid else { throw ChargeControlError.corruptRecovery }
        try storeRecoveryRecord(JSONEncoder().encode(session), forKey: "topUpSession")
    }
    func clearTopUpSession() throws { try storeRecoveryRecord(nil, forKey: "topUpSession") }
    func persistControlSession(_ session: ChargeControlSession) throws {
        guard session.isValid else { throw ChargeControlError.corruptRecovery }
        try storeRecoveryRecord(JSONEncoder().encode(session), forKey: "chargeControlSession")
    }
    func clearControlSession() throws { try storeRecoveryRecord(nil, forKey: "chargeControlSession") }
    private func storeRecoveryRecord(_ data: Data?, forKey key: String) throws {
        let previous = defaults.object(forKey: key)
        if let data { defaults.set(data, forKey: key) }
        else { defaults.removeObject(forKey: key) }
        guard synchronizeDefaults() else {
            // Keep the last known durable record visible if a write/clear fails.
            if let previous { defaults.set(previous, forKey: key) }
            else { defaults.removeObject(forKey: key) }
            _ = synchronizeDefaults()
            throw ChargeControlError.recoveryStorage
        }
    }
    var controlSession: ChargeControlSession? {
        guard let data = defaults.data(forKey: "chargeControlSession"),
              let session = try? JSONDecoder().decode(ChargeControlSession.self, from: data),
              session.isValid else { return nil }
        return session
    }
}
