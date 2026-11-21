import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import MacChargeDischargeCore
import MacChargeDischargeIPC
import MacChargeSMC

@MainActor final class HelperCoordinator {
    let engine: DischargeEngine
    private let store: RootStore
    private var timer: Timer?
    private var timerInterval: TimeInterval?
    private var terminationSource: DispatchSourceSignal?
    private var powerPort: IONotificationPortRef?
    private var powerNotifier: io_object_t = 0
    private var powerConnection: io_connect_t = 0
    init(store: RootStore) {
        self.store = store
        engine = DischargeEngine(hardware: AdapterHardware(), journal: store)
    }
    func start() throws {
        // Only a durable record from our prior session can authorize recovery.
        do { try engine.recover() }
        catch { fputs("MacCharge Helper: recovery remains pending; watchdog and status endpoint will remain available.\n", stderr) }
        powerConnection = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &powerPort, { context, _, message, argument in
            guard let context else { return }
            let coordinator = Unmanaged<HelperCoordinator>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if message == UInt32(MacChargeSystemWillSleep) {
                    _ = coordinator.perform {
                        coordinator.engine.invalidateCompatibility()
                        try coordinator.engine.stop()
                    }
                    IOAllowPowerChange(coordinator.powerConnection, Int(bitPattern: argument))
                } else if message == UInt32(MacChargeCanSystemSleep) {
                    IOAllowPowerChange(coordinator.powerConnection, Int(bitPattern: argument))
                } else if message == UInt32(MacChargeSystemHasPoweredOn) {
                    _ = coordinator.perform { try coordinator.engine.recover() }
                }
            }
        }, &powerNotifier)
        guard powerConnection != 0, let port = powerPort, let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else {
            throw HelperFailure.invalidConfiguration
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        installTerminationHandler()
        updateTimer()
    }
    private func installTerminationHandler() {
        // launchd bootout sends SIGTERM. Attempt a synchronous restore before
        // exiting; on failure keep the durable journal for the next launch.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { exit(1) }
                self.timer?.invalidate()
                do {
                    try self.engine.stop()
                    guard self.engine.phase == .idle else { exit(1) }
                    exit(0)
                } catch {
                    fputs("MacCharge Helper termination: restoration pending; journal retained.\n", stderr)
                    exit(1)
                }
            }
        }
        source.resume()
        terminationSource = source
    }
    func begin(target: Int, trial: Bool) throws {
        guard try !store.installationInProgress() else { throw HelperFailure.installationInProgress }
        try engine.begin(target: target, mode: trial ? .compatibilityTrial : .discharge)
    }
    func endClientSession() throws {
        engine.invalidateCompatibility()
        try engine.stop()
    }
    func perform(_ operation: () throws -> Void) -> String {
        var failure: String?
        do { try operation() } catch { failure = error.localizedDescription }
        updateTimer()
        let reply = DischargeReply(phase: engine.phase.rawValue, hardwareVerified: engine.hardwareVerified,
            target: engine.target, error: failure ?? engine.lastError, installationPending: (try? store.installationInProgress()) ?? true)
        return String(data: (try? JSONEncoder().encode(reply)) ?? Data(), encoding: .utf8) ?? "{}"
    }
    private func updateTimer() {
        let interval: TimeInterval? = engine.needsWatchdog ? (engine.phase == .verifying ? 1 : 5) : nil
        guard interval != timerInterval else { return }
        timer?.invalidate(); timer = nil; timerInterval = interval
        guard let interval else { return }
        let scheduled = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = self.perform { try self.engine.tick() }
            }
        }
        scheduled.tolerance = interval == 1 ? 0.1 : 0.5
        RunLoop.main.add(scheduled, forMode: .common); timer = scheduled
    }
}

/// An authorized client gets one connection. Its invalidation restores AC before
/// another connection can acquire the gate. No peer-provided filesystem inputs.
private final class ConnectionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var occupied = false
    func acquire() -> Bool { lock.withLock { if occupied { return false }; occupied = true; return true } }
    func release() { lock.withLock { occupied = false } }
}
private final class ClientEndpoint: NSObject, DischargeHelperProtocol, @unchecked Sendable {
    let coordinator: HelperCoordinator
    private let lock = NSLock()
    private var valid = true
    private var cleanupClaimed = false
    func beginCleanup() -> Bool {
        lock.withLock {
            valid = false
            guard !cleanupClaimed else { return false }
            cleanupClaimed = true
            return true
        }
    }
    private var isValid: Bool { lock.withLock { valid } }
    init(_ coordinator: HelperCoordinator) { self.coordinator = coordinator }
    func status(reply: @escaping @Sendable (String) -> Void) {
        Task { @MainActor in
            guard isValid else { reply("{}"); return }
            reply(coordinator.perform {}) }
    }
    func begin(target: Int, trial: Bool, reply: @escaping @Sendable (String) -> Void) {
        Task { @MainActor in
            guard isValid else { reply("{}"); return }
            reply(coordinator.perform { try coordinator.begin(target: target, trial: trial) }) }
    }
    func renew(reply: @escaping @Sendable (String) -> Void) {
        Task { @MainActor in
            guard isValid else { reply("{}"); return }
            reply(coordinator.perform { try coordinator.engine.renew() }) }
    }
    func stop(reply: @escaping @Sendable (String) -> Void) {
        Task { @MainActor in
            guard isValid else { reply("{}"); return }
            reply(coordinator.perform { try coordinator.engine.stop() }) }
    }
}
private final class HelperListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let coordinator: HelperCoordinator
    let configuration: HelperConfiguration
    let gate = ConnectionGate()
    init(coordinator: HelperCoordinator, configuration: HelperConfiguration) { self.coordinator = coordinator; self.configuration = configuration }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == configuration.clientUID, gate.acquire() else { return false }
        connection.exportedInterface = NSXPCInterface(with: DischargeHelperProtocol.self)
        let endpoint = ClientEndpoint(coordinator)
        connection.exportedObject = endpoint
        connection.invalidationHandler = { [coordinator, gate, endpoint] in
            guard endpoint.beginCleanup() else { return }
            Task { @MainActor in
                _ = coordinator.perform { try coordinator.endClientSession() }
                gate.release()
            }
        }
        connection.interruptionHandler = { [coordinator, gate, endpoint, weak connection] in
            let ownsCleanup = endpoint.beginCleanup()
            // Invalidate on the callback's own context; never send the non-
            // Sendable NSXPCConnection across an actor boundary.
            connection?.invalidate()
            guard ownsCleanup else { return }
            Task { @MainActor in
                _ = coordinator.perform { try coordinator.endClientSession() }
                gate.release()
            }
        }
        connection.resume()
        return true
    }
}
@main private enum HelperMain {
    @MainActor static func main() {
        // No accidental root/SMC execution from a normal build or test invocation.
        guard CommandLine.arguments == [CommandLine.arguments[0], "--serve"], geteuid() == 0 else {
            print("MacCharge discharge helper: inactive. Root launchd --serve and pinned configuration required. No hardware accessed.")
            return
        }
        do {
            let store = try RootStore()
            let coordinator = HelperCoordinator(store: store)
            try coordinator.start()
            // Recovery uses only our root-owned journal, independently of app
            // authorization. A damaged authorization record must not strand AC.
            guard let configuration = try? store.configuration() else {
                fputs("MacCharge Helper: authorization invalid; recovery-only mode, no client endpoint.\n", stderr)
                withExtendedLifetime(coordinator) { CFRunLoopRun() }
                return
            }
            let delegate = HelperListener(coordinator: coordinator, configuration: configuration)
            let listener = NSXPCListener(machServiceName: DischargeIPC.service)
            listener.setConnectionCodeSigningRequirement(configuration.requirement)
            listener.delegate = delegate
            listener.resume()
            withExtendedLifetime((delegate, listener, coordinator)) { CFRunLoopRun() }
        } catch {
            fputs("MacCharge discharge helper unavailable: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
