import AppKit
import Foundation
import UniformTypeIdentifiers

struct SessionSummary {
    let sampleCount: Int
    let duration: TimeInterval
    let minimumPercentage: Double?
    let maximumPercentage: Double?
    let averageTemperature: Double?
    let averageSystemPower: Double?
    init(samples: [BatterySessionSample]) {
        sampleCount = samples.count
        duration = max(0, samples.last?.timestamp.timeIntervalSince(samples.first?.timestamp ?? Date()) ?? 0)
        let percentages = samples.compactMap(\.percentage).filter(\.isFinite)
        minimumPercentage = percentages.min(); maximumPercentage = percentages.max()
        averageTemperature = Self.mean(samples.compactMap(\.temperature))
        averageSystemPower = Self.mean(samples.compactMap(\.systemPower))
    }
    private static func mean(_ values: [Double]) -> Double? {
        let valid = values.filter(\.isFinite)
        guard !valid.isEmpty else { return nil }
        // Scale before adding to avoid overflowing otherwise finite inputs.
        let result = valid.reduce(0) { $0 + $1 / Double(valid.count) }
        return result.isFinite ? result : nil
    }
}

enum SessionExport {
    /// Locale-independent measurements. Missing values remain empty, never zero.
    /// UTC timestamps and explicit segment IDs preserve read/sleep gaps.
    static func csv(_ samples: [BatterySessionSample]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let header = "timestamp_utc,segment,percentage,temperature_celsius,system_power_watts,capacity_health_percent,cycle_count"
        let rows = samples.filter { $0.timestamp.timeIntervalSince1970.isFinite }.map { sample in
            [formatter.string(from: sample.timestamp), String(sample.segment), number(sample.percentage),
             number(sample.temperature), number(sample.systemPower), number(sample.capacityHealth), number(sample.cycleCount)].joined(separator: ",")
        }
        return ([header] + rows).joined(separator: "\r\n") + "\r\n"
    }
    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(value)
    }
}

@MainActor enum ReportSaver {
    /// Presents a save panel only after an explicit export action.
    /// Contents are captured before presentation; monitoring continues normally.
    static func save(_ text: String, filename: String, type: UTType, completion: @escaping @MainActor (String?) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = filename
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                do {
                    try text.write(to: url, atomically: true, encoding: .utf8)
                    completion("\(url.lastPathComponent)을 저장했습니다.")
                } catch { completion("저장하지 못했습니다: \(error.localizedDescription)") }
            }
        }
    }
}

extension BatteryViewModel {
    /// Snapshot of this app's current observations; no new reads or control calls.
    var diagnosticReport: String {
        let formatter = ISO8601DateFormatter()
        let stamp: (Date?) -> String = { $0.map { formatter.string(from: $0) } ?? "N/A" }
        let registered = controller.configuration.map { "enabled=\($0.enabled), limit=\($0.limit), supported=\($0.supported)" } ?? "N/A"
        var lines = [
            "MacCharge diagnostic report",
            "Generated (UTC): \(stamp(Date()))",
            "App: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development") / \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development")",
            "OS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Battery sample (UTC): \(stamp(monitor.snapshot?.timestamp))",
            "Monitor: \(String(describing: monitor.status))",
            "Requested policy: enabled=\(policy.isEnabled), limit=\(policy.limit)",
            "Last registered configuration: \(registered)",
            "Configuration read (UTC): \(stamp(controller.lastReadAt))",
            "Managed by MacCharge: \(controller.isManaged)",
            "Native recovery record: \(controller.hasRecoveryRecord)",
            "Corrupt native recovery record: \(preferences.hasCorruptRecoveryRecord)",
            "Top Up: \(topUp.statusText)",
            "Discharge: \(discharge.statusText)",
            "Helper update required: \(discharge.requiresHelperUpdate)",
            "Helper installation recovery pending: \(discharge.installationPending)",
            "Automatic discharge preference: \(preferences.autoDischargeEnabled)",
            "Idle-sleep assertion active: \(sleepPrevention.isActive)",
            "Session samples in memory: \(telemetry.samples.count)",
            "",
            "Observed battery details:"
        ]
        lines += details.map { "\($0.title): \($0.value)" }
        lines += ["", "Messages:"]
        lines += [statusMessage, controller.errorMessage, topUp.errorMessage, discharge.errorMessage,
                  sleepPrevention.errorMessage].compactMap { $0 }
        lines += warnings
        lines += ["", "This report contains cached observations. Registered limits do not prove physical charge/discharge behavior."]
        return lines.joined(separator: "\n") + "\n"
    }
}
