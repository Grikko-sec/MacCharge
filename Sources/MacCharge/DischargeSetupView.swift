import Foundation

/// Commands are displayed for review and copied only on explicit selection.
/// This view never launches a shell, requests privileges, or changes an app.
struct DischargeSetupPlan: Equatable {
    let scriptURL: URL
    let appURL: URL
    var installCommand: String {
        "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) install --app \(Self.quote(appURL.path))"
    }
    var updateCommand: String {
        "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) update --app \(Self.quote(appURL.path))"
    }
    var repairCommand: String { "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) repair" }
    var removeCommand: String { "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) remove" }
    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    static var bundled: DischargeSetupPlan? {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app", let resources = Bundle.main.resourceURL else { return nil }
        let script = resources.appendingPathComponent("HelperInstallation/discharge-helper.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return nil }
        return DischargeSetupPlan(scriptURL: script, appURL: app)
    }
}
