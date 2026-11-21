import Darwin
import Foundation
import Security
import MacChargeDischargeIPC

enum DischargeClientError: Error, LocalizedError {
    case unavailable, invalidSignature, connection, invalidReply, timeout, recoveryStorage, requiresUpdate, installationPending
    var errorDescription: String? {
        switch self {
        case .requiresUpdate: "설치된 방전 Helper 업데이트가 필요합니다. 기존 전원 복원은 상태 확인·중단으로 진행할 수 있습니다."
        case .installationPending: "Helper 설치·업데이트 복구를 먼저 완료하세요."
        case .recoveryStorage: "방전 복원 기록을 저장할 수 없습니다. 제어를 중단하고 전원 복원을 확인하세요."
        case .unavailable: "방전 Helper가 설치되지 않았습니다. 관리자 설치 및 실제 호환성 시험이 필요합니다."
        case .invalidSignature: "방전 Helper의 소유권·권한·서명을 확인할 수 없습니다. 제어를 차단했습니다."
        case .connection: "방전 Helper 연결이 끊겼습니다. Helper가 전원 사용 복원을 시도합니다."
        case .invalidReply: "방전 Helper 응답을 확인할 수 없습니다."
        case .timeout: "방전 Helper 응답 시간이 초과되었습니다. 전원 복원 상태를 확인하세요."
        }
    }
}

enum DischargeOperation: Equatable { case status, begin(Int, Bool), renew, stop }

@MainActor protocol DischargeTransport: AnyObject {
    var installed: Bool { get }
    var onDisconnect: (() -> Void)? { get set }
    func request(_ operation: DischargeOperation) async throws -> DischargeReply
    func disconnect()
}

/// Completion is single-shot, including cancellation before continuation setup.
final class DischargeResponse: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DischargeReply, Error>?
    private var result: Result<DischargeReply, Error>?
    func install(_ value: CheckedContinuation<DischargeReply, Error>) {
        let completed: Result<DischargeReply, Error>? = lock.withLock {
            if let result { return result }
            continuation = value
            return nil as Result<DischargeReply, Error>?
        }
        if let completed { value.resume(with: completed) }
    }
    func finish(_ value: Result<DischargeReply, Error>) {
        let pending = lock.withLock {
            guard result == nil else { return nil as CheckedContinuation<DischargeReply, Error>? }
            result = value
            let pending = continuation; continuation = nil
            return pending
        }
        pending?.resume(with: value)
    }
}

/// Privileged connection with pinned code identity; no installation or prompts.
@MainActor final class XPCDischargeTransport: DischargeTransport {
    var installed: Bool { FileManager.default.fileExists(atPath: DischargeIPC.helperPath) }
    var onDisconnect: (() -> Void)?
    private var connection: NSXPCConnection?
    private var pending: DischargeResponse?
    private var generation = 0
    private var currentProtocol = false

    func disconnect() {
        generation += 1
        currentProtocol = false
        pending?.finish(.failure(DischargeClientError.connection)); pending = nil
        connection?.invalidationHandler = nil
        connection?.interruptionHandler = nil
        connection?.invalidate(); connection = nil
    }
    private func connectionLost(token: Int) {
        guard generation == token else { return }
        disconnect()
        onDisconnect?()
    }
    private func helperConnection() throws -> NSXPCConnection {
        if let connection { return connection }
        guard installed else { throw DischargeClientError.unavailable }
        // Validate every path component, ownership, permissions, and final code.
        var current = ""
        for part in DischargeIPC.helperPath.split(separator: "/") {
            current += "/" + part
            var metadata = stat()
            guard lstat(current, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & 0o022 == 0,
                  metadata.st_mode & S_IFMT != S_IFLNK else { throw DischargeClientError.invalidSignature }
            let descriptor = open(current, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else { throw DischargeClientError.invalidSignature }
            defer { close(descriptor) }
            guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
                if errno == ENOENT { continue }
                throw DischargeClientError.invalidSignature
            }
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            guard acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) != 0, errno == EINVAL || errno == ENOENT else { throw DischargeClientError.invalidSignature }
        }
        var code: SecStaticCode?
        let url = URL(fileURLWithPath: DischargeIPC.helperPath)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { throw DischargeClientError.invalidSignature }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let properties = info as? [String: Any], properties[kSecCodeInfoIdentifier as String] as? String == "com.maccharge.discharge",
              let digest = properties[kSecCodeInfoUnique as String] as? Data, digest.count == 20 else { throw DischargeClientError.invalidSignature }
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let value = NSXPCConnection(machServiceName: DischargeIPC.service, options: .privileged)
        value.setCodeSigningRequirement("identifier \"com.maccharge.discharge\" and cdhash H\"\(hash)\"")
        value.remoteObjectInterface = NSXPCInterface(with: DischargeHelperProtocol.self)
        let token = generation
        let lost: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.connectionLost(token: token) }
        }
        value.invalidationHandler = lost
        value.interruptionHandler = lost
        value.resume(); connection = value
        return value
    }
    func request(_ operation: DischargeOperation) async throws -> DischargeReply {
        try Task.checkCancellation()
        let token = generation
        if case .begin = operation, !currentProtocol {
            let status = try await request(.status)
            guard status.installationPending != nil else { throw DischargeClientError.requiresUpdate }
            guard status.installationPending == false else { throw DischargeClientError.installationPending }
        }
        guard token == generation else { throw DischargeClientError.connection }
        try Task.checkCancellation()
        let connection = try helperConnection()
        let response = DischargeResponse()
        pending = response
        let timeout = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { response.finish(.failure(DischargeClientError.timeout)) }
        }
        defer {
            timeout.cancel()
            if pending === response { pending = nil }
        }
        let value: DischargeReply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                response.install(continuation)
                guard !Task.isCancelled else {
                    response.finish(.failure(CancellationError())); return
                }
                // Runs on the XPC queue; must not inherit this type's main-actor isolation.
                let failed: @Sendable (Error) -> Void = { _ in
                    timeout.cancel(); response.finish(.failure(DischargeClientError.connection))
                }
                guard let proxy = connection.remoteObjectProxyWithErrorHandler(failed) as? DischargeHelperProtocol else {
                    timeout.cancel(); response.finish(.failure(DischargeClientError.connection)); return
                }
                let reply: @Sendable (String) -> Void = { text in
                    timeout.cancel()
                    guard text.utf8.count <= 4096,
                          let value = try? JSONDecoder().decode(DischargeReply.self, from: Data(text.utf8)), value.isValid else {
                        response.finish(.failure(DischargeClientError.invalidReply)); return
                    }
                    response.finish(.success(value))
                }
                switch operation {
                case .status: proxy.status(reply: reply)
                case .begin(let target, let trial): proxy.begin(target: target, trial: trial, reply: reply)
                case .renew: proxy.renew(reply: reply)
                case .stop: proxy.stop(reply: reply)
                }
            }
        } onCancel: { response.finish(.failure(CancellationError())) }
        guard token == generation else { throw DischargeClientError.connection }
        try Task.checkCancellation()
        if case .status = operation { currentProtocol = value.installationPending != nil }
        return value
    }
}
