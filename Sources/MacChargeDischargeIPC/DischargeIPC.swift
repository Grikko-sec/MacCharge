import Foundation

public enum DischargeIPC {
    public static let service = "com.maccharge.discharge"
    public static let helperPath = "/Library/PrivilegedHelperTools/com.maccharge.discharge"
    public static let stateDirectory = "/Library/Application Support/MacCharge/Discharge"
}
@objc public protocol DischargeHelperProtocol {
    func status(reply: @escaping @Sendable (String) -> Void)
    func begin(target: Int, trial: Bool, reply: @escaping @Sendable (String) -> Void)
    func renew(reply: @escaping @Sendable (String) -> Void)
    func stop(reply: @escaping @Sendable (String) -> Void)
}
public struct DischargeReply: Codable, Sendable {
    public let phase: String
    public let hardwareVerified: Bool
    public let target: Int?
    public let error: String?
    public let installationPending: Bool?
    public var isValid: Bool {
        guard ["idle", "verifying", "active", "recoveryRequired"].contains(phase),
              target.map({ [80, 85, 90, 95].contains($0) }) ?? true else { return false }
        if phase == "idle" { return target == nil }
        if phase == "verifying" { return target != nil }
        if phase == "active" { return hardwareVerified && target != nil }
        return true
    }
    public init(phase: String, hardwareVerified: Bool, target: Int?, error: String?, installationPending: Bool = false) {
        self.installationPending = installationPending
        self.phase = phase; self.hardwareVerified = hardwareVerified; self.target = target; self.error = error
    }
}

public struct DischargeClientAuthorization: Codable, Sendable {
    public let clientUID: UInt32
    public let clientCDHash: String
    public init(clientUID: UInt32, clientCDHash: String) { self.clientUID = clientUID; self.clientCDHash = clientCDHash }
    public var isValid: Bool { clientUID >= 501 && clientCDHash.count == 40 && clientCDHash.allSatisfy { $0.isASCII && $0.isHexDigit } }
    public var requirement: String { "identifier \"com.maccharge.MacCharge\" and cdhash H\"\(clientCDHash)\"" }
}
