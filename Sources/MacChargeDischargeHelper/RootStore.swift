import Darwin
import Foundation
import MacChargeDischargeCore
import MacChargeDischargeIPC

typealias HelperConfiguration = DischargeClientAuthorization
enum HelperFailure: Error, LocalizedError {
    case unsafeStorage, invalidConfiguration, installationInProgress, io(UInt32), missingBattery
    var errorDescription: String? {
        switch self {
        case .unsafeStorage: "Helper 저장 경로의 소유권·권한 또는 파일 형식을 확인할 수 없습니다."
        case .installationInProgress: "Helper 설치·업데이트 복구가 끝나기 전에는 방전을 시작할 수 없습니다."
        case .invalidConfiguration: "Helper의 앱 서명·사용자 허용 설정이 없습니다. 설치 승인이 필요합니다."
        case .io(let code): "SMC 조회/제어 실패 (IOKit \(code)). 실제 제어 지원은 미확인입니다."
        case .missingBattery: "시스템 배터리 정보를 확인할 수 없습니다."
        }
    }
}

/// Fixed root-owned directory, opened component by component without following
/// symlinks. IPC never supplies file names or paths. Journal fsync precedes SMC.
@MainActor final class RootStore: DischargeJournalStore {
    private let directory: Int32
    init() throws {
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.unsafeStorage }
        do {
            for part in ["Library", "Application Support", "MacCharge", "Discharge"] {
                let next = openat(descriptor, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                close(descriptor); descriptor = next
                guard descriptor >= 0 else { throw HelperFailure.unsafeStorage }
                var metadata = stat()
                guard fstat(descriptor, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & 0o022 == 0,
                      !Self.hasACL(descriptor) else { throw HelperFailure.unsafeStorage }
            }
            directory = descriptor
        } catch { if descriptor >= 0 { close(descriptor) }; throw error }
    }
    isolated deinit { close(directory) }
    private static func hasACL(_ descriptor: Int32) -> Bool {
        // POSIX mode alone does not account for ACL-granted write access.
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno != ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        if acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == 0 { return true }
        return errno != EINVAL && errno != ENOENT
    }
    func installationInProgress() throws -> Bool {
        var metadata = stat()
        if fstatat(directory, "installation", &metadata, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw HelperFailure.unsafeStorage }
        return false
    }
    func configuration() throws -> HelperConfiguration {
        guard let data = try read("configuration.json"), let result = try? JSONDecoder().decode(HelperConfiguration.self, from: data), result.isValid
        else { throw HelperFailure.invalidConfiguration }
        return result
    }
    func load() throws -> DischargeJournal? {
        guard let data = try read("session.json") else { return nil }
        guard let result = try? JSONDecoder().decode(DischargeJournal.self, from: data), result.isValid else { throw HelperFailure.unsafeStorage }
        return result
    }
    func save(_ journal: DischargeJournal) throws {
        guard journal.isValid else { throw HelperFailure.unsafeStorage }
        let data = try JSONEncoder().encode(journal)
        let name = "session-\(UUID().uuidString).tmp"
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw HelperFailure.unsafeStorage }
        defer { close(descriptor); unlinkat(directory, name, 0) }
        try data.withUnsafeBytes { buffer in
            var count = 0
            while count < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: count), buffer.count - count)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw HelperFailure.unsafeStorage }
                count += written
            }
        }
        guard fsync(descriptor) == 0, renameat(directory, name, directory, "session.json") == 0,
              fsync(directory) == 0 else { throw HelperFailure.unsafeStorage }
    }
    func clear() throws {
        guard unlinkat(directory, "session.json", 0) == 0 || errno == ENOENT,
              fsync(directory) == 0 else { throw HelperFailure.unsafeStorage }
    }
    private func read(_ name: String) throws -> Data? {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if descriptor < 0 && errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw HelperFailure.unsafeStorage }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & 0o077 == 0,
              metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1, metadata.st_size > 0,
              metadata.st_size <= 4096, !Self.hasACL(descriptor) else { throw HelperFailure.unsafeStorage }
        var data = Data(count: Int(metadata.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        guard count == data.count else { throw HelperFailure.unsafeStorage }
        return data
    }
}
