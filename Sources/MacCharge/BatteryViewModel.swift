import Combine
import Foundation

struct BatteryDetail: Identifiable, Equatable {
    var id: String { title }
    let title: String
    let value: String
}

@MainActor
final class BatteryViewModel: ObservableObject {
    let monitor: BatteryMonitor
    let compatibility: CompatibilityService
    private var compatibilityObservation: AnyCancellable?
    let preferences: PreferencesService
    let controller: ChargeController
    let topUp: TopUpService
    let sleepPrevention = SleepPreventionService()
    let telemetry = SessionTelemetry()
    let login = LoginService()
    private var subscriptions: [AnyCancellable] = []
    private var started = false
    private let controlRefreshInterval: TimeInterval
    private let now: () -> Date
    private var lastControlRefresh: Date?
    private var lastAdapter: Bool?
    private var controlRefreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var observation: AnyCancellable?
    @Published private(set) var policy: ChargePolicy
    @Published private(set) var isPreparingRemoval = false
    @Published private(set) var removalMessage: String?
    @Published private(set) var osUpdateFinding: OSUpdateCheck.Finding?
    @Published private(set) var healthHistory: [BatteryHealthRecord]
    private var pendingOSVersion: String?
    private let osVersion: String
    private let notifyOSUpdate: (OSUpdateCheck.Finding) -> Void
    private let notifyHeat: (_ celsius: Double, _ threshold: Double) -> Void
    private let notifyCalibration: (_ limit: Int) -> Void
    /// One alert per calibration request, re-armed when powerd clears it.
    private var calibrationAlerted = false
    /// Rising-edge latch: one alert per overheat, re-armed after cooling 2°C below the threshold.
    private var heatAlertArmed = true
    private var pendingApplyTask: Task<Void, Never>?

    init(monitor: BatteryMonitor = BatteryMonitor(), preferences: PreferencesService = PreferencesService(),
         compatibility: CompatibilityService = CompatibilityService(), controller: ChargeController? = nil,
         controlRefreshInterval: TimeInterval = 60, now: @escaping () -> Date = Date.init,
         osVersion: String = OSUpdateCheck.currentOSVersion,
         notifyOSUpdate: @escaping (OSUpdateCheck.Finding) -> Void = OSUpdateCheck.notify,
         notifyHeat: @escaping (_ celsius: Double, _ threshold: Double) -> Void = BatteryViewModel.postHeatAlert,
         notifyCalibration: @escaping (_ limit: Int) -> Void = BatteryViewModel.postCalibrationAlert) {
        self.osVersion = osVersion
        self.notifyOSUpdate = notifyOSUpdate
        self.notifyHeat = notifyHeat
        self.notifyCalibration = notifyCalibration
        self.controller = controller ?? ChargeController(preferences: preferences, compatibility: {
            await compatibility.refresh()
        })
        self.topUp = TopUpService(controller: self.controller, preferences: preferences, now: now)
        self.controlRefreshInterval = controlRefreshInterval
        self.now = now
        self.compatibility = compatibility
        self.monitor = monitor
        self.preferences = preferences
        self.policy = preferences.loadPolicy()
        self.healthHistory = preferences.batteryHealthHistory
        for publisher in [preferences.objectWillChange.eraseToAnyPublisher(),
                          self.controller.objectWillChange.eraseToAnyPublisher(),
                          topUp.objectWillChange.eraseToAnyPublisher(),
                          sleepPrevention.objectWillChange.eraseToAnyPublisher(),
                          telemetry.objectWillChange.eraseToAnyPublisher(),
                          login.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        monitor.$lastWake.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.requestControlRefresh()
            self.login.refresh()
        }.store(in: &subscriptions)
        monitor.$snapshot.compactMap { $0 }.sink { [weak self] sample in
            guard let self else { return }
            let adapterChanged = self.lastAdapter != nil && sample.adapterConnected != self.lastAdapter
            self.lastAdapter = sample.adapterConnected
            self.topUp.observe(sample, status: self.monitor.status)
            self.reviewHeat(sample)
            self.reviewCalibration(sample)
            if self.started, let updated = BatteryHealthLog.adding(sample, to: self.healthHistory) {
                self.healthHistory = updated
                self.preferences.saveBatteryHealthHistory(updated)
            }
            let due = self.lastControlRefresh.map { self.now().timeIntervalSince($0) >= self.controlRefreshInterval } ?? true
            if self.topUp.session?.phase != .restoreNeeded && (adapterChanged || due) { self.requestControlRefresh() }
        }.store(in: &subscriptions)
        monitor.$status.dropFirst().sink { [weak self] status in
            guard let self else { return }
            if status == .current, let sample = self.monitor.snapshot { self.topUp.observe(sample, status: status) }
            if self.started, status == .current, let sample = self.monitor.snapshot { self.telemetry.record(sample) }
            else if status != .current { self.telemetry.markGap() }
            self.updateSleepPrevention(status: status)
        }.store(in: &subscriptions)
        preferences.$keepAwakeUntilLimit.dropFirst().sink { [weak self] enabled in
            self?.updateSleepPrevention(enabled: enabled)
        }.store(in: &subscriptions)
        compatibility.$result.map(\.competingApps).removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.requestControlRefresh()
        }.store(in: &subscriptions)
        compatibilityObservation = compatibility.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        observation = monitor.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        topUp.resumeObservation()
        preferences.applyAppearance()
        monitor.start()
        login.refresh()
        // First launch only records the version; later launches check once after a change.
        if let checked = preferences.lastCheckedOSVersion {
            if checked != osVersion { pendingOSVersion = osVersion }
        } else {
            preferences.markOSVersionChecked(osVersion)
        }
        requestControlRefresh()
    }

    func stop() {
        started = false
        pendingApplyTask?.cancel()
        pendingApplyTask = nil
        refreshGeneration += 1
        controlRefreshTask?.cancel()
        controlRefreshTask = nil
        lastControlRefresh = nil
        lastAdapter = nil
        topUp.resetObservation()
        sleepPrevention.stop()
        monitor.stop()
    }

    /// Reuse successful battery samples as the clock: no extra timer or reads
    /// while asleep. Native settings are checked at most once/minute, plus AC
    /// transitions and wake. This path never reasserts a hardware setting.
    private func requestControlRefresh() {
        guard started, !isPreparingRemoval, controlRefreshTask == nil, !controller.isBusy else { return }
        lastControlRefresh = now()
        refreshGeneration += 1
        let token = refreshGeneration
        controlRefreshTask = Task { [weak self] in
            guard let self else { return }
            await self.controller.refresh()
            guard self.refreshGeneration == token else { return }
            self.controlRefreshTask = nil
            self.reviewOSUpdate()
        }
    }
    /// Runs after a completed settings read: notifies once per macOS version, and
    /// keeps the popover warning until a later read shows the issue resolved.
    private func reviewOSUpdate() {
        guard pendingOSVersion != nil || osUpdateFinding != nil else { return }
        let finding = OSUpdateCheck.evaluate(configuration: controller.configuration, session: preferences.controlSession)
        if let version = pendingOSVersion {
            pendingOSVersion = nil
            preferences.markOSVersionChecked(version)
            if let finding { notifyOSUpdate(finding) }
            osUpdateFinding = finding
        } else if finding == nil {
            osUpdateFinding = nil
        }
    }
    private func updateSleepPrevention(status: MonitorStatus? = nil, enabled: Bool? = nil) {
        sleepPrevention.update(enabled: started && !isPreparingRemoval && (enabled ?? preferences.keepAwakeUntilLimit),
            snapshot: monitor.snapshot, status: status ?? monitor.status,
            target: topUp.session?.phase == .active ? 100 : policy.limit)
    }

    var batterySymbol: String {
        if monitor.snapshot?.state == .charging { return "battery.100percent.bolt" }
        guard let percent = monitor.snapshot?.percentage else { return "battery.0percent" }
        let level = min(100, max(0, Int((Double(percent) / 25).rounded()) * 25))
        return "battery.\(level)percent"
    }
    var requiresSystemSettingTakeover: Bool {
        controller.requiresOwnershipTakeover ||
            (controller.configuration?.enabled == true && !controller.hasRecoveryRecord)
    }
    var hasPendingLimit: Bool {
        !topUp.hasPendingSession && controller.isManaged && controller.configuration?.limit != policy.limit
    }
    var policyStatusText: String {
        if topUp.hasPendingSession { return "Top Up · " + topUp.statusText }
        if hasPendingLimit {
            return "Not Applied · 요청 \(policy.limit)% / 등록 \(controller.configuration.map { String($0.limit) } ?? "N/A")%"
        }
        return controller.message
    }
    var percentageText: String { monitor.snapshot?.percentage.map { "\($0)%" } ?? "N/A" }
    var nativeLimitText: String {
        guard let value = controller.configuration else { return "N/A" }
        return value.enabled ? "\(value.limit)% · 켜짐" : "꺼짐 · 저장값 \(value.limit)%"
    }
    var controlReadText: String {
        controller.lastReadAt?.formatted(date: .omitted, time: .standard) ?? "N/A"
    }
    var batteryReadStatus: String {
        switch monitor.status {
        case .current: "정상"
        case .failed: "조회 오류"
        case .sleeping: "잠자기"
        case .loading: "갱신 중"
        case .stopped: "중지됨"
        }
    }
    var lowPowerModeText: String { ProcessInfo.processInfo.isLowPowerModeEnabled ? "켜짐" : "꺼짐" }
    var thermalPressureText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "정상"
        case .fair: "보통"
        case .serious: "높음"
        case .critical: "매우 높음"
        @unknown default: "N/A"
        }
    }
    var isStale: Bool { monitor.snapshot != nil && monitor.status != .current }
    var menuBarText: String {
        switch monitor.status {
        case .failed: return "\(percentageText) ⚠︎"
        case .sleeping, .loading, .stopped: return isStale ? "\(percentageText) ·" : percentageText
        case .current: return percentageText
        }
    }
    var actualStateText: String {
        // Only the hardware sample determines this label. Policy never overrides it.
        switch monitor.snapshot?.state ?? .unknown {
        case _ where displaysCharging: "충전 중"
        case .charging: "충전 중"
        case .discharging: "방전 중"
        case .fullyCharged: "충전 완료"
        // AC attached but the pack supplies the Mac (measured current), as the menu icon shows.
        case .notCharging: monitor.snapshot?.isDrawingBatteryPower == true ? "배터리 사용 중" : "충전 중지"
        case .unknown: "Unknown"
        }
    }
    var adapterText: String {
        monitor.snapshot?.adapterConnected.map { $0 ? "Connected" : "Disconnected" } ?? "N/A"
    }
    /// The limit registered in macOS (last successful read), or nil when charging is unlimited.
    var appliedLimit: Int? {
        guard let configuration = controller.configuration, configuration.enabled, configuration.limit < 100 else { return nil }
        return configuration.limit
    }
    /// Charging as the stock macOS icon shows it. After attach the charger chip
    /// waits ~60 s (56–60 s measured, ChargerData reason codes vary) although macOS
    /// already intends to charge, so below the limit that window counts as charging.
    var displaysCharging: Bool {
        guard let sample = monitor.snapshot else { return false }
        if sample.state == .charging { return true }
        guard sample.state == .notCharging, sample.adapterConnected == true, !sample.isDrawingBatteryPower,
              let attached = monitor.lastAdapterChange, let percent = sample.percentage,
              (0..<Self.chargeStartWindow).contains(sample.timestamp.timeIntervalSince(attached)) else { return false }
        return percent < (isCalibrating ? 100 : appliedLimit ?? 100)
    }
    static let chargeStartWindow: TimeInterval = 90
    /// macOS's periodic charge-to-full, which the native limit cannot stop: powerd's
    /// request, or (if that signal is missing) charging above the registered limit.
    var isCalibrating: Bool {
        guard let sample = monitor.snapshot, sample.adapterConnected == true,
              let percent = sample.percentage, percent < 100 else { return false }
        if sample.calibrationRequested == true { return sample.state == .charging || sample.state == .notCharging }
        return sample.state == .charging && appliedLimit.map { percent > $0 } == true
    }
    /// What macOS will do next under the registered limit. Measured on this Mac:
    /// powerd re-reads the limit about once a minute, so after raising it charging
    /// resumes within ~1 minute (43s and ~60s observed), even 5% below the limit.
    var chargeBehaviorText: String? {
        guard let limit = appliedLimit, let sample = monitor.snapshot, let percent = sample.percentage else { return nil }
        if sample.adapterConnected == false { return "배터리 사용 중 · 연결하면 \(limit)%까지 충전" }
        // Charging above the limit is macOS's periodic charge-to-full (calibration, measured
        // after 21 days without a full charge); the native limit cannot stop it.
        if sample.state == .charging { return isCalibrating ? "macOS 보정 충전 중 · 100%까지" : "\(limit)%까지 충전 중" }
        if sample.state == .fullyCharged { return "100% 충전 완료 · 이후 \(limit)%로 관리" }
        if sample.isDrawingBatteryPower { return percent > limit ? "상한 \(limit)%까지 배터리 사용 중" : "배터리 사용 중 · 외부 전원 연결됨" }
        if isCalibrating { return "곧 100%까지 macOS 보정 충전 (최대 약 1분)" }
        if percent >= limit { return "상한 \(limit)% 도달 · 충전 중지" }
        return "곧 \(limit)%까지 충전 (최대 약 1분)"
    }
    var stateExplanation: String? {
        guard monitor.snapshot?.state == .notCharging, monitor.snapshot?.adapterConnected == true else { return nil }
        if monitor.snapshot?.isDrawingBatteryPower == true { return "외부 전원 연결됨 · 배터리 전력을 사용하고 있습니다." }
        return "외부 전원 연결됨 · 시스템이 충전하지 않는 상태입니다."
    }
    var statusMessage: String? {
        switch monitor.status {
        case .failed(let message):
            return message + (monitor.snapshot == nil ? "" : " 마지막 성공 값이며 현재 상태가 아닐 수 있습니다.")
        case .sleeping: return "잠자기 중 · 갱신이 일시 중지되었습니다."
        case .loading: return "배터리 정보를 갱신하고 있습니다."
        case .stopped: return "배터리 모니터링이 중지되었습니다."
        case .current: return nil
        }
    }
    var warnings: [String] {
        (monitor.snapshot?.warnings ?? []) + [monitor.notificationWarning, temperatureWarning,
            osUpdateFinding.map { "\($0.title). \($0.body)" }].compactMap { $0 }
    }
    private func reviewHeat(_ sample: BatterySnapshot) {
        guard started, let celsius = sample.temperatureCelsius else { return }
        let threshold = preferences.temperatureWarningThreshold
        if celsius < threshold - 2 { heatAlertArmed = true; return }
        guard preferences.temperatureWarningEnabled, monitor.status == .current, sample.isFresh(at: now()),
              celsius >= threshold, heatAlertArmed else { return }
        heatAlertArmed = false
        notifyHeat(celsius, threshold)
    }
    private func reviewCalibration(_ sample: BatterySnapshot) {
        guard let requested = sample.calibrationRequested else { return }
        guard requested else { calibrationAlerted = false; return }
        guard started, !calibrationAlerted, let limit = appliedLimit else { return }
        calibrationAlerted = true
        notifyCalibration(limit)
    }
    nonisolated static func postCalibrationAlert(limit: Int) {
        SystemNotification.post(id: "MacCharge.calibration", title: "macOS 배터리 보정 충전",
            body: "마지막 완충 후 오래 지나 macOS가 \(limit)% 상한을 잠시 넘겨 100%까지 충전합니다. 정상 동작이며, 완충 후 배터리를 사용해 \(limit)% 아래로 내려가면 다시 상한이 적용됩니다.")
    }
    nonisolated static func postHeatAlert(celsius: Double, threshold: Double) {
        SystemNotification.post(id: "MacCharge.heatProtection", title: "배터리 온도가 높습니다",
            body: String(format: "배터리 %.1f°C · 기준 %.0f°C. 고부하 작업을 줄이거나 전원을 분리해 열을 낮추세요. MacCharge는 충전을 자동 중단하지 않습니다.",
                         celsius, threshold))
    }
    var temperatureWarning: String? {
        guard preferences.temperatureWarningEnabled, monitor.status == .current,
              let value = monitor.snapshot?.temperatureCelsius,
              value >= preferences.temperatureWarningThreshold else { return nil }
        return String(format: "온도 알림 · %.1f°C (설정 기준 %.0f°C). 알림만 표시하며 충전을 중단하지 않습니다.",
                      value, preferences.temperatureWarningThreshold)
    }
    var details: [BatteryDetail] {
        let value = monitor.snapshot
        return [
            BatteryDetail(title: "충전율", value: percentageText),
            BatteryDetail(title: "실제 상태", value: actualStateText),
            BatteryDetail(title: "전원 어댑터", value: adapterText),
            BatteryDetail(title: "현재 용량", value: capacity(value?.currentCapacityMAh)),
            BatteryDetail(title: "설계 용량", value: capacity(value?.designCapacityMAh)),
            BatteryDetail(title: "최대 충전 용량", value: capacity(value?.maximumCapacityMAh)),
            BatteryDetail(title: "사이클 수", value: value?.cycleCount.map(String.init) ?? "N/A"),
            BatteryDetail(title: "배터리 온도", value: value?.temperatureCelsius.map { String(format: "%.1f °C", $0) } ?? "N/A"),
            BatteryDetail(title: "배터리 건강 상태", value: value?.health ?? "N/A"),
            BatteryDetail(title: "배터리 전류", value: value?.currentMA.map { String(format: "%.2f A", Double($0) / 1_000) } ?? "N/A"),
            BatteryDetail(title: "배터리 전압", value: value?.voltageMV.map { String(format: "%.2f V", Double($0) / 1_000) } ?? "N/A"),
            BatteryDetail(title: "배터리 전력", value: value?.batteryPowerWatts.map { String(format: "%.2f W", $0) } ?? "N/A"),
            BatteryDetail(title: "시스템 부하", value: value?.systemLoadWatts.map { String(format: "%.2f W", $0) } ?? "N/A"),
            BatteryDetail(title: "설계 대비 최대 용량", value: value?.capacityHealthPercentage.map { String(format: "%.1f%%", $0) } ?? "N/A"),
            BatteryDetail(title: "충전 완료까지", value: duration(value?.minutesToFull)),
            BatteryDetail(title: "사용 가능 예상 시간", value: duration(value?.minutesToEmpty)),
            BatteryDetail(title: "마지막 성공 갱신", value: value?.timestamp.formatted(date: .omitted, time: .standard) ?? "N/A"),
            BatteryDetail(title: "전원 연결 변경 감지", value: monitor.lastAdapterChange?.formatted(date: .omitted, time: .standard) ?? "N/A"),
            BatteryDetail(title: "마지막 깨우기", value: monitor.lastWake?.formatted(date: .omitted, time: .standard) ?? "N/A")
        ]
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isPreparingRemoval, !topUp.hasPendingSession else { return }
        if enabled { await controller.apply(limit: policy.limit, takeOverSystemSetting: requiresSystemSettingTakeover) }
        else { await controller.restore() }
        policy = preferences.loadPolicy()
        _ = await compatibility.refresh()
    }
    func refreshAll() async {
        guard !isPreparingRemoval else { return }
        monitor.refresh()
        await controller.refresh()
        login.refresh()
        lastControlRefresh = now()
    }
    func applyLimit(takeOverSystemSetting: Bool = false) async {
        guard !isPreparingRemoval, !topUp.hasPendingSession else { return }
        await controller.apply(limit: policy.limit, takeOverSystemSetting: takeOverSystemSetting)
        policy = preferences.loadPolicy()
        _ = await compatibility.refresh()
    }
    func restoreForRemoval() async {
        guard !isPreparingRemoval, !controller.isBusy, !topUp.isBusy else { return }
        isPreparingRemoval = true
        removalMessage = nil
        topUp.resetObservation()
        defer {
            isPreparingRemoval = false
            if started { topUp.resumeObservation() }
        }
        preferences.setKeepAwakeUntilLimit(false)
        sleepPrevention.stop()
        await restoreChargeSettings()
        guard !controller.hasRecoveryRecord, !topUp.hasPendingSession else {
            removalMessage = controller.errorMessage ?? topUp.errorMessage ?? "복원을 완료하지 못했습니다. 복원을 다시 시도하세요."
            return
        }
        login.refresh()
        if login.enabled || login.requiresApproval { login.setEnabled(false) }
        guard !login.enabled, !login.requiresApproval, login.errorMessage == nil, !sleepPrevention.isActive else {
            removalMessage = login.errorMessage ?? sleepPrevention.errorMessage ?? "로그인 항목과 잠자기 방지 상태를 확인하세요."
            return
        }
        removalMessage = "충전 설정을 복원하고 잠자기 방지·로그인 실행을 해제했습니다. 앱을 종료한 뒤 제거할 수 있습니다."
    }
    func restoreChargeSettings() async {
        guard !controller.isBusy, !topUp.isBusy else { return }
        let hadValidOwnership = controller.hasRecoveryRecord && !preferences.hasCorruptRecoveryRecord
        await controller.restore()
        if controller.errorMessage == nil { topUp.clearAfterSystemRestore(allowCorrupt: hadValidOwnership) }
        policy = preferences.loadPolicy()
    }
    func setLimit(_ value: Int) {
        guard !isPreparingRemoval, !topUp.hasPendingSession else { return }
        policy.limit = min(100, max(50, value))
        preferences.save(policy)
    }
    /// Popover edits apply on their own once the user pauses, so rapid steps
    /// write once with the final value. A takeover of another app's setting
    /// still needs the explicit button; an already-registered value is not rewritten.
    func setLimitAndApplySoon(_ value: Int, after delay: Duration = .seconds(1)) {
        setLimit(value)
        pendingApplyTask?.cancel()
        pendingApplyTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.pendingApplyTask = nil
            let target = NativeChargeConfiguration(enabled: self.policy.limit < 100, limit: self.policy.limit)
            guard self.started, self.compatibility.result.canApply, !self.requiresSystemSettingTakeover,
                  [80, 85, 90, 95, 100].contains(self.policy.limit),
                  !(self.controller.isManaged && self.controller.configuration == target) else { return }
            await self.applyLimit()
        }
    }
    var limitEditable: Bool {
        compatibility.result.nativeSupported == true && !controller.isBusy &&
        !topUp.hasPendingSession && !isPreparingRemoval
    }
    /// One popover step on the native 80–100% / 5% grid, shared by the −/+ buttons and arrow keys.
    func stepLimit(by delta: Int) {
        guard limitEditable else { return }
        let current = [80, 85, 90, 95, 100].contains(policy.limit) ? policy.limit : 80
        setLimitAndApplySoon(min(100, max(80, current + delta)))
    }
    func applyLimitNow() async {
        pendingApplyTask?.cancel()
        pendingApplyTask = nil
        await applyLimit(takeOverSystemSetting: requiresSystemSettingTakeover)
    }
    /// Shortcuts action. Same rules as the popover's automatic apply: a limit that
    /// MacCharge did not register is never taken over without the app's button.
    /// Returns nil once macOS reports the new limit, otherwise the reason.
    func applyLimitFromShortcut(_ value: Int) async -> String? {
        guard [80, 85, 90, 95, 100].contains(value) else { return "지원 상한은 80~100%의 5% 간격입니다." }
        guard started, !isPreparingRemoval, !topUp.hasPendingSession else {
            return "Top Up 또는 제거 준비 중에는 상한을 바꿀 수 없습니다."
        }
        let report = await compatibility.refresh()
        guard report.canApply else { return report.summary }
        if controller.configuration == nil { await controller.refresh() }
        guard !requiresSystemSettingTakeover else {
            return "MacCharge가 등록하지 않은 상한이 macOS에 있습니다. MacCharge에서 ‘인계·적용’을 먼저 실행하세요."
        }
        pendingApplyTask?.cancel()
        pendingApplyTask = nil
        setLimit(value)
        await applyLimit()
        let target = NativeChargeConfiguration(enabled: value < 100, limit: value)
        guard controller.isManaged, controller.configuration == target else {
            return controller.errorMessage ?? "충전 상한을 적용하지 못했습니다."
        }
        return nil
    }
    func startTopUp() async {
        guard !isPreparingRemoval else { return }
        await topUp.start(policy: policy, snapshot: monitor.snapshot, status: monitor.status)
        policy = preferences.loadPolicy()
    }
    func cancelTopUp() async {
        guard !isPreparingRemoval else { return }
        await topUp.cancel()
        policy = preferences.loadPolicy()
    }
    private func capacity(_ value: Int?) -> String { value.map { "\($0) mAh" } ?? "N/A" }
    private func duration(_ value: Int?) -> String {
        value.map { "\($0 / 60)시간 \($0 % 60)분" } ?? "N/A"
    }
}
