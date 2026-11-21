import AppKit

/// SwiftPM resources in a standalone .app live in Contents/Resources.
enum AppResources {
    static let bundle: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("MacCharge_MacCharge.bundle"),
           let packaged = Bundle(url: url) { return packaged }
        return .module
    }()
}
