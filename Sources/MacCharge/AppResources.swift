import AppKit

/// SwiftPM resources in a standalone .app live in Contents/Resources.
enum AppResources {
    static let bundle: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("MacCharge_MacCharge.bundle"),
           let packaged = Bundle(url: url) { return packaged }
        return .module
    }()
    @MainActor private static var referenceImages: [String: NSImage] = [:]
    @MainActor static func referenceImage(_ name: String) -> NSImage? {
        if let cached = referenceImages[name] { return cached }
        guard let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "ReferenceUI"),
              let image = NSImage(contentsOf: url) else { return nil }
        referenceImages[name] = image
        return image
    }
}
