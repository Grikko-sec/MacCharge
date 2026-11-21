import AppKit
import CoreServices
import Darwin
import Foundation

/// Manual launches always present the app. A normal login launch stays quiet.
enum AppLaunchPresentation {
    static func shouldOpenSettings(loginLaunch: Bool, firstLaunch: Bool, forced: Bool = false) -> Bool {
        !loginLaunch || firstLaunch || forced
    }
    @MainActor static var isLoginLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil ||
            event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}

/// A per-user kernel lock works across copied app bundles. No stale PID files:
/// crash/normal exit releases the descriptor, while the lock inode stays in place.
@MainActor final class AppInstanceLock {
    private let directory: URL
    private var descriptor: Int32?
    init(directory: URL = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("com.maccharge.MacCharge", isDirectory: true)) {
        self.directory = directory
    }
    func acquire() throws -> Bool {
        if descriptor != nil { return true }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var metadata = stat()
        guard lstat(directory.path, &metadata) == 0, metadata.st_uid == getuid(),
              metadata.st_mode & S_IFMT == S_IFDIR, metadata.st_mode & 0o022 == 0 else {
            throw POSIXError(.EPERM)
        }
        let fd = open(directory.appendingPathComponent("instance.lock").path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard fstat(fd, &metadata) == 0, metadata.st_uid == getuid(), metadata.st_nlink == 1,
              metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o077 == 0 else {
            close(fd); throw POSIXError(.EPERM)
        }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { descriptor = fd; return true }
        let failure = errno
        close(fd)
        if failure == EWOULDBLOCK || failure == EAGAIN { return false }
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
    }
    func release() {
        if let descriptor { close(descriptor); self.descriptor = nil }
    }
    isolated deinit { if let descriptor { close(descriptor) } }
}
