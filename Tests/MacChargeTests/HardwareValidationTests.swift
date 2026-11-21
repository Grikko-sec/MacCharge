import Foundation
import Testing
@testable import MacCharge

/// Never runs in an ordinary swift test. Requires explicit environment opt-in and
/// a reviewed local helper path. Every mutation uses the production controller.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACCHARGE_HARDWARE_TEST"] == "1"))
func nativeHardwareChargingTransitionAndRestore() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["MACCHARGE_POWER_TOOL"])
    let backend = NativePowerBackend(toolURL: URL(fileURLWithPath: path))
    let service = CompatibilityService(backend: backend)
    let report = await service.refresh()
    try #require(report.canApply, "Charging app conflict or native support unavailable")
    let original = try await backend.read()
    let preferences = PreferencesService(defaults: UserDefaults(suiteName: "com.maccharge.MacCharge")!, applyDockVisibility: { _ in })
    try #require(preferences.controlSession == nil && !preferences.hasCorruptRecoveryRecord, "An earlier session needs restoration first")
    let controller = ChargeController(backend: backend, preferences: preferences, compatibility: { await service.refresh() })
    let policyBeforeTest = preferences.loadPolicy()
    defer {
        if !controller.hasRecoveryRecord { preferences.save(policyBeforeTest) }
    }
    let reader = SystemBatteryReader()
    let before = try await reader.read()
    try #require(before.adapterConnected == true && before.percentage == 80, "This explicit transition test requires AC and an initial 80% battery")
    print("HARDWARE baseline native=\(original) battery=\(before.percentage ?? -1) state=\(before.state.rawValue)")
    do {
        await controller.apply(limit: 85, takeOverSystemSetting: true)
        try #require(controller.isManaged, "85% registration failed: \(controller.errorMessage ?? "unknown")")
        var sawCharging = false
        for attempt in 0..<24 {
            let value = try await reader.read()
            if attempt % 4 == 0 { print("HARDWARE 85% t=\(attempt * 5)s: \(value.state.rawValue), \(value.percentage ?? -1)%") }
            if value.state == .charging { sawCharging = true; break }
            try await Task.sleep(for: .seconds(5))
        }
        #expect(sawCharging, "Native limit accepted, but charging did not resume within 120s")
        await controller.apply(limit: 80)
        try #require(controller.isManaged, "80% registration failed: \(controller.errorMessage ?? "unknown")")
        var sawStop = false
        for attempt in 0..<24 {
            let value = try await reader.read()
            if attempt % 4 == 0 { print("HARDWARE 80% t=\(attempt * 5)s: \(value.state.rawValue), \(value.percentage ?? -1)%") }
            if sawCharging && value.adapterConnected == true && value.state == .notCharging { sawStop = true; break }
            try await Task.sleep(for: .seconds(5))
        }
        #expect(sawStop, "Native limit accepted, but charging stop on AC was not observed within 120s")
        await controller.restore()
        #expect(!controller.hasRecoveryRecord, "Restore did not complete: \(controller.errorMessage ?? "unknown")")
        #expect(try await backend.read() == original)
        print("HARDWARE result charging=\(sawCharging) stop=\(sawStop) restored=\(!controller.hasRecoveryRecord)")
    } catch {
        await controller.restore()
        print("HARDWARE aborted; restore status: \(controller.message), \(controller.errorMessage ?? "no error")")
        throw error
    }
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACCHARGE_HARDWARE_TEST"] == "1"))
func nativeHardwareSupportedRangeRoundTrip() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["MACCHARGE_POWER_TOOL"])
    let backend = NativePowerBackend(toolURL: URL(fileURLWithPath: path))
    let service = CompatibilityService(backend: backend)
    let report = await service.refresh()
    try #require(report.canApply)
    let original = try await backend.read()
    let preferences = PreferencesService(defaults: UserDefaults(suiteName: "com.maccharge.MacCharge")!, applyDockVisibility: { _ in })
    try #require(preferences.controlSession == nil && !preferences.hasCorruptRecoveryRecord)
    let controller = ChargeController(backend: backend, preferences: preferences, compatibility: { await service.refresh() })
    let policyBeforeTest = preferences.loadPolicy()
    defer {
        if !controller.hasRecoveryRecord { preferences.save(policyBeforeTest) }
    }
    do {
        for limit in [80, 85, 90, 95, 100] {
            await controller.apply(limit: limit, takeOverSystemSetting: true)
            try #require(controller.isManaged, "Failed at \(limit)%: \(controller.errorMessage ?? "unknown")")
            let observed = try await backend.read()
            #expect(observed.limit == limit)
            print("HARDWARE range \(limit)%: read-back \(observed)")
        }
        await controller.restore()
        #expect(!controller.hasRecoveryRecord)
        #expect(try await backend.read() == original)
        print("HARDWARE range restored original=\(original)")
    } catch {
        await controller.restore()
        print("HARDWARE range aborted; restore=\(controller.message)")
        throw error
    }
}
