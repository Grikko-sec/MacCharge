import Testing
import MacChargeDischargeIPC

@Test func dischargeAuthorizationRejectsPrivilegeAndRequirementInjection() {
    let hash = String(repeating: "a", count: 40)
    #expect(!DischargeClientAuthorization(clientUID: 0, clientCDHash: hash).isValid)
    #expect(!DischargeClientAuthorization(clientUID: 500, clientCDHash: hash).isValid)
    #expect(!DischargeClientAuthorization(clientUID: 501, clientCDHash: hash + " or true").isValid)
    #expect(!DischargeClientAuthorization(clientUID: 501, clientCDHash: String(repeating: "가", count: 40)).isValid)
    let allowed = DischargeClientAuthorization(clientUID: 501, clientCDHash: hash)
    #expect(allowed.isValid)
    #expect(allowed.requirement == "identifier \"com.maccharge.MacCharge\" and cdhash H\"\(hash)\"")
}
@Test func dischargeReplyDoesNotClaimActiveWithoutTargetAndHardwareTrial() {
    #expect(!DischargeReply(phase: "active", hardwareVerified: false, target: 80, error: nil).isValid)
    #expect(!DischargeReply(phase: "active", hardwareVerified: true, target: nil, error: nil).isValid)
    #expect(!DischargeReply(phase: "idle", hardwareVerified: true, target: 80, error: nil).isValid)
    #expect(!DischargeReply(phase: "verifying", hardwareVerified: false, target: 50, error: nil).isValid)
    #expect(DischargeReply(phase: "active", hardwareVerified: true, target: 80, error: nil).isValid)
    #expect(DischargeReply(phase: "recoveryRequired", hardwareVerified: false, target: nil, error: "복원 필요").isValid)
}
