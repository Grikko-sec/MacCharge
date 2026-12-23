import Foundation

/// A defaults suite private to one test. A suite name that is an absolute path is
/// stored as that plist file, so every suite lives in one per-run temporary
/// directory that is deleted when the test process exits. Named suites used to
/// pile up in ~/Library/Preferences: cfprefsd rewrites a removed domain as an
/// empty plist seconds after the process exits.
func isolatedDefaults() -> UserDefaults {
    UserDefaults(suiteName: TestDefaults.directory.appendingPathComponent(UUID().uuidString).path)!
}

private enum TestDefaults {
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacChargeTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestDefaults.directory) }
        return url
    }()
}
