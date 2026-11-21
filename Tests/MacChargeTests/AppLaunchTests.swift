import Foundation
import Testing
@testable import MacCharge

@Test func manualLaunchShowsSettingsAfterFirstLaunchHasAlreadyBeenRecorded() {
    #expect(AppLaunchPresentation.shouldOpenSettings(loginLaunch: false, firstLaunch: false))
    #expect(!AppLaunchPresentation.shouldOpenSettings(loginLaunch: true, firstLaunch: false))
    #expect(AppLaunchPresentation.shouldOpenSettings(loginLaunch: true, firstLaunch: true))
}

@Test @MainActor func copiedAppInstancesShareOneLockAndExitReleasesIt() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacCharge-lock-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = AppInstanceLock(directory: directory)
    let second = AppInstanceLock(directory: directory)
    #expect(try first.acquire())
    #expect(try first.acquire())
    #expect(try !second.acquire())
    first.release()
    #expect(try second.acquire())
    second.release()
}

@Test @MainActor func instanceLockRejectsSymlinkWithoutChangingItsTarget() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacCharge-lock-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = directory.appendingPathComponent("untouched")
    try Data("unchanged".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("instance.lock"), withDestinationURL: target)
    let lock = AppInstanceLock(directory: directory)
    #expect(throws: (any Error).self) { try lock.acquire() }
    #expect(try String(contentsOf: target, encoding: .utf8) == "unchanged")
}
