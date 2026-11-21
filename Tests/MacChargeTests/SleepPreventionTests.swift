import IOKit
import Foundation
import Testing
@testable import MacCharge

@MainActor
@Test func idleSleepAssertionIsCreatedOnceAndReleasedAtTargetOrUnplug() {
    var creates = 0
    var releases = 0
    let service = SleepPreventionService(create: { creates += 1; return (kIOReturnSuccess, 42) },
        release: { _ in releases += 1; return kIOReturnSuccess })
    var charging = sample(79)
    charging.state = .charging
    service.update(enabled: false, snapshot: charging, status: .current, target: 80)
    #expect(creates == 0)
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    #expect(creates == 1 && service.isActive)
    charging.percentage = 80
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    #expect(releases == 1 && !service.isActive)
    charging.percentage = 79
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    charging.adapterConnected = false
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    #expect(creates == 2 && releases == 2 && !service.isActive)
}

@MainActor
@Test func idleSleepAssertionReleasesForErrorsSleepAndManualDisable() {
    var releases = 0
    let service = SleepPreventionService(create: { (kIOReturnSuccess, 42) },
        release: { _ in releases += 1; return kIOReturnSuccess })
    var charging = sample(70)
    charging.state = .charging
    for status in [MonitorStatus.failed("unavailable"), .sleeping, .stopped] {
        service.update(enabled: true, snapshot: charging, status: .current, target: 80)
        service.update(enabled: true, snapshot: charging, status: status, target: 80)
        #expect(!service.isActive)
    }
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    service.update(enabled: false, snapshot: charging, status: .current, target: 80)
    #expect(releases == 4)
}

@MainActor
@Test func failedIdleSleepAssertionNeverReportsActive() {
    let service = SleepPreventionService(create: { (kIOReturnError, 0) }, release: { _ in kIOReturnSuccess })
    var charging = sample(70)
    charging.state = .charging
    service.update(enabled: true, snapshot: charging, status: .current, target: 80)
    #expect(!service.isActive)
    #expect(service.errorMessage != nil)
}

@Test @MainActor func staleOrFutureBatterySampleCannotHoldIdleSleepAssertion() {
    let clock = Date(timeIntervalSince1970: 1000)
    var creates = 0
    var releases = 0
    let service = SleepPreventionService(now: { clock }, create: { creates += 1; return (kIOReturnSuccess, 42) },
        release: { _ in releases += 1; return kIOReturnSuccess })
    service.update(enabled: true,
        snapshot: BatterySnapshot(timestamp: clock, percentage: 70, state: .charging, adapterConnected: true), status: .current, target: 80)
    #expect(service.isActive)
    for age in [-1.0, 11.0] {
        service.update(enabled: true,
            snapshot: BatterySnapshot(timestamp: clock.addingTimeInterval(-age), percentage: 70, state: .charging, adapterConnected: true), status: .current, target: 80)
        #expect(!service.isActive)
    }
    #expect(creates == 1 && releases == 1)
}
