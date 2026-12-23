import Charts
import SwiftUI

/// One day's battery capacity, kept to show wear over months.
struct BatteryHealthRecord: Codable, Equatable, Sendable {
    let day: Date
    let maximumCapacityMAh: Int
    let designCapacityMAh: Int
    let cycleCount: Int?
    var healthPercentage: Double { Double(maximumCapacityMAh) / Double(designCapacityMAh) * 100 }
}

enum BatteryHealthLog {
    /// About two and a half years of daily records.
    static let capacity = 900

    /// The day's latest reading replaces earlier ones; nil when nothing changes.
    static func adding(_ sample: BatterySnapshot, to records: [BatteryHealthRecord],
                       calendar: Calendar = .current) -> [BatteryHealthRecord]? {
        guard let maximum = sample.maximumCapacityMAh, let design = sample.designCapacityMAh, design > 0 else { return nil }
        let record = BatteryHealthRecord(day: calendar.startOfDay(for: sample.timestamp), maximumCapacityMAh: maximum,
                                         designCapacityMAh: design, cycleCount: sample.cycleCount)
        var updated = records
        if let last = updated.last, last.day == record.day {
            guard last != record else { return nil }
            updated[updated.count - 1] = record
        } else if let last = updated.last, last.day > record.day {
            return nil // clock moved backwards: keep the history ordered
        } else {
            updated.append(record)
        }
        if updated.count > capacity { updated.removeFirst(updated.count - capacity) }
        return updated
    }
}

/// Battery detail page section: capacity relative to design, one point per day.
struct BatteryHealthSection: View {
    let records: [BatteryHealthRecord]
    var body: some View {
        Section("배터리 건강 추이") {
            if let first = records.first, let last = records.last {
                if records.count < 2 {
                    Text("하루에 한 번 기록합니다. 이틀째부터 그래프로 표시합니다.").foregroundStyle(.secondary)
                } else {
                    Chart(records, id: \.day) { record in
                        LineMark(x: .value("날짜", record.day, unit: .day), y: .value("설계 대비", record.healthPercentage))
                        PointMark(x: .value("날짜", record.day, unit: .day), y: .value("설계 대비", record.healthPercentage))
                            .symbolSize(records.count > 60 ? 0 : 18)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: FloatingPointFormatStyle<Double>().precision(.fractionLength(0))) } }
                    .frame(height: 140)
                }
                LabeledContent("기록 기간", value: "\(first.day.formatted(date: .abbreviated, time: .omitted)) – \(last.day.formatted(date: .abbreviated, time: .omitted)) · \(records.count)일")
                LabeledContent("설계 대비 최대 용량", value: String(format: "%.1f%% → %.1f%%", first.healthPercentage, last.healthPercentage))
                LabeledContent("사이클", value: "\(first.cycleCount.map(String.init) ?? "N/A") → \(last.cycleCount.map(String.init) ?? "N/A")")
            } else {
                Text("배터리 정보를 읽으면 하루에 한 번 기록합니다.").foregroundStyle(.secondary)
            }
        }
    }
}
