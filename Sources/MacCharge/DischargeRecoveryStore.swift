import CoreFoundation
import Foundation

@MainActor protocol DischargeRecoveryStoring: AnyObject {
    var pending: Bool { get }
    func setPending(_ value: Bool) throws
}

/// An app-side intent survives a crash even when the privileged endpoint is
/// temporarily unavailable. Only an acknowledged idle reply clears it.
@MainActor final class DischargeRecoveryPreferences: DischargeRecoveryStoring {
    private let defaults: UserDefaults
    private let key = "dischargeRecoveryRequired"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var pending: Bool {
        guard let value = defaults.object(forKey: key) else { return false }
        guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(), let flag = value as? Bool else { return true }
        return flag
    }
    func setPending(_ value: Bool) throws {
        guard value != pending else { return }
        if value { defaults.set(true, forKey: key) }
        else { defaults.removeObject(forKey: key) }
        guard defaults.synchronize() else { throw DischargeClientError.recoveryStorage }
    }
}
