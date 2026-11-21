import AppKit
import Combine
import IOKit
import IOKit.ps

extension Notification.Name {
    static let batteryPowerSourceChanged = Notification.Name("MacCharge.powerSourceChanged")
}

enum MonitorStatus: Equatable {
    case loading
    case current
    case sleeping
    case failed(String)
    case stopped
}

@MainActor
final class BatteryMonitor: ObservableObject {
    @Published private(set) var snapshot: BatterySnapshot?
    @Published private(set) var status: MonitorStatus = .stopped
    @Published private(set) var lastAdapterChange: Date?
    @Published private(set) var lastWake: Date?
    @Published private(set) var notificationWarning: String?

    private let reader: any BatteryReading
    private let workspaceCenter: NotificationCenter
    private let powerCenter: NotificationCenter
    private let interval: TimeInterval
    private let installPowerNotifications: Bool
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    private var powerSource: CFRunLoopSource?
    private var batteryNotificationPort: IONotificationPortRef?
    private var batteryInterest: io_object_t = IO_OBJECT_NULL
    private var readTask: Task<Void, Never>?
    private var refreshPending = false
    private var followUpTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var pendingTraceEvents: [PowerTraceEvent] = []
    private var generation = 0
    private var running = false
    private(set) var isSleeping = false

    init(reader: any BatteryReading = SystemBatteryReader(), interval: TimeInterval = 5,
         workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         powerCenter: NotificationCenter = .default, installPowerNotifications: Bool = true) {
        self.reader = reader
        self.interval = interval
        self.workspaceCenter = workspaceCenter
        self.powerCenter = powerCenter
        self.installPowerNotifications = installPowerNotifications
    }

    func start() {
        guard !running else { return }
        running = true
        PowerTrace.record("monitor.start", "interval=\(interval) commonModes=true")
        status = .loading
        if installPowerNotifications {
            // A windowless menu-bar app is an App Nap candidate; that coalesces
            // timers and delays power callbacks. System sleep stays allowed.
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "MacCharge battery monitoring")
        }
        observe(workspaceCenter, NSWorkspace.willSleepNotification) { $0.handleSleep() }
        observe(workspaceCenter, NSWorkspace.didWakeNotification) { $0.handleWake() }
        let powerObserver = powerCenter.addObserver(forName: .batteryPowerSourceChanged, object: nil, queue: .main) { [weak self] notification in
            let events = notification.userInfo?["traceEvents"] as? [PowerTraceEvent] ?? PowerTrace.newEvents(source: "notification")
            let source = notification.userInfo?["source"] as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh(events: events)
                // IOPS can still report the previous source for a moment after
                // the event. Re-read shortly instead of waiting for the timer.
                if source == "iops", self.installPowerNotifications { self.scheduleFollowUps() }
            }
        }
        observers.append((powerCenter, powerObserver))
        if installPowerNotifications {
            installBatteryNotifications()
            // No context pointer is captured: callbacks cannot outlive a Swift object.
            powerSource = IOPSNotificationCreateRunLoopSource({ _ in
                let events = PowerTrace.newEvents(source: "iops")
                PowerTrace.record("callback.iops", events: events)
                NotificationCenter.default.post(name: .batteryPowerSourceChanged, object: nil, userInfo: ["traceEvents": events, "source": "iops"])
            }, nil)?.takeRetainedValue()
            if let powerSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes)
                PowerTrace.record("registration.iops", "success=true")
            } else {
                PowerTrace.record("registration.iops", "success=false")
                notificationWarning = "전원 변경 알림 등록에 실패했습니다. 5초 주기로 갱신합니다."
            }
        }
        scheduleTimer()
        refresh(events: PowerTrace.newEvents(source: "startup"))
    }

    func stop() {
        PowerTrace.record("monitor.stop")
        running = false
        isSleeping = false
        invalidateRead()
        timer?.invalidate()
        timer = nil
        followUpTask?.cancel()
        followUpTask = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        powerSource = nil
        removeBatteryNotifications()
        notificationWarning = nil
        status = .stopped
    }

    func refresh() {
        refresh(events: PowerTrace.newEvents(source: "manual"))
    }

    private func refresh(events: [PowerTraceEvent]) {
        PowerTrace.record("refresh.request", "running=\(running) sleeping=\(isSleeping) inFlight=\(readTask != nil)", events: events)
        guard running, !isSleeping else { return }
        // Coalesce events during an in-flight read into one follow-up sample.
        // Otherwise an AC transition can be lost until the next timer tick.
        guard readTask == nil else {
            refreshPending = true
            pendingTraceEvents.append(contentsOf: events)
            PowerTrace.record("refresh.coalesced", events: events)
            return
        }
        let token = generation
        let reader = reader
        readTask = Task { [weak self] in
          await PowerTrace.$events.withValue(events) {
            do {
                var value = try await reader.read()
                value.traceEvents = events
                guard let self, self.generation == token, !Task.isCancelled else {
                    PowerTrace.record("read.discarded")
                    return
                }
                if let previous = self.snapshot?.adapterConnected, let current = value.adapterConnected,
                   previous != current {
                    self.lastAdapterChange = value.timestamp
                }
                self.dropStaleCurrent(&value)
                PowerTrace.record("snapshot.publish", "previous={\(PowerTrace.describe(self.snapshot))} next={\(PowerTrace.describe(value))}")
                self.snapshot = value
                self.status = .current
                self.completeRead()
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                // Preserve the last good sample, but mark it stale independently.
                self.status = .failed(error.localizedDescription)
                PowerTrace.record("read.failed", error.localizedDescription)
                self.completeRead()
            }
          }
        }
    }

    /// The gauge re-measures only every ~60s on AC (measured), so after a power
    /// change it keeps the previous source's current, which reads as "AC attached
    /// but draining". A sample taken at the transition itself is still the old
    /// source's, hence the margin. Missing UpdateTime keeps the value.
    private func dropStaleCurrent(_ value: inout BatterySnapshot) {
        guard let change = lastAdapterChange, let measured = value.gaugeUpdatedAt,
              measured < change.addingTimeInterval(2) else { return }
        value.currentMA = nil
    }

    private func completeRead() {
        readTask = nil
        if refreshPending {
            refreshPending = false
            let events = pendingTraceEvents
            pendingTraceEvents.removeAll()
            refresh(events: events)
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (BatteryMonitor) -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        observers.append((center, observer))
    }

    private func installBatteryNotifications() {
        removeBatteryNotifications()
        // The driver notifies before IOPS republishes its summary, so this is
        // the earliest cable signal. Reads are coalesced while one is in flight.
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != IO_OBJECT_NULL else {
            PowerTrace.record("registration.interest", "battery=unavailable")
            return
        }
        defer { IOObjectRelease(battery) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            PowerTrace.record("registration.interest", "port=unavailable")
            return
        }
        let result = IOServiceAddInterestNotification(port, battery, kIOGeneralInterest, { _, _, messageType, _ in
            let events = PowerTrace.newEvents(source: "interest")
            PowerTrace.record("callback.interest", "messageType=\(String(format: "0x%08x", messageType)) refresh=true", events: events)
            NotificationCenter.default.post(name: .batteryPowerSourceChanged, object: nil, userInfo: ["traceEvents": events, "source": "interest"])
        }, nil, &batteryInterest)
        PowerTrace.record("registration.interest", "result=\(result) commonModes=true")
        guard result == KERN_SUCCESS,
              let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else {
            if batteryInterest != IO_OBJECT_NULL { IOObjectRelease(batteryInterest) }
            batteryInterest = IO_OBJECT_NULL
            IONotificationPortDestroy(port)
            return
        }
        batteryNotificationPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func removeBatteryNotifications() {
        if batteryInterest != IO_OBJECT_NULL { IOObjectRelease(batteryInterest) }
        batteryInterest = IO_OBJECT_NULL
        if let port = batteryNotificationPort { IONotificationPortDestroy(port) }
        batteryNotificationPort = nil
    }

    private func scheduleFollowUps() {
        followUpTask?.cancel()
        followUpTask = Task { [weak self] in
            for delay in [0.3, 0.7, 1.5] as [Double] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.running else { return }
                self.refresh(events: PowerTrace.newEvents(source: "followup"))
            }
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            let events = PowerTrace.newEvents(source: "timer")
            PowerTrace.record("callback.timer", events: events)
            MainActor.assumeIsolated { self?.refresh(events: events) }
        }
        timer.tolerance = min(0.5, interval / 10)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func handleSleep() {
        PowerTrace.record("monitor.sleep")
        guard running else { return }
        isSleeping = true
        timer?.invalidate()
        timer = nil
        followUpTask?.cancel()
        followUpTask = nil
        invalidateRead()
        status = .sleeping
    }

    private func handleWake() {
        guard running else { return }
        isSleeping = false
        lastWake = Date()
        status = .loading
        PowerTrace.record("monitor.wake")
        if installPowerNotifications && PowerTrace.enabled { installBatteryNotifications() }
        scheduleTimer()
        refresh(events: PowerTrace.newEvents(source: "wake"))
    }

    private func invalidateRead() {
        generation += 1
        refreshPending = false
        pendingTraceEvents.removeAll()
        readTask?.cancel()
        readTask = nil
    }

    isolated deinit {
        timer?.invalidate()
        readTask?.cancel()
        for (center, observer) in observers { center.removeObserver(observer) }
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        removeBatteryNotifications()
    }
}
