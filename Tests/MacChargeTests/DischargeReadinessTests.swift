import Foundation
import Testing
@testable import MacCharge

@MainActor private func readiness(
    installed: Bool = true, pending: Bool = false, busy: Bool = false,
    compatible: Bool = true, managed: Bool = true, topUp: Bool = false,
    limit: Int = 80, enabled: Bool = true, actualLimit: Int = 80,
    percent: Int? = 90, adapter: Bool? = true, age: TimeInterval = 0,
    status: MonitorStatus = .current
) -> DischargeReadiness {
    let now = Date(timeIntervalSince1970: 1000)
    return DischargeReadiness(helperInstalled: installed, pendingSession: pending,
        controllerBusy: busy, compatible: compatible, managed: managed, topUpPending: topUp,
        policy: ChargePolicy(limit: limit, isEnabled: enabled),
        configuration: NativeChargeConfiguration(enabled: true, limit: actualLimit),
        snapshot: BatterySnapshot(timestamp: now.addingTimeInterval(-age), percentage: percent, adapterConnected: adapter),
        status: status, now: now)
}

@Test @MainActor func dischargeReadinessGatesEveryPrerequisiteWithVisibleReason() {
    #expect(readiness().canStart)
    let blocked = [readiness(installed: false), readiness(pending: true), readiness(busy: true),
        readiness(compatible: false), readiness(managed: false), readiness(topUp: true),
        readiness(limit: 100), readiness(enabled: false), readiness(actualLimit: 85),
        readiness(percent: nil), readiness(percent: 101), readiness(percent: 80),
        readiness(adapter: false), readiness(adapter: nil), readiness(age: 11),
        readiness(age: -1), readiness(status: .stopped)]
    for value in blocked {
        #expect(!value.canStart)
        #expect(value.blocker?.isEmpty == false)
    }
    #expect(readiness(installed: false, pending: true).blocker == readiness(pending: true).blocker)
}

@Test func dischargeInstallCommandQuotesPathsAsSingleShellArguments() {
    let script = URL(fileURLWithPath: "/Applications/John's $(touch nope) App.app/Contents/Resources/helper.py")
    let app = URL(fileURLWithPath: "/Applications/John's $(touch nope) App.app")
    let plan = DischargeSetupPlan(scriptURL: script, appURL: app)
    #expect(plan.installCommand == "sudo /usr/bin/python3 '/Applications/John'\\''s $(touch nope) App.app/Contents/Resources/helper.py' install --app '/Applications/John'\\''s $(touch nope) App.app'")
    #expect(plan.removeCommand.hasSuffix("' remove"))
    #expect(plan.updateCommand.contains("' update --app '"))
    #expect(plan.repairCommand.hasSuffix("' repair"))
}
