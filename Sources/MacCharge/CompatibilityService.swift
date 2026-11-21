import AppKit
import Darwin
import Foundation

struct ChargeCompatibility: Equatable, Sendable {
    var nativeSupported: Bool?
    var observedSystemLimit: Int?
    var competingApps: [String] = []
    var installedAlDenteHelper = false
    var diagnostics: [String] = []

    // A successful read probe does not establish write support or hardware behavior.
    var canApply: Bool { nativeSupported == true && competingApps.isEmpty && diagnostics.isEmpty }
    var summary: String {
        if !competingApps.isEmpty { return "제어 차단 · \(competingApps.joined(separator: ", ")) 실행 중" }
        if nativeSupported == true { return "네이티브 충전 제어 지원 감지" }
        if nativeSupported == false { return "네이티브 지원을 확인하지 못했습니다." }
        return "충전 제어 호환성 미확인"
    }
}

@MainActor
final class CompatibilityService: ObservableObject {
    @Published private(set) var result = ChargeCompatibility()
    @Published private(set) var isChecking = false
    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let backend: any ChargeControlling
    private let probe: (@MainActor () async -> ChargeCompatibility)?

    init(backend: any ChargeControlling = NativePowerBackend(), observeApplications: Bool = true,
         probe: (@MainActor () async -> ChargeCompatibility)? = nil) {
        self.backend = backend
        self.probe = probe
        guard observeApplications else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let appName = app.localizedName?.lowercased() ?? ""
                let identifier = app.bundleIdentifier?.lowercased() ?? ""
                let relevant = identifier.contains("aldente") || ["battery", "bclm", "batterycontrol", "battery limit", "ampere"].contains(appName)
                if relevant { MainActor.assumeIsolated { self?.check() } }
            })
        }
    }

    func check() {
        guard !isChecking else { return }
        isChecking = true
        if let probe {
            task = Task { [weak self] in
                let value = await probe()
                guard let self, !Task.isCancelled else { return }
                self.result = value
                self.isChecking = false
                self.task = nil
            }
            return
        }
        // Refresh running apps on every explicit check, including after wake.
        let helper = FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/com.apphousekitchen.aldente-pro.helper")
        let backend = backend
        task = Task { [weak self] in
            var value = ChargeCompatibility(installedAlDenteHelper: helper)
            do {
                let configuration = try await backend.read()
                value.nativeSupported = configuration.supported
            } catch {
                if case ChargeControlError.unsupportedHardware = error { value.nativeSupported = false }
                value.diagnostics.append("네이티브 진단 실패: \(error.localizedDescription)")
            }
            do {
                let output = try await SystemCommand.run("/usr/bin/pmset", arguments: ["-g", "battlimit"])
                switch SystemLimitParser.parse(output) {
                case .disabled: break
                case .limit(let limit): value.observedSystemLimit = limit
                case .unrecognized: value.diagnostics.append("시스템 충전 상한 응답을 해석할 수 없습니다.")
                }
            } catch { value.diagnostics.append("시스템 충전 상한 조회 실패: \(error.localizedDescription)") }
            guard let self, !Task.isCancelled else { return }
            value.competingApps = Self.runningCompetingApps()
            self.result = value
            self.isChecking = false
            self.task = nil
        }
    }

    private static func runningCompetingApps() -> [String] {
        return NSWorkspace.shared.runningApplications.filter { app in
            let id = app.bundleIdentifier?.lowercased() ?? ""
            let name = app.localizedName?.lowercased() ?? ""
            return !id.contains("maccharge") && !name.contains("maccharge") &&
                (id.contains("aldente") || name == "battery" || name == "bclm" ||
                 name == "batterycontrol" || name == "battery limit" || name == "ampere")
        }.compactMap { $0.localizedName ?? $0.bundleIdentifier }
    }

    isolated deinit {
        task?.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
    func refresh() async -> ChargeCompatibility {
        check()
        await task?.value
        return result
    }
}

enum SystemLimitReading: Equatable {
    case disabled
    case limit(Int)
    case unrecognized
}

enum SystemLimitParser {
    static func parse(_ output: String) -> SystemLimitReading {
        if output.trimmingCharacters(in: .whitespacesAndNewlines) == "No battery level limits set" { return .disabled }
        // pmset can include several reasons; accept only the manual-charge entry.
        for entry in output.components(separatedBy: "}") where entry.contains("manualChargeLimit") {
            guard let expression = try? NSRegularExpression(pattern: #"chargeSocLimitSoc\s*=\s*(\d+)"#),
                  let match = expression.firstMatch(in: entry, range: NSRange(entry.startIndex..., in: entry)),
                  let range = Range(match.range(at: 1), in: entry), let limit = Int(entry[range]),
                  (50...100).contains(limit) else { continue }
            return .limit(limit)
        }
        return .unrecognized
    }
}

/// Invoked on launch/wake/AC events, explicit checks, and the throttled minute check.
/// Native framework access stays isolated in its bounded child process.
enum SystemCommandError: Error, LocalizedError {
    case timedOut
    case outputLimitExceeded
    case failed(Int32, String)
    var errorDescription: String? {
        switch self {
        case .timedOut: "진단/제어 도구의 응답 시간이 초과되었습니다. 시스템 설정을 다시 확인하세요."
        case .outputLimitExceeded: "진단/제어 도구의 응답이 너무 커 중단했습니다."
        case .failed(let code, let output): "진단/제어 프로세스 종료 코드 \(code): \(output.prefix(500))"
        }
    }
}

/// The worker and timeout queue share only this lock-protected termination state.
private final class CommandTermination: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var storedError: SystemCommandError?
    init(_ process: Process) { self.process = process }
    var error: SystemCommandError? { lock.withLock { storedError } }
    func request(_ error: SystemCommandError) {
        let shouldTerminate = lock.withLock {
            guard storedError == nil else { return false }
            storedError = error
            return process.isRunning
        }
        guard shouldTerminate else { return }
        process.terminate()
        // A stalled private framework can ignore SIGTERM. Only kill this child,
        // and only while Process still reports it as running.
        let process = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        }
    }
}

enum SystemCommand {
    @concurrent
    static func run(_ executable: String, arguments: [String], timeout: TimeInterval = 5,
                    maximumOutputBytes: Int = 65_536) async throws -> String {
        precondition(timeout > 0 && maximumOutputBytes > 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let termination = CommandTermination(process)
        let timeoutItem = DispatchWorkItem { termination.request(.timedOut) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
        defer {
            timeoutItem.cancel()
            try? pipe.fileHandleForReading.close()
        }
        // Read nonblocking so a descendant inheriting stdout cannot outlive the
        // direct child's deadline and strand a worker in FileHandle.read().
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            termination.request(.failed(-1, "프로세스 출력의 제한 시간 감시를 시작할 수 없습니다."))
            process.waitUntilExit()
            throw termination.error ?? SystemCommandError.failed(-1, "출력 감시 실패")
        }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        do {
            while termination.error == nil {
                var event = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
                let ready = Darwin.poll(&event, 1, 50)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw SystemCommandError.failed(-1, "프로세스 출력 감시 실패 (errno \(errno))")
                }
                if ready == 0 {
                    if !process.isRunning { break }
                    continue
                }
                let count = buffer.withUnsafeMutableBytes { bytes in
                    Darwin.read(descriptor, bytes.baseAddress, bytes.count)
                }
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw SystemCommandError.failed(-1, "프로세스 응답 읽기 실패 (errno \(errno))")
                }
                let available = max(0, maximumOutputBytes - output.count)
                output.append(contentsOf: buffer.prefix(min(count, available)))
                if count > available { termination.request(.outputLimitExceeded) }
            }
        } catch {
            termination.request(.failed(-1, error.localizedDescription))
            process.waitUntilExit()
            throw termination.error ?? error
        }
        process.waitUntilExit()
        if let error = termination.error { throw error }
        let text = String(decoding: output, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw SystemCommandError.failed(process.terminationStatus, text)
        }
        return text
    }
}
