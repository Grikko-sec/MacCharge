import Combine
import Darwin
import Foundation

struct BatterySessionSample: Equatable {
    let timestamp: Date
    let percentage: Double?
    let temperature: Double?
    let systemPower: Double?
    let capacityHealth: Double?
    let cycleCount: Double?
    let segment: Int
}
struct ProcessResourceSnapshot: Equatable {
    var cpuPercentage: Double?
    var residentBytes: UInt64?
}

/// Bounded, in-memory session data. Reuses successful BatteryMonitor samples;
/// no timer, subprocess, database, disk history, or redraw animation.
@MainActor
final class SessionTelemetry: ObservableObject {
    @Published private(set) var samples: [BatterySessionSample] = []
    @Published private(set) var resources = ProcessResourceSnapshot()
    private let maximumSamples: Int
    private var previousCPU: Double?
    private var previousUptime: TimeInterval?
    private var segment = 0
    private var pendingBreak = false
    init(maximumSamples: Int = 360) { self.maximumSamples = max(2, maximumSamples) }
    func record(_ value: BatterySnapshot) {
        guard value.timestamp.timeIntervalSince1970.isFinite else { return }
        if let previous = samples.last {
            let interval = value.timestamp.timeIntervalSince(previous.timestamp)
            if interval < 0 { reset() }
            else if interval < 4 { return }
        }
        if pendingBreak { segment &+= 1; pendingBreak = false }
        sampleResources()
        samples.append(BatterySessionSample(timestamp: value.timestamp,
            percentage: value.percentage.flatMap { (0...100).contains($0) ? Double($0) : nil },
            temperature: finite(value.temperatureCelsius), systemPower: finite(value.systemLoadWatts),
            capacityHealth: finite(value.capacityHealthPercentage),
            cycleCount: value.cycleCount.flatMap { $0 >= 0 ? Double($0) : nil }, segment: segment))
        samples.removeAll { value.timestamp.timeIntervalSince($0.timestamp) > 1800 }
        if samples.count > maximumSamples { samples.removeFirst(samples.count - maximumSamples) }
    }
    func markGap() {
        pendingBreak = true
        previousCPU = nil; previousUptime = nil
    }
    func reset() {
        samples = []
        resources = ProcessResourceSnapshot()
        previousCPU = nil; previousUptime = nil
        segment = 0; pendingBreak = false
    }
    /// Range is anchored to the latest real sample, including when paused.
    func samples(inLast minutes: Int) -> [BatterySessionSample] {
        guard let end = samples.last?.timestamp else { return [] }
        let duration = Double(min(30, max(1, minutes))) * 60
        return samples.filter { end.timeIntervalSince($0.timestamp) <= duration }
    }
    private func finite(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite ? $0 : nil }
    }
    private func sampleResources() {
        var value = ProcessResourceSnapshot()
        var usage = rusage()
        let uptime = ProcessInfo.processInfo.systemUptime
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
                Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            if let previousCPU, let previousUptime, uptime > previousUptime {
                value.cpuPercentage = max(0, (cpu - previousCPU) / (uptime - previousUptime) * 100)
            }
            previousCPU = cpu
            previousUptime = uptime
        }
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS { value.residentBytes = UInt64(info.resident_size) }
        resources = value
    }
}


/// Segment boundaries preserve actual read failures even when shorter than 15s.
enum SessionSeries {
    static func segments(_ samples: [BatterySessionSample], value: KeyPath<BatterySessionSample, Double?>) -> [[BatterySessionSample]] {
        var result: [[BatterySessionSample]] = []
        var current: [BatterySessionSample] = []
        for sample in samples {
            guard let number = sample[keyPath: value], number.isFinite else {
                if current.count >= 2 { result.append(current) }
                current = []; continue
            }
            if let previous = current.last {
                let gap = sample.timestamp.timeIntervalSince(previous.timestamp)
                if sample.segment != previous.segment || gap <= 0 || gap > 15 {
                    if current.count >= 2 { result.append(current) }
                    current = []
                }
            }
            current.append(sample)
        }
        if current.count >= 2 { result.append(current) }
        return result
    }
}
