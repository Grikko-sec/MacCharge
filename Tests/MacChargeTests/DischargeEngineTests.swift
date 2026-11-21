import Foundation
import Testing
import MacChargeDischargeCore

@Test func dischargeUsesMeasuredPackCurrentIndependentlyOfACLabel() {
    let battery = DischargeBatteryReading(percentage: 82, adapterConnected: true,
        isCharging: false, currentMA: -2975, age: 0)
    #expect(battery.adapterConnected == true && battery.drawingBatteryPower)
    for current in [nil, 0, -10, 2000, -100001] as [Int?] {
        #expect(!DischargeBatteryReading(percentage: 82, adapterConnected: true,
            isCharging: false, currentMA: current, age: 0).drawingBatteryPower)
    }
    for charging in [nil, true] as [Bool?] {
        #expect(!DischargeBatteryReading(percentage: 82, adapterConnected: true,
            isCharging: charging, currentMA: -2975, age: 0).drawingBatteryPower)
    }
}

@MainActor
private final class DischargeRig: DischargeHardware, DischargeJournalStore {
    enum Failure: Error { case read, write, disk }
    var inhibited = false
    var percent = 100
    var adapter: Bool? = true
    var drawing = true
    var age: TimeInterval = 0
    var clock: TimeInterval = 100
    var saved: DischargeJournal?
    var writes: [Bool] = []
    var events: [String] = []
    var failRead = false
    var failSave = false
    var failClear = false
    var failRestore = false
    var failEnable = false
    var mismatchedWrite = false
    var loadError = false
    func readAdapterInhibited() throws -> Bool { if failRead { throw Failure.read }; return inhibited }
    func setAdapterInhibited(_ value: Bool) throws {
        events.append(value ? "inhibit" : "restore"); writes.append(value)
        if value && failEnable || !value && failRestore { throw Failure.write }
        if !mismatchedWrite { inhibited = value }
    }
    func readBattery() throws -> DischargeBatteryReading {
        if failRead { throw Failure.read }
        return .init(percentage: percent, adapterConnected: adapter, drawingBatteryPower: drawing, age: age)
    }
    func load() throws -> DischargeJournal? { if loadError { throw Failure.disk }; return saved }
    func save(_ value: DischargeJournal) throws { events.append("save"); if failSave { throw Failure.disk }; saved = value }
    func clear() throws { events.append("clear"); if failClear { throw Failure.disk }; saved = nil }
    func engine() -> DischargeEngine { DischargeEngine(hardware: self, journal: self, uptime: { self.clock }) }
    func trial(_ engine: DischargeEngine) throws {
        try engine.begin(target: 80)
        clock += 3
        try engine.tick()
    }
}

@Test @MainActor func dischargeTrialVerifiesActualBatteryAndRestoresBeforeUnlocking() throws {
    let rig = DischargeRig(); let engine = rig.engine()
    #expect(throws: DischargeFailure.notVerified) { try engine.begin(target: 80, mode: .discharge) }
    #expect(rig.writes.isEmpty)
    try rig.trial(engine)
    #expect(rig.events == ["save", "inhibit", "restore", "clear"])
    #expect(engine.hardwareVerified && engine.verifiedThisSession && engine.phase == .idle)
    #expect(!engine.needsWatchdog && !rig.inhibited && rig.saved == nil)
    try engine.begin(target: 80, mode: .discharge)
    rig.clock += 3; try engine.tick()
    #expect(engine.phase == .active)
    rig.percent = 80; try engine.tick()
    #expect(engine.phase == .idle && !rig.inhibited && rig.saved == nil)
}
@Test @MainActor func dischargeLeaseCannotBeRevivedAndRestoresOnExpiry() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    try engine.begin(target: 85, mode: .discharge)
    rig.clock += 10; try engine.renew()
    rig.clock += 15
    #expect(throws: DischargeFailure.leaseExpired) { try engine.renew() }
    #expect(engine.phase == .idle && !rig.inhibited && rig.saved == nil)
}
@Test @MainActor func dischargeFailsClosedBeforeWritesForInvalidInputsAndForeignOwnership() throws {
    for scenario in 0..<7 {
        let rig = DischargeRig(); let engine = rig.engine()
        switch scenario {
        case 0: rig.inhibited = true
        case 1: rig.adapter = false
        case 2: rig.adapter = nil
        case 3: rig.age = 11
        case 4: rig.percent = 80
        case 5: rig.percent = 101
        default: rig.age = .nan
        }
        #expect(throws: DischargeFailure.unsafeStart) { try engine.begin(target: 80) }
        #expect(rig.writes.isEmpty && rig.saved == nil)
    }
    let rig = DischargeRig(); let engine = rig.engine()
    #expect(throws: DischargeFailure.invalidTarget) { try engine.begin(target: 50) }
    rig.failSave = true
    #expect(throws: DischargeRig.Failure.disk) { try engine.begin(target: 80) }
    #expect(rig.writes.isEmpty && engine.phase == .idle)
}
@Test @MainActor func dischargeTrialRejectsNoPowerTransitionAndReadbackMismatch() throws {
    let rig = DischargeRig(); let engine = rig.engine(); rig.drawing = false
    try engine.begin(target: 80); rig.clock += 3
    #expect(throws: DischargeFailure.verificationFailed) { try engine.tick() }
    #expect(!engine.hardwareVerified && !rig.inhibited && rig.saved == nil)
    rig.mismatchedWrite = true
    #expect(throws: DischargeFailure.verificationFailed) { try engine.begin(target: 80) }
    #expect(engine.phase == .idle && !engine.hardwareVerified && rig.saved == nil)
}
@Test @MainActor func dischargeRestoreFailureKeepsJournalForRestartRecovery() throws {
    let rig = DischargeRig(); let engine = rig.engine()
    try engine.begin(target: 80); rig.failRestore = true
    #expect(throws: DischargeRig.Failure.write) { try engine.stop() }
    #expect(engine.phase == .recoveryRequired && rig.saved?.target == 80 && rig.inhibited)
    rig.failRestore = false
    let restarted = rig.engine(); try restarted.recover()
    #expect(restarted.phase == .idle && !rig.inhibited && rig.saved == nil)
    #expect(!restarted.hardwareVerified)
    rig.inhibited = true // foreign control without our journal must not be touched
    let writes = rig.writes.count
    try restarted.recover(); try restarted.stop()
    #expect(rig.writes.count == writes && rig.inhibited)
}
@Test @MainActor func dischargeStaleReadSleepCancelAndExternalReleaseAreSafe() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    try engine.begin(target: 80, mode: .discharge); rig.age = 11
    #expect(throws: DischargeFailure.staleBattery) { try engine.tick() }
    #expect(!rig.inhibited)
    rig.age = 0; try rig.trial(engine); try engine.begin(target: 80, mode: .discharge)
    try engine.stop() // sleep/disconnect/quit/cancel all use this same path
    #expect(!rig.inhibited && !engine.needsWatchdog)
    try engine.begin(target: 80, mode: .discharge)
    rig.inhibited = false
    let count = rig.writes.count
    #expect(throws: DischargeFailure.ownershipLost) { try engine.tick() }
    #expect(rig.writes.count == count && rig.saved == nil && engine.phase == .idle)
}
@Test @MainActor func dischargeAbsoluteLimitOverridesContinuousLeaseRenewals() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    try engine.begin(target: 80, mode: .discharge)
    for _ in 0..<1439 { rig.clock += 10; try engine.renew() }
    rig.clock += 10
    #expect(throws: DischargeFailure.absoluteTimeout) { try engine.renew() }
    #expect(!rig.inhibited && rig.saved == nil)
}
@Test @MainActor func dischargeCorruptJournalAndClockNeverCauseInhibit() throws {
    let rig = DischargeRig(); let engine = rig.engine()
    rig.loadError = true
    #expect(throws: DischargeRig.Failure.disk) { try engine.recover() }
    #expect(engine.phase == .recoveryRequired && rig.writes.isEmpty)
    let other = DischargeRig(); let second = other.engine(); other.clock = .nan
    #expect(throws: DischargeFailure.invalidClock) { try second.begin(target: 80) }
    #expect(other.writes.isEmpty)
}

@Test @MainActor func dischargeFailedWriteAndFailedJournalClearRemainRecoverable() throws {
    let rig = DischargeRig(); let engine = rig.engine(); rig.failEnable = true
    #expect(throws: DischargeRig.Failure.write) { try engine.begin(target: 80) }
    #expect(engine.phase == .idle && rig.saved == nil && !rig.inhibited)
    rig.failEnable = false; try engine.begin(target: 80)
    rig.failClear = true
    #expect(throws: DischargeRig.Failure.disk) { try engine.stop() }
    #expect(engine.phase == .recoveryRequired && rig.saved != nil && !rig.inhibited)
    let count = rig.writes.count
    rig.failClear = false; try engine.recover()
    #expect(engine.phase == .idle && rig.saved == nil && rig.writes.count == count)
}
@Test @MainActor func dischargeMidFlightReadFailurePreservesRecoveryUntilReadable() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try engine.begin(target: 80)
    rig.failRead = true
    #expect(throws: DischargeRig.Failure.read) { try engine.tick() }
    #expect(engine.phase == .recoveryRequired && rig.saved != nil)
    rig.failRead = false; try engine.tick()
    #expect(engine.phase == .idle && !rig.inhibited && rig.saved == nil)
    try engine.begin(target: 80); rig.clock -= 1
    #expect(throws: DischargeFailure.invalidClock) { try engine.tick() }
    #expect(!rig.inhibited && rig.saved == nil)
}
@Test @MainActor func dischargeReachingTargetDuringTrialDoesNotClaimCompatibility() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try engine.begin(target: 95)
    rig.percent = 95; rig.clock += 1; try engine.tick()
    #expect(!engine.hardwareVerified && !engine.verifiedThisSession && engine.phase == .idle && !rig.inhibited)
}

@Test @MainActor func dischargeBackgroundFailureRemainsVisibleUntilExplicitSuccessfulControl() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    try engine.begin(target: 80, mode: .discharge)
    rig.age = 11
    #expect(throws: DischargeFailure.staleBattery) { try engine.tick() }
    #expect(engine.phase == .idle && engine.lastError == DischargeFailure.staleBattery.localizedDescription)
    #expect(!rig.inhibited && rig.saved == nil)
    // A status-only query or an idle watchdog must not erase the reason for stop.
    try engine.tick()
    #expect(engine.lastError != nil)
    rig.age = 0
    #expect(throws: DischargeFailure.notVerified) { try engine.begin(target: 80, mode: .discharge) }
    try rig.trial(engine)
    try engine.begin(target: 80, mode: .discharge)
    #expect(engine.lastError == nil)
    try engine.stop()
    #expect(engine.phase == .idle && engine.lastError == nil)
}


@Test @MainActor func dischargeSessionLossRevokesCompatibilityUntilNewTrial() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    try engine.begin(target: 80, mode: .discharge)
    engine.invalidateCompatibility()
    try engine.stop()
    #expect(engine.phase == .idle && !engine.hardwareVerified && !rig.inhibited)
    #expect(throws: DischargeFailure.notVerified) { try engine.begin(target: 80, mode: .discharge) }
    try rig.trial(engine)
    #expect(engine.hardwareVerified)
}

@Test @MainActor func dischargeFailedRepeatTrialCannotReuseOlderVerification() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    rig.drawing = false
    try engine.begin(target: 80)
    rig.clock += 3
    #expect(throws: DischargeFailure.verificationFailed) { try engine.tick() }
    #expect(!engine.hardwareVerified && !engine.verifiedThisSession)
    #expect(throws: DischargeFailure.notVerified) { try engine.begin(target: 80, mode: .discharge) }
}

@Test @MainActor func externalReleaseWithFailedJournalClearRemainsInRecoveryPhase() throws {
    let rig = DischargeRig(); let engine = rig.engine(); try rig.trial(engine)
    try engine.begin(target: 80, mode: .discharge)
    rig.inhibited = false; rig.failClear = true
    #expect(throws: DischargeRig.Failure.disk) { try engine.tick() }
    #expect(engine.phase == .recoveryRequired && !engine.hardwareVerified && rig.saved != nil)
    let writes = rig.writes.count
    rig.failClear = false; try engine.tick()
    #expect(engine.phase == .idle && rig.saved == nil && rig.writes.count == writes)
}
