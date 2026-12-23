import AppKit
import SwiftUI

/// Renders this app's own views without changing the user's system appearance.
@MainActor
enum UIReview {
    static func render(to directory: URL) async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A suite name that is an absolute path is stored as that file, outside ~/Library/Preferences.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("MacCharge.UIReview.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let defaults = UserDefaults(suiteName: scratch.appendingPathComponent("defaults").path)!
        let preferences = PreferencesService(defaults: defaults, applyDockVisibility: { _ in })
        let monitor = BatteryMonitor()
        let backend = NativePowerBackend()
        let compatibility = CompatibilityService(backend: backend, observeApplications: false, probe: {
            do {
                let state = try await backend.read()
                return ChargeCompatibility(nativeSupported: state.supported, observedSystemLimit: state.enabled ? state.limit : nil)
            } catch { return ChargeCompatibility(diagnostics: [error.localizedDescription]) }
        })
        let controller = ChargeController(backend: backend, preferences: preferences, compatibility: { await compatibility.refresh() })
        let model = BatteryViewModel(monitor: monitor, preferences: preferences,
            compatibility: compatibility, controller: controller)
        model.start()
        for _ in 0..<100 {
            if monitor.status == .current { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await model.controller.refresh()
        // Obtain a second real sample so session charts can be reviewed without fixtures.
        try await Task.sleep(for: .milliseconds(5200))
        monitor.refresh()
        for _ in 0..<100 {
            if model.telemetry.samples.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        defer { model.stop() }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try renderView(VStack(spacing: 18) {
                Toggle("켜짐", isOn: .constant(true))
                Toggle("꺼짐", isOn: .constant(false))
                Toggle("미지원", isOn: .constant(false)).disabled(true)
            }.toggleStyle(ChargeSwitchStyle(showsLabel: true)).padding(24), size: NSSize(width: 360, height: 180),
                appearance: appearance, to: directory.appendingPathComponent("switches-\(name).png"))
            // Illustrative records: the app itself records one reading per day.
            let days = (0..<120).map { day in
                BatteryHealthRecord(day: Calendar.current.startOfDay(for: Date().addingTimeInterval(Double(day - 119) * 86_400)),
                    maximumCapacityMAh: 8600 - day, designCapacityMAh: 8579, cycleCount: 120 + day / 2)
            }
            try renderView(Form { BatteryHealthSection(records: days) }.formStyle(.grouped), size: NSSize(width: 700, height: 330),
                           appearance: appearance, to: directory.appendingPathComponent("health-trend-\(name).png"))
            try renderView(BatteryPopover(viewModel: model), size: NSSize(width: 400, height: 550),
                           appearance: appearance, to: directory.appendingPathComponent("popover-\(name).png"))
            for section in PreferencesSection.allCases {
                try renderView(PreferencesWindow(viewModel: model, initialSection: section), size: NSSize(width: section == .dashboard ? 1100 : 700, height: 700),
                               appearance: appearance, to: directory.appendingPathComponent("settings-\(section)-\(name).png"))
                if section == .dashboard || section == .features {
                    try renderView(PreferencesWindow(viewModel: model, initialSection: section), size: NSSize(width: section == .dashboard ? 1100 : 700, height: 1120),
                        appearance: appearance, to: directory.appendingPathComponent("settings-\(section)-full-\(name).png"))
                }
            }
        }
        print("UI review rendered to \(directory.path)")
    }
    private static func renderView<V: View>(_ root: V, size: NSSize, appearance: NSAppearance.Name, to url: URL) throws {
        let canvas = root.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(appearance == .darkAqua ? Color(white: 0.10) : Color(white: 0.95))
        let view = NSHostingView(rootView: canvas.environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try png.write(to: url)
    }
}
