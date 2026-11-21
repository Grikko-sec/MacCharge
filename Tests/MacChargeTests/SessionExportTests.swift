import Foundation
import Testing
@testable import MacCharge

@Test @MainActor func sessionReadFailureBreaksChartEvenForShortGaps() {
    let telemetry = SessionTelemetry()
    for seconds in [0, 5] { telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: Double(seconds)), percentage: 80)) }
    telemetry.markGap()
    for seconds in [10, 15] { telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: Double(seconds)), percentage: 79)) }
    let segments = SessionSeries.segments(telemetry.samples, value: \.percentage)
    #expect(segments.count == 2)
    #expect(segments.map(\.count) == [2, 2])
    #expect(segments.first?.first?.segment != segments.last?.first?.segment)
}

@Test @MainActor func sessionClockRollbackStartsNewTimelineAndResetClearsResources() {
    let telemetry = SessionTelemetry()
    for seconds in [100, 105, 50] { telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: Double(seconds)), percentage: 80)) }
    #expect(telemetry.samples.count == 1)
    #expect(telemetry.samples.first?.timestamp == Date(timeIntervalSince1970: 50))
    telemetry.reset()
    #expect(telemetry.samples.isEmpty && telemetry.resources == ProcessResourceSnapshot())
}

@Test @MainActor func sessionRangeAndSampleSummaryPreserveMissingValues() {
    let telemetry = SessionTelemetry()
    for seconds in stride(from: 0, through: 900, by: 5) {
        telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: Double(seconds)), percentage: 80, temperatureCelsius: 30, systemLoadWatts: 20))
    }
    let recent = telemetry.samples(inLast: 5)
    #expect(recent.first?.timestamp == Date(timeIntervalSince1970: 600))
    #expect(recent.count == 61)
    let summary = SessionSummary(samples: recent)
    #expect(summary.sampleCount == 61 && summary.duration == 300)
    #expect(abs((summary.averageTemperature ?? 0) - 30) < 0.000001 && abs((summary.averageSystemPower ?? 0) - 20) < 0.000001)
    let empty = SessionSummary(samples: [])
    #expect(empty.minimumPercentage == nil && empty.averageTemperature == nil)
}

@Test @MainActor func sessionCSVUsesUTCAndEmptyMissingFieldsWithoutNonfiniteNumbers() {
    let telemetry = SessionTelemetry()
    telemetry.record(BatterySnapshot(timestamp: Date(timeIntervalSince1970: 0), percentage: 80,
        temperatureCelsius: .nan, systemLoadWatts: .infinity))
    let text = SessionExport.csv(telemetry.samples)
    #expect(text.contains("1970-01-01T00:00:00.000Z,0,80.0,,,,\r\n"))
    #expect(!text.contains("nan") && !text.contains("inf"))
    #expect(SessionExport.csv([]).split(separator: "\n").count == 1)
}

@Test @MainActor func topUpAndSleepRequireValidFreshBatteryMeasurements() async {
    let (_, preferences, controller, _) = await managedTopUpFixture()
    let clock = Date(timeIntervalSince1970: 1000)
    let topUp = TopUpService(controller: controller, preferences: preferences, now: { clock })
    for snapshot in [BatterySnapshot(timestamp: clock.addingTimeInterval(1), percentage: 90, adapterConnected: true),
                     BatterySnapshot(timestamp: clock.addingTimeInterval(-16), percentage: 90, adapterConnected: true),
                     BatterySnapshot(timestamp: clock, percentage: 101, adapterConnected: true)] {
        #expect(!topUp.canStart(policy: preferences.loadPolicy(), snapshot: snapshot, status: .current))
    }
    #expect(topUp.canStart(policy: preferences.loadPolicy(), snapshot: BatterySnapshot(timestamp: clock, percentage: 90, adapterConnected: true), status: .current))
}
