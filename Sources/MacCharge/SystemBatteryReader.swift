import Foundation
import IOKit
import IOKit.ps
import notify

protocol BatteryReading: Sendable {
    func read() async throws -> BatterySnapshot
}

/// Actor keeps synchronous IOKit reads off the UI actor; no subprocesses or SMC calls.
actor SystemBatteryReader: BatteryReading {
    private var calibrationToken: Int32?

    func read() throws -> BatterySnapshot {
        PowerTrace.record("read.begin")
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { throw BatteryReadError.unavailable }

        let descriptions = sources.compactMap { source -> [String: Any]? in
            IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
        }
        guard let power = descriptions.first(where: {
            ($0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType ||
             $0[kIOPSTransportTypeKey] as? String == kIOPSInternalType) &&
            ($0[kIOPSIsPresentKey] as? Bool != false)
        }) else {
            if !sources.isEmpty && descriptions.isEmpty { throw BatteryReadError.unavailable }
            throw BatteryReadError.noInternalBattery
        }

        PowerTrace.raw("raw.iops", properties: power, keys: [kIOPSPowerSourceStateKey, kIOPSIsChargingKey,
            kIOPSIsChargedKey, kIOPSCurrentCapacityKey, kIOPSMaxCapacityKey])
        let registry = Self.registryProperties(className: "AppleSmartBattery")
        PowerTrace.raw("raw.registry", properties: registry, keys: ["ExternalConnected", "AppleRawExternalConnected",
            "ExternalChargeCapable", "IsCharging", "FullyCharged", "InstantAmperage"])
        PowerTrace.raw("raw.adapter", properties: registry?["AdapterDetails"] as? [String: Any],
            keys: ["Watts", "Current", "AdapterVoltage"])
        var value = BatteryDecoder.decode(power: power, registry: registry,
                                          pack: Self.registryProperties(className: "AppleSmartBatteryPack"), timestamp: Date())
        value.calibrationRequested = calibrationRequested()
        value.traceEvents = PowerTrace.events
        PowerTrace.record("read.decoded", PowerTrace.describe(value))
        return value
    }

    /// powerd posts this name when it overrides the limit to charge to full (about three
    /// weeks after the last full charge, measured). Its state reads 0 while no request is
    /// active; a non-zero state during a request is expected but not yet observed.
    private func calibrationRequested() -> Bool? {
        if calibrationToken == nil {
            var token: Int32 = 0
            guard notify_register_check("com.apple.system.powersources.chargingtofulloverride", &token) == NOTIFY_STATUS_OK
            else { return nil }
            calibrationToken = token
        }
        var state: UInt64 = 0
        guard let token = calibrationToken, notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return nil }
        return state != 0
    }

    private static func registryProperties(className: String) -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS
        else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }
}

/// Missing, malformed and sentinel values remain nil. IOPS capacities are percent,
/// never mAh. Optional IORegistry fields vary by model and OS release.
enum BatteryDecoder {
    static func decode(power: [String: Any], registry: [String: Any]?, pack: [String: Any]? = nil, timestamp: Date) -> BatterySnapshot {
        let raw = registry ?? [:]
        let data = raw["BatteryData"] as? [String: Any] ?? [:]
        func capacity(_ key: String) -> Int? {
            positive(raw[key]) ?? positive(data[key])
        }
        let current = integer(power[kIOPSCurrentCapacityKey])
        let maximum = positive(power[kIOPSMaxCapacityKey])
        var snapshot = BatterySnapshot(timestamp: timestamp)
        if let current, let maximum, current >= 0, current <= maximum {
            snapshot.percentage = Int((Double(current) / Double(maximum) * 100).rounded())
        }
        // Preserve IOPS precedence until physical connection and forced-discharge
        // behavior have been measured together on the target machine.
        switch power[kIOPSPowerSourceStateKey] as? String {
        case kIOPSACPowerValue: snapshot.adapterConnected = true
        case kIOPSBatteryPowerValue: snapshot.adapterConnected = false
        default: snapshot.adapterConnected = raw["ExternalConnected"] as? Bool
        }
        // On a physical unplug the raw flag and AdapterDetails drop about a second
        // before IOPS and ExternalConnected follow (measured). Forced discharge keeps
        // the cable attached, so require both before trusting it early; a connect is
        // never trusted early.
        let rawAdapter = raw["AdapterDetails"] as? [String: Any]
        let unplugged = raw["AppleRawExternalConnected"] as? Bool == false && positive(rawAdapter?["Watts"]) == nil
        if unplugged { snapshot.adapterConnected = false }
        let charging = unplugged ? false : (power[kIOPSIsChargingKey] as? Bool) ?? (raw["IsCharging"] as? Bool)
        let full = (power[kIOPSIsChargedKey] as? Bool) ?? (raw["FullyCharged"] as? Bool)
        // At 100% macOS reports the trickle top-off as Charged ("충전 완료됨", measured);
        // match it instead of showing charging for the last 20+ minutes.
        let finishing = power[kIOPSIsFinishingChargeKey] as? Bool == true && snapshot.percentage == 100
        if charging == true && finishing {
            snapshot.state = .fullyCharged
        } else if charging == true {
            snapshot.state = .charging
        } else if snapshot.adapterConnected == false && charging == false {
            snapshot.state = .discharging
        } else if full == true {
            snapshot.state = .fullyCharged
        } else if snapshot.adapterConnected == true && charging == false {
            snapshot.state = .notCharging
        } // Not Charging is an observation, not proof that MacCharge stopped charging.

        snapshot.currentCapacityMAh = nonnegative(raw["AppleRawCurrentCapacity"])
            ?? nonnegative(data["AppleRawCurrentCapacity"])
        snapshot.maximumCapacityMAh = capacity("AppleRawMaxCapacity") ?? positive(data["FullChargeCapacity"])
        snapshot.designCapacityMAh = capacity("DesignCapacity")
        // Intel's older registry uses mAh CurrentCapacity/MaxCapacity. Only use the
        // pair when MaxCapacity exceeds the percentage scale; do not reinterpret 80/100.
        if snapshot.maximumCapacityMAh == nil, let max = positive(raw["MaxCapacity"]), max > 100 {
            snapshot.maximumCapacityMAh = max
            snapshot.currentCapacityMAh = snapshot.currentCapacityMAh ?? nonnegative(raw["CurrentCapacity"])
        }
        snapshot.cycleCount = nonnegative(raw["CycleCount"]) ?? nonnegative(data["CycleCount"])
        // AppleSmartBattery publishes current in mA, voltage in mV, and
        // PowerTelemetryData power in mW. Missing telemetry is never estimated.
        let telemetry = raw["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapter = snapshot.adapterConnected == true ? raw["AdapterDetails"] as? [String: Any] ?? [:] : [:]
        if let current = integer(raw["InstantAmperage"]) ?? integer(raw["Amperage"]), abs(Double(current)) <= 100_000 {
            snapshot.currentMA = current
        }
        if let voltage = positive(raw["Voltage"]), voltage <= 100_000 { snapshot.voltageMV = voltage }
        if let updated = positive(raw["UpdateTime"]) { snapshot.gaugeUpdatedAt = Date(timeIntervalSince1970: TimeInterval(updated)) }
        func watts(_ key: String, signed: Bool = false) -> Double? {
            guard let value = number(telemetry[key]), abs(value) <= 2_000_000, signed || value >= 0 else { return nil }
            return value / 1_000
        }
        snapshot.batteryPowerWatts = watts("BatteryPower", signed: true)
        snapshot.systemLoadWatts = watts("SystemLoad")
        snapshot.adapterInputWatts = watts("SystemPowerIn")
        snapshot.adapterCurrentMA = nonnegative(telemetry["SystemCurrentIn"])
        snapshot.adapterVoltageMV = nonnegative(telemetry["SystemVoltageIn"])
        snapshot.adapterMaxCurrentMA = positive(adapter["Current"])
        snapshot.adapterNominalVoltageMV = positive(adapter["AdapterVoltage"])
        snapshot.adapterRatedWatts = positive(adapter["Watts"])
        // AppleSmartBattery's published Temperature is hundredths of a degree C.
        // Do not guess units for other drivers or use VirtualTemperature.
        let packData = pack?["BatteryData"] as? [String: Any] ?? [:]
        if let temperature = number(raw["Temperature"]) ?? number(data["Temperature"]) ?? number(packData["Temperature"]), temperature > 0, temperature < 10_000 {
            snapshot.temperatureCelsius = temperature / 100
        }
        snapshot.health = (power[kIOPSBatteryHealthConditionKey] as? String)
            ?? (power[kIOPSBatteryHealthKey] as? String)
        if snapshot.health?.isEmpty == true { snapshot.health = nil }
        if snapshot.state == .charging {
            snapshot.minutesToFull = minutes(power[kIOPSTimeToFullChargeKey])
        }
        if snapshot.state == .discharging {
            snapshot.minutesToEmpty = minutes(power[kIOPSTimeToEmptyKey])
        }
        if registry == nil {
            snapshot.warnings.append("배터리 상세 정보를 읽을 수 없습니다. 제공되지 않는 값은 N/A입니다.")
        }
        return snapshot
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }
    private static func integer(_ value: Any?) -> Int? {
        guard let value = number(value), value.rounded() == value,
              value >= Double(Int.min), value < Double(Int.max) else { return nil }
        return Int(value)
    }
    private static func nonnegative(_ value: Any?) -> Int? {
        guard let value = integer(value), value >= 0 else { return nil }
        return value
    }
    private static func positive(_ value: Any?) -> Int? {
        guard let value = integer(value), value > 0 else { return nil }
        return value
    }
    private static func minutes(_ value: Any?) -> Int? {
        guard let value = nonnegative(value), value < 65_535 else { return nil }
        return value
    }
}
