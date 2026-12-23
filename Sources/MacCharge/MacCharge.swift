import AppKit
import Combine
import SwiftUI

@main
enum MacChargeEntry {
    @MainActor
    static func main() async {
        if let index = CommandLine.arguments.firstIndex(of: "--render-ui"), CommandLine.arguments.count > index + 1 {
            do { try await UIReview.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])) }
            catch { print("UI render error: \(error.localizedDescription)") }
            return
        }
        if CommandLine.arguments.contains("--diagnose") {
            do {
                let snapshot = try await SystemBatteryReader().read()
                print("Battery: \(snapshot.percentage.map(String.init) ?? "N/A")% | \(snapshot.state.rawValue)")
                print("Adapter: \(snapshot.adapterConnected.map(String.init) ?? "N/A")")
                print("Capacity mAh: \(snapshot.currentCapacityMAh.map(String.init) ?? "N/A") / \(snapshot.maximumCapacityMAh.map(String.init) ?? "N/A") | design \(snapshot.designCapacityMAh.map(String.init) ?? "N/A")")
                print("Cycles: \(snapshot.cycleCount.map(String.init) ?? "N/A") | temperature: \(snapshot.temperatureCelsius.map { String($0) } ?? "N/A")")
                print("Calibration request: \(snapshot.calibrationRequested.map(String.init) ?? "N/A")")
                let service = CompatibilityService()
                let result = await service.refresh()
                print("Compatibility: \(result.summary)")
                print("System registered limit: \(result.observedSystemLimit.map(String.init) ?? "N/A")")
                for diagnostic in result.diagnostics { print(diagnostic) }
            } catch { print("ERROR: \(error.localizedDescription)") }
            return
        }
        runApplication()
    }
}

@MainActor
private func runApplication() {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    static var model: BatteryViewModel?
    static var settingsWindow: NSWindow?
    private static var preferencesSection: PreferencesSection = .dashboard
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var observation: AnyCancellable?
    private var lastStatusPresentation: StatusPresentation?
    private let instanceLock = AppInstanceLock()
    private var settingsRequestObserver: NSObjectProtocol?
    private var popoverKeyMonitor: Any?
    private static let settingsRequest = Notification.Name("com.maccharge.MacCharge.showSettings")
    private struct StatusPresentation: Equatable {
        let title: String
        let accessibility: String
        let percentage: Int?
        let charging: Bool
        let discharging: Bool
        let adapter: Bool?
        let showPercentage: Bool
        let actualState: String
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            guard try instanceLock.acquire() else {
                DistributedNotificationCenter.default().postNotificationName(Self.settingsRequest,
                    object: "com.maccharge.MacCharge", userInfo: nil, deliverImmediately: true)
                NSApp.terminate(nil)
                return
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "MacCharge를 시작할 수 없습니다."
            alert.informativeText = "단일 실행 잠금을 준비하지 못했습니다. " + error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        settingsRequestObserver = DistributedNotificationCenter.default().addObserver(forName: Self.settingsRequest,
            object: "com.maccharge.MacCharge", queue: .main) { _ in
                MainActor.assumeIsolated { Self.showSettings() }
            }
        let model = BatteryViewModel()
        Self.model = model
        installMainMenu()
        AppUpdater.shared.start()
        let hosting = NSHostingController(rootView: BatteryPopover(viewModel: model))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.behavior = .transient
        // ←↓ / →↑ step the limit by 5%, Return applies, while the popover is key.
        popoverKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode, windowNumber = event.windowNumber
            let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, plain, self.popover.isShown, let model = Self.model,
                      windowNumber == self.popover.contentViewController?.view.window?.windowNumber else { return false }
                switch keyCode {
                case 123, 125: model.stepLimit(by: -5)
                case 124, 126: model.stepLimit(by: 5)
                case 36, 76: Task { await model.applyLimitNow() }
                default: return false
                }
                return true
            }
            return handled ? nil : event
        }
        popover.animates = false
        observation = model.objectWillChange.handleEvents(receiveOutput: { _ in
            PowerTrace.record("ui.status.enqueue")
        }).receive(on: DispatchQueue.main).sink { [weak self] _ in
            PowerTrace.record("ui.status.receive")
            self?.updateStatusItem()
        }
        model.start()
        updateStatusItem()
        if AppLaunchPresentation.shouldOpenSettings(loginLaunch: AppLaunchPresentation.isLoginLaunch,
            firstLaunch: model.preferences.needsFirstLaunchPresentation,
            forced: Bundle.main.object(forInfoDictionaryKey: "MacChargeShowSettingsOnLaunch") as? Bool == true) {
            model.preferences.markFirstLaunchPresented()
            // Present after AppKit's initial launch/layout transaction completes.
            DispatchQueue.main.async { Self.showSettings() }
        }
    }
    private func updateStatusItem() {
        guard let model = Self.model else { return }
        if !model.preferences.showMenuBarIcon {
            popover.performClose(nil)
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            lastStatusPresentation = nil
            return
        }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "MacChargeBatteryStatus"
            item.isVisible = true
            item.button?.target = self
            item.button?.action = #selector(togglePopover(_:))
            statusItem = item
        }
        guard let button = statusItem?.button else { return }
        let presentation = StatusPresentation(title: model.preferences.showBatteryPercentage ? model.menuBarText : "",
            accessibility: model.menuBarText, percentage: model.monitor.snapshot?.percentage,
            charging: model.displaysCharging,
            discharging: model.monitor.snapshot?.isDrawingBatteryPower == true, adapter: model.monitor.snapshot?.adapterConnected,
            showPercentage: model.preferences.showBatteryPercentage, actualState: model.actualStateText)
        guard lastStatusPresentation != presentation else { return }
        lastStatusPresentation = presentation
        button.title = model.preferences.showBatteryPercentage ? model.menuBarText : ""
        button.image = MenuBarBatteryIcon.make(percentage: model.monitor.snapshot?.percentage,
                                              isCharging: model.displaysCharging,
                                              adapterConnected: model.monitor.snapshot?.adapterConnected,
                                              isDischarging: model.monitor.snapshot?.isDrawingBatteryPower == true)
        button.imagePosition = model.preferences.showBatteryPercentage ? .imageTrailing : .imageOnly
        // Let the status bar resolve template ink against its own wallpaper /
        // appearance; app-wide forced black/white can disappear in the menu bar.
        button.contentTintColor = nil
        button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        button.toolTip = "MacCharge · \(model.actualStateText)"
        button.setAccessibilityLabel("MacCharge \(model.menuBarText)")
        PowerTrace.record("ui.status.applied", PowerTrace.describe(model.monitor.snapshot))
    }
    @objc private func checkForUpdates(_ sender: Any?) {
        AppUpdater.shared.check(userInitiated: true)
        if !popover.isShown { togglePopover(sender) }
    }
    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(sender) }
        else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
    static func showBatteryStatus() {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.togglePopover(nil)
    }
    @objc private func openPreferences(_ sender: Any?) { Self.showSettings() }
    private func installMainMenu() {
        let mainMenu = NSMenu()
        let item = NSMenuItem()
        let appMenu = NSMenu(title: "MacCharge")
        let battery = NSMenuItem(title: "배터리 상태 보기", action: #selector(togglePopover(_:)), keyEquivalent: "b")
        battery.target = self
        appMenu.addItem(battery)
        let settings = NSMenuItem(title: "MacCharge 설정…", action: #selector(openPreferences(_:)), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        let update = NSMenuItem(title: "업데이트 확인…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        update.target = self
        appMenu.addItem(update)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "MacCharge 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        appMenu.addItem(quit)
        item.submenu = appMenu
        mainMenu.addItem(item)
        NSApp.mainMenu = mainMenu
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(togglePopover(_:)) || statusItem != nil
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.showSettings()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        Self.model?.stop()
        if let settingsRequestObserver { DistributedNotificationCenter.default().removeObserver(settingsRequestObserver) }
        if let popoverKeyMonitor { NSEvent.removeMonitor(popoverKeyMonitor) }
        instanceLock.release()
    }
    static func sizePreferences(for section: PreferencesSection) {
        preferencesSection = section
        guard let window = settingsWindow else { return }
        window.contentMinSize = NSSize(width: section == .dashboard ? 900 : 700, height: 650)
        let requested = NSSize(width: section == .dashboard ? 1100 : 700, height: 700)
        if window.contentLayoutRect.size != requested { window.setContentSize(requested) }
        if let screen = window.screen ?? NSScreen.main {
            var frame = window.frame
            let visible = screen.visibleFrame
            if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - frame.width) }
            if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
            window.setFrame(frame, display: true)
        }
    }
    static func showSettings() {
        guard let model else { return }
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PreferencesWindow(viewModel: model)))
            window.title = "MacCharge 설정"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.setContentSize(NSSize(width: 1100, height: 700))
            window.contentMinSize = NSSize(width: 900, height: 650)
            window.setFrameAutosaveName("MacChargePreferences")
            if !window.setFrameUsingName("MacChargePreferences") { window.center() }
            settingsWindow = window
        }
        sizePreferences(for: preferencesSection)
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct BatteryPopover: View {
    @ObservedObject var viewModel: BatteryViewModel
    @ObservedObject var updater = AppUpdater.shared
    @State private var showDetails = false
    @FocusState private var limitFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(width: 400)
        .frame(maxHeight: max(380, (NSScreen.main?.visibleFrame.height ?? 800) - 100))
        .background(surfaceColor.ignoresSafeArea())
        .background {
            if PowerTrace.enabled {
                PowerTraceView(surface: "popover", snapshot: viewModel.monitor.snapshot)
            }
        }
    }
    private var content: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                limitControl
                Spacer(minLength: 0)
                Button { Task { await viewModel.setEnabled(false) } } label: {
                    Label("해제", systemImage: "minus.circle")
                }
                .disabled(!viewModel.controller.hasRecoveryRecord || viewModel.controller.isBusy || !viewModel.compatibility.result.canApply || viewModel.topUp.hasPendingSession)
                Button { Task { await viewModel.applyLimitNow() } } label: {
                    Label(viewModel.requiresSystemSettingTakeover ? "인계·적용" : "적용", systemImage: "plus.circle")
                }
                .disabled(!canApply)
                Button { AppDelegate.showSettings() } label: { Image(systemName: "square.grid.2x2") }
                    .accessibilityLabel("설정 열기")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            VStack(spacing: 5) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(nsColor: .separatorColor).opacity(0.35))
                        if let percentage = viewModel.monitor.snapshot?.percentage {
                            Capsule().fill(Color.accentColor)
                                .frame(width: geometry.size.width * CGFloat(percentage) / 100)
                        }
                        if let limit = viewModel.appliedLimit {
                            // Registered limit marker: where charging stops on this bar.
                            Capsule().fill(Color.primary.opacity(0.85))
                                .frame(width: 3, height: 20)
                                .offset(x: geometry.size.width * CGFloat(limit) / 100 - 1.5)
                                .accessibilityHidden(true)
                        }
                        HStack {
                            Image(systemName: viewModel.batterySymbol)
                            Text(viewModel.percentageText).monospacedDigit()
                            if viewModel.isStale { Text("이전 값") }
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 28)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("잔량 \(viewModel.percentageText)\(viewModel.appliedLimit.map { " · 상한 \($0)%" } ?? "")")
                if let behavior = viewModel.chargeBehaviorText {
                    Text(behavior).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Slider(value: Binding(get: { Double(max(80, viewModel.policy.limit)) },
                                      set: { viewModel.setLimitAndApplySoon(Int($0)) }), in: 80...100, step: 5)
                    .disabled(viewModel.compatibility.result.nativeSupported != true || viewModel.controller.isBusy || viewModel.topUp.hasPendingSession)
                    .tint(.gray)
                    .accessibilityLabel("충전 상한 · 80–100%")
                HStack {
                    Text("80%")
                    Spacer()
                    Text("50–79% 미지원")
                    Spacer()
                    Text("100%")
                }
                .font(.caption2).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("현재 충전 상태").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: viewModel.monitor.snapshot?.adapterConnected == true ? "powerplug.fill" : "battery.100percent")
                        .foregroundStyle(viewModel.monitor.snapshot?.adapterConnected == true ? .green : .secondary)
                }
                Text(viewModel.actualStateText).font(.headline)
                if viewModel.compatibility.result.competingApps.isEmpty {
                    Text(viewModel.policyStatusText).font(.caption).foregroundStyle(.secondary)
                }
                if let explanation = viewModel.stateExplanation { Text(explanation).font(.caption).foregroundStyle(.secondary) }
                if let message = viewModel.statusMessage { notice(message) }
                if let message = viewModel.controller.errorMessage { notice(message) }
                if !viewModel.compatibility.result.competingApps.isEmpty { notice(viewModel.compatibility.result.summary) }
                ForEach(viewModel.warnings, id: \.self) { notice($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(cardColor, in: RoundedRectangle(cornerRadius: 18))

            if viewModel.preferences.showPopoverPowerFlow {
            BatteryPowerFlow(adapter: viewModel.monitor.snapshot?.adapterConnected,
                state: viewModel.monitor.snapshot?.state ?? .unknown,
                stateText: viewModel.actualStateText, stale: viewModel.isStale,
                drawingBattery: viewModel.monitor.snapshot?.isDrawingBatteryPower == true)
                .padding(12).background(cardColor, in: RoundedRectangle(cornerRadius: 16))

            }
            if viewModel.preferences.showPopoverBatteryStats {
            VStack(alignment: .leading, spacing: 9) {
                summaryRow("사이클 카운트", value: viewModel.monitor.snapshot?.cycleCount.map(String.init) ?? "N/A", icon: "clock.arrow.circlepath")
                summaryRow("배터리 온도", value: viewModel.monitor.snapshot?.temperatureCelsius.map { String(format: "%.1f °C", $0) } ?? "N/A", icon: "thermometer.medium")
                summaryRow("설계 대비 최대 용량", value: viewModel.monitor.snapshot?.capacityHealthPercentage.map { String(format: "%.1f%%", $0) } ?? "N/A", icon: "heart")
                if showDetails {
                    Divider()
                    ScrollView {
                        VStack(spacing: 9) {
                            ForEach(viewModel.details) { detail in
                                HStack(alignment: .top) {
                                    Text(detail.title).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(detail.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                                }.font(.caption)
                            }
                        }
                    }.frame(height: 200)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(cardColor, in: RoundedRectangle(cornerRadius: 18))
            }
            HStack {
                if viewModel.preferences.showPopoverBatteryStats {
                    Button(showDetails ? "상세 정보 접기" : "배터리 상세 정보") { showDetails.toggle() }
                }
                Spacer()
                switch updater.phase {
                case .available(let build):
                    Button("빌드 \(build) 업데이트") { updater.install() }.foregroundStyle(.blue)
                        .help(updater.releaseNotes.isEmpty ? "설치 후 다시 실행합니다." : updater.releaseNotes)
                case .installing:
                    ProgressView().controlSize(.small)
                    Text("업데이트 중…")
                case .checking:
                    ProgressView().controlSize(.small)
                    Text("확인 중…")
                case .upToDate:
                    Button("최신 버전 (빌드 \(updater.currentBuild))") { updater.check(userInitiated: true) }
                case .failed(let message):
                    Button("업데이트 실패 · 다시 시도") { updater.install() }.foregroundStyle(.red).help(message)
                case .idle:
                    Button("업데이트 확인") { updater.check(userInitiated: true) }
                }
                Button { viewModel.monitor.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("배터리 새로 고침")
                Button("MacCharge 종료") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless).font(.caption)
        }
        .padding(16).frame(width: 400)
        // Solid background is intentional: no material/glass dependency or white-on-white transparency.
        .background(surfaceColor.ignoresSafeArea())
    }
    private var limitControl: some View {
        HStack(spacing: 2) {
            Button { viewModel.stepLimit(by: -5) } label: { Image(systemName: "minus").frame(width: 18, height: 18) }
                .disabled(!viewModel.limitEditable || viewModel.policy.limit <= 80)
                .accessibilityLabel("상한 5% 낮추기")
            Text("제한: \(viewModel.policy.limit)%")
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .frame(minWidth: 74)
            Button { viewModel.stepLimit(by: 5) } label: { Image(systemName: "plus").frame(width: 18, height: 18) }
                .disabled(!viewModel.limitEditable || viewModel.policy.limit >= 100)
                .accessibilityLabel("상한 5% 높이기")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(cardColor, in: Capsule())
        .overlay { Capsule().stroke(Color.accentColor, lineWidth: limitFocused ? 2 : 0) }
        // Keeps initial focus off "release"; arrow/Return keys are handled by the
        // AppDelegate key monitor, which SwiftUI focus inside NSPopover missed.
        .focusable(viewModel.limitEditable)
        .focused($limitFocused)
        .focusEffectDisabled()
        .defaultFocus($limitFocused, true)
        .onAppear { limitFocused = viewModel.limitEditable }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("충전 상한 \(viewModel.policy.limit)%")
        .accessibilityHint("화살표 키로 5%씩 바꾸고 Return으로 적용합니다")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: viewModel.stepLimit(by: 5)
            case .decrement: viewModel.stepLimit(by: -5)
            @unknown default: break
            }
        }
    }
    private var canApply: Bool {
        viewModel.compatibility.result.canApply && !viewModel.controller.isBusy &&
        !viewModel.topUp.hasPendingSession &&
        [80, 85, 90, 95, 100].contains(viewModel.policy.limit)
    }
    private var surfaceColor: Color { colorScheme == .dark ? Color(white: 0.10) : Color(white: 0.95) }
    private var cardColor: Color { colorScheme == .dark ? Color(white: 0.16) : .white }
    private func notice(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.caption).foregroundStyle(.primary)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
    }
    private func summaryRow(_ title: String, value: String, icon: String) -> some View {
        HStack {
            Image(systemName: icon).frame(width: 18)
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }.font(.caption)
    }
}

enum PreferencesSection: String, CaseIterable {
    case dashboard = "대시보드", charging = "충전 제어", features = "확장 기능", battery = "배터리 상세"
    case sleep = "수면 행동", energy = "에너지 사용", shortcuts = "바로 가기", popover = "팝오버"
    case menuBar = "메뉴바", general = "기타", about = "정보"
    var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .general: "gearshape"
        case .charging: "battery.100percent.bolt"
        case .sleep: "moon.fill"
        case .energy: "leaf"
        case .shortcuts: "square.stack.3d.up"
        case .popover: "rectangle.on.rectangle"
        case .features: "switch.2"
        case .battery: "battery.100percent"
        case .menuBar: "menubar.rectangle"
        case .about: "info.circle"
        }
    }
    var subtitle: String {
        switch self {
        case .dashboard: "배터리와 충전 상태를 한눈에 확인하세요."
        case .sleep: "잠자기 동작과 충전 중 유휴 잠자기 방지"
        case .energy: "시스템 에너지 상태 및 MacCharge 리소스"
        case .shortcuts: "키보드로 자주 사용하는 화면 열기"
        case .popover: "메뉴바 팝오버의 표시 항목"
        case .charging: "요청한 상한과 시스템에 등록된 값을 구분합니다."
        case .features: "지원되는 기능과 검증이 필요한 기능을 구분합니다."
        case .battery: "시스템이 제공하는 배터리 상세 정보입니다."
        case .menuBar: "배터리 아이콘과 백분율 표시를 선택하세요."
        case .general: "앱 표시 및 로그인 자동 실행을 설정하세요."
        case .about: "MacCharge 배터리 충전 관리"
        }
    }
}

struct PreferencesWindow: View {
    @ObservedObject var viewModel: BatteryViewModel
    @ObservedObject var updater = AppUpdater.shared
    @State private var section: PreferencesSection
    @FocusState private var focusedSection: PreferencesSection?
    @Environment(\.colorScheme) private var colorScheme
    init(viewModel: BatteryViewModel, initialSection: PreferencesSection = .dashboard) {
        self.viewModel = viewModel
        _section = State(initialValue: initialSection)
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                switch section {
                case .dashboard: ReferenceDashboard(model: viewModel) { section = .battery }
                case .charging: ReferenceCharging(model: viewModel) { section = .features }
                case .general: general
                case .features: features
                case .battery: details
                case .menuBar: menuBar
                case .about: about
                case .sleep: referenceSleep
                case .energy: referenceEnergy
                case .shortcuts: referenceShortcuts
                case .popover: referencePopover
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: section == .dashboard ? 900 : 700, maxWidth: .infinity,
               minHeight: 650, maxHeight: .infinity)
        .background(ReferenceStyle.background(colorScheme).ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: section) { _, value in AppDelegate.sizePreferences(for: value) }
        .onAppear { AppDelegate.sizePreferences(for: section) }
    }
    private var surface: Color { colorScheme == .dark ? Color(white: 0.10) : Color(white: 0.95) }
    private var cardColor: Color { colorScheme == .dark ? Color(white: 0.17) : .white }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            navigationButton(.dashboard)
            Divider().padding(.vertical, 10)
            sidebarHeading("배터리 관리")
            navigationButton(.charging)
            navigationButton(.sleep)
            navigationButton(.energy)
            sidebarHeading("자동화").padding(.top, 10)
            navigationButton(.shortcuts)
            sidebarHeading("모양").padding(.top, 10)
            navigationButton(.popover)
            navigationButton(.menuBar)
            navigationButton(.general)
            Spacer()
            HStack(spacing: 6) {
                Button { NSApp.terminate(nil) } label: {
                    Label("종료", systemImage: "power").font(.system(size: 12))
                }.accessibilityLabel("MacCharge 종료").disabled(viewModel.controller.isBusy)
                Spacer()
                Button { section = .about } label: { Image(systemName: "questionmark.circle") }.help("MacCharge 정보")
                Button { section = .general } label: { Image(systemName: "gearshape") }.help("일반 설정")
            }.buttonStyle(.bordered).controlSize(.small).padding(.bottom, 16)
        }
        .padding(.horizontal, 16).padding(.top, 40).frame(width: 200).frame(maxHeight: .infinity)
        .background(ReferenceStyle.sidebar(colorScheme).ignoresSafeArea())
    }
    private func sidebarHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 3)
    }
    private func navigationButton(_ item: PreferencesSection) -> some View {
        Button { section = item; focusedSection = item } label: {
            Label(item.rawValue, systemImage: item.icon)
                .font(.system(size: 14, weight: section == item ? .bold : .medium))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 32)
                .foregroundStyle(section == item ? Color.accentColor : Color.primary)
                .background(section == item ? Color.primary.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).focused($focusedSection, equals: item).focusEffectDisabled()
        .accessibilityAddTraits(section == item ? .isSelected : [])
    }
    private var menuBar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("메뉴 막대 아이콘 스타일").font(.system(size: 14, weight: .bold))
                ReferenceCard {
                    HStack(spacing: 12) {
                        ForEach([MenuBarBatteryIcon.State.charging, .holding, .unplugged], id: \.rawValue) { state in
                            VStack(spacing: 16) {
                                HStack(spacing: 6) {
                                    if viewModel.preferences.showBatteryPercentage {
                                        Text(viewModel.percentageText).font(.system(size: 13)).monospacedDigit()
                                    }
                                    if let icon = MenuBarBatteryIcon.image(for: state) {
                                        Image(nsImage: icon).renderingMode(.template)
                                            .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                                            .accessibilityLabel(state.title)
                                    }
                                }.frame(height: 32)
                                Text(state.title).font(.system(size: 13, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }.padding(.vertical, 10)
                }
                Toggle("배터리 백분율 표시", isOn: Binding(get: { viewModel.preferences.showBatteryPercentage },
                    set: { viewModel.preferences.setShowBatteryPercentage($0) }))
                    .toggleStyle(.checkbox).disabled(!viewModel.preferences.showMenuBarIcon)
                HStack {
                    Label("메뉴바 아이콘 표시", systemImage: "menubar.rectangle")
                    Spacer()
                    Toggle("메뉴바 아이콘 표시", isOn: Binding(get: { viewModel.preferences.showMenuBarIcon }, set: {
                        viewModel.preferences.setVisibility(dock: viewModel.preferences.showDockIcon, menuBar: $0)
                    })).labelsHidden().disabled(!viewModel.preferences.showDockIcon)
                }.toggleStyle(ChargeSwitchStyle()).tint(.blue)
                Text("백분율을 숨겨도 상태 아이콘은 유지됩니다. 전원 연결과 충전 상태에 따라 자동으로 바뀝니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }.font(.system(size: 13)).padding(20).padding(.top, 12)
        }
    }
    private var general: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Label("로그인 시 자동 실행", systemImage: "arrow.right.to.line")
                    Spacer()
                    Toggle("로그인 시 자동 실행", isOn: Binding(get: { viewModel.login.enabled }, set: { viewModel.login.setEnabled($0) }))
                        .labelsHidden().disabled(!viewModel.login.isAppBundle)
                }
                if viewModel.login.requiresApproval {
                    Button("시스템 설정에서 로그인 항목 허용") { viewModel.login.openSettings() }
                }
                if let message = viewModel.login.errorMessage { Text(message).font(.caption).foregroundStyle(.red) }
                HStack {
                    Label("Dock 아이콘 표시", systemImage: "dock.rectangle")
                    Spacer()
                    Toggle("Dock 아이콘 표시", isOn: Binding(get: { viewModel.preferences.showDockIcon }, set: {
                        viewModel.preferences.setVisibility(dock: $0, menuBar: viewModel.preferences.showMenuBarIcon)
                    })).labelsHidden().disabled(!viewModel.preferences.showMenuBarIcon)
                }
                ReferenceCard {
                    Text("앱에 접근할 수 있도록 Dock 또는 메뉴바 아이콘 하나는 표시합니다. 설정은 자동 저장되며, 모양은 시스템 라이트·다크 모드를 따릅니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ReferenceCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("업데이트", systemImage: "arrow.down.circle").fontWeight(.semibold)
                        Text("현재 빌드 \(updater.currentBuild) · GitHub Release를 실행할 때와 6시간마다 확인합니다.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("업데이트 확인") { updater.check(userInitiated: true) }
                                .disabled(updater.phase == .checking || updater.phase == .installing)
                            switch updater.phase {
                            case .checking: ProgressView().controlSize(.small); Text("확인 중…").font(.caption)
                            case .upToDate: Text("최신 버전입니다.").font(.caption).foregroundStyle(.secondary)
                            case .available(let build): Button("빌드 \(build) 설치 후 다시 실행") { updater.install() }
                            case .installing: ProgressView().controlSize(.small); Text("업데이트 중…").font(.caption)
                            case .failed(let message): Text(message).font(.caption).foregroundStyle(.red)
                            case .idle: EmptyView()
                            }
                        }
                        if case .available = updater.phase, !updater.releaseNotes.isEmpty {
                            Text(updater.releaseNotes).font(.caption).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                ReferenceCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("설정 복원 및 제거 준비", systemImage: "arrow.uturn.backward.circle").fontWeight(.semibold)
                        Text("잠자기 방지를 끄고, MacCharge가 저장한 원래 충전 설정으로 복원한 뒤 로그인 실행을 해제합니다. 앱 파일은 삭제하지 않습니다.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("충전 설정 복원 및 제거 준비") { Task { await viewModel.restoreForRemoval() } }
                                .disabled(viewModel.isPreparingRemoval || viewModel.controller.isBusy || viewModel.topUp.isBusy)
                            if viewModel.isPreparingRemoval { ProgressView().controlSize(.small) }
                        }
                        if let message = viewModel.removalMessage { Text(message).font(.caption).textSelection(.enabled) }
                    }
                }
            }.font(.system(size: 13)).toggleStyle(ChargeSwitchStyle()).tint(.blue).padding(20).padding(.top, 12)
        }.onAppear { viewModel.login.refresh() }
    }
    private var features: some View { ChargeFeaturesView(viewModel: viewModel) }
    private var details: some View {
        Form {
            BatteryHealthSection(records: viewModel.healthHistory)
            if viewModel.isStale { Text("이전 성공 값입니다. 현재 상태와 다를 수 있습니다.").foregroundStyle(.orange) }
            ForEach(viewModel.details) { LabeledContent($0.title, value: $0.value) }
        }.formStyle(.grouped)
    }
    private var about: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80)
            Text("MacCharge 1.0").font(.title2.bold())
            Text("배터리 충전 관리").foregroundStyle(.secondary)
            Text("상한 설정 등록과 실제 충전 상태를 구분해 표시합니다. macOS는 배터리 상태 추정을 위해 설정된 상한보다 더 충전할 수 있습니다. 재부팅·잠자기 중 유지 시험은 별도로 확인해야 합니다.")
                .font(.caption).multilineTextAlignment(.center).padding(.horizontal, 30)
            Text("로컬 개발용 서명 · 배포용 공증 전").font(.caption).foregroundStyle(.secondary)
        }
    }
}
