import Darwin
import Foundation
import os
import SwiftUI

/// Opt-in, read-only timing diagnostics. All stages use one system-wide clock.
struct PowerTraceEvent: Equatable, Sendable {
    let id: UUID
    let source: String

    init(source: String) {
        self.id = UUID()
        self.source = source
    }
}

enum PowerTrace {
    @TaskLocal static var events: [PowerTraceEvent] = []
    static let enabled = CommandLine.arguments.contains("--trace-power") ||
        ProcessInfo.processInfo.environment["MACCHARGE_TRACE_POWER"] == "1"
    private static let logger = Logger(subsystem: "com.maccharge", category: "PowerTrace")
    private static let timebase: mach_timebase_info_data_t = {
        var value = mach_timebase_info_data_t()
        mach_timebase_info(&value)
        return value
    }()

    static func newEvents(source: String) -> [PowerTraceEvent] {
        enabled ? [PowerTraceEvent(source: source)] : []
    }

    static func identify(_ events: [PowerTraceEvent]) -> String {
        events.map { "\($0.source):\($0.id.uuidString)" }.joined(separator: ",")
    }

    static func record(_ stage: String, _ details: @autoclosure () -> String = "", events: [PowerTraceEvent]? = nil) {
        guard enabled else { return }
        let ticks = mach_continuous_time()
        let milliseconds = Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
        let origin = identify(events ?? self.events)
        let mode = Thread.isMainThread ? CFRunLoopCopyCurrentMode(CFRunLoopGetMain()).map { String(describing: $0) } ?? "none" : "off-main"
        let message = "mono_ms=\(String(format: "%.3f", milliseconds)) stage=\(stage) events=\(origin.isEmpty ? "none" : origin) mode=\(mode) \(details())"
        logger.info("\(message, privacy: .public)")
    }

    static func describe(_ snapshot: BatterySnapshot?) -> String {
        guard let snapshot else { return "sample=nil" }
        return "sample=\(snapshot.timestamp.timeIntervalSince1970) adapter=\(snapshot.adapterConnected.map(String.init) ?? "nil") state=\(snapshot.state.rawValue) current_mA=\(snapshot.currentMA.map(String.init) ?? "nil")"
    }

    static func raw(_ stage: String, properties: [String: Any]?, keys: [String]) {
        guard enabled else { return }
        record(stage, json(properties: properties, keys: keys))
    }

    private static func json(properties: [String: Any]?, keys: [String]) -> String {
        guard let properties else { return "unavailable" }
        let fields = Dictionary(uniqueKeysWithValues: keys.map { ($0, properties[$0] ?? NSNull()) })
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "unserializable" }
        return string
    }
}

/// A draw callback marks AppKit drawing, not physical display scanout.
struct PowerTraceView: NSViewRepresentable {
    let surface: String
    let snapshot: BatterySnapshot?
    let dischargePhase: String

    func makeNSView(context: Context) -> TraceView { TraceView() }
    func updateNSView(_ view: TraceView, context: Context) {
        view.details = "surface=\(surface) phase=\(dischargePhase) \(PowerTrace.describe(snapshot))"
        view.events = snapshot?.traceEvents ?? []
        PowerTrace.record("ui.swiftui.update", view.details, events: view.events)
        view.needsDisplay = true
    }

    final class TraceView: NSView {
        var details = ""
        var events: [PowerTraceEvent] = []
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            PowerTrace.record("ui.appkit.draw", details, events: events)
        }
    }
}
