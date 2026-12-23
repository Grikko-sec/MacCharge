import Foundation

/// Observed hardware states; no requested policy modes.
enum ChargeState: String, CaseIterable, Sendable, Codable {
    case charging = "Charging"
    case discharging = "Discharging"
    case fullyCharged = "Fully Charged"
    case notCharging = "Not Charging"
    case unknown = "Unknown"
}

struct BatterySnapshot: Equatable, Sendable {
    let timestamp: Date
    var percentage: Int?
    var state: ChargeState = .unknown
    var adapterConnected: Bool?
    var currentCapacityMAh: Int?
    var designCapacityMAh: Int?
    var maximumCapacityMAh: Int?
    var cycleCount: Int?
    var temperatureCelsius: Double?
    var health: String?
    var minutesToFull: Int?
    var minutesToEmpty: Int?
    var currentMA: Int?
    /// Gauge measurement time (AppleSmartBattery UpdateTime); current is only this fresh.
    var gaugeUpdatedAt: Date?
    var voltageMV: Int?
    var batteryPowerWatts: Double?
    var systemLoadWatts: Double?
    var adapterInputWatts: Double?
    var adapterCurrentMA: Int?
    var adapterVoltageMV: Int?
    var adapterMaxCurrentMA: Int?
    var adapterNominalVoltageMV: Int?
    var adapterRatedWatts: Int?
    /// powerd's periodic charge-to-full (calibration) request; nil when unreadable.
    var calibrationRequested: Bool?
    /// Optional registry access can fail while IOPowerSources remains usable.
    var warnings: [String] = []
    /// Diagnostic causes for this sample; several callbacks may share one read.
    var traceEvents: [PowerTraceEvent] = []

    var isDrawingBatteryPower: Bool {
        state == .discharging || (state == .notCharging && currentMA.map { (-100_000 ... -11).contains($0) } == true)
    }

    func isFresh(at now: Date, maximumAge: TimeInterval = 10) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age.isFinite && age >= 0 && age <= maximumAge &&
            percentage.map { (0...100).contains($0) } == true
    }

    var capacityHealthPercentage: Double? {
        guard let maximumCapacityMAh, let designCapacityMAh, designCapacityMAh > 0 else { return nil }
        return Double(maximumCapacityMAh) / Double(designCapacityMAh) * 100
    }
}

enum BatteryReadError: Error, LocalizedError, Equatable {
    case unavailable
    case noInternalBattery
    var errorDescription: String? {
        switch self {
        case .unavailable: "시스템 배터리 정보를 읽을 수 없습니다. 다시 시도해 주세요."
        case .noInternalBattery: "내장 배터리를 찾을 수 없습니다. 배터리가 없는 Mac에서는 N/A로 표시됩니다."
        }
    }
}
