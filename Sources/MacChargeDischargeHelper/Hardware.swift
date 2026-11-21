import Foundation
import IOKit
import IOKit.ps
import MacChargeDischargeCore
import MacChargeSMC

@MainActor final class AdapterHardware: DischargeHardware {
    func readAdapterInhibited() throws -> Bool {
        var value: Int32 = -1
        let code = maccharge_read_adapter_inhibited(&value)
        guard code == 0 else { throw HelperFailure.io(code) }
        return value == 1
    }
    func setAdapterInhibited(_ inhibited: Bool) throws {
        let code = maccharge_set_adapter_inhibited(inhibited ? 1 : 0)
        guard code == 0 else { throw HelperFailure.io(code) }
    }
    func readBattery() throws -> DischargeBatteryReading {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let battery = list.compactMap({ IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
                .first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType && $0[kIOPSIsPresentKey] as? Bool != false }),
              let current = battery[kIOPSCurrentCapacityKey] as? Int,
              let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0, current >= 0, current <= maximum
        else { throw HelperFailure.missingBattery }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        var currentMA: Int?
        if service != 0 {
            currentMA = IORegistryEntryCreateCFProperty(service, "InstantAmperage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            IOObjectRelease(service)
        }
        let source = battery[kIOPSPowerSourceStateKey] as? String
        let connected: Bool? = source == kIOPSACPowerValue ? true : source == kIOPSBatteryPowerValue ? false : nil
        return .init(percentage: Int((Double(current) / Double(maximum) * 100).rounded()), adapterConnected: connected,
            isCharging: battery[kIOPSIsChargingKey] as? Bool, currentMA: currentMA, age: 0)
    }
}
