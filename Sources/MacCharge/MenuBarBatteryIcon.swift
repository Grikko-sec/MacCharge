import AppKit

/// Reference artwork imported at the user's request. Resources live in this app
/// so the menu bar keeps working after AlDente is removed.
@MainActor
enum MenuBarBatteryIcon {
    enum State: String, CaseIterable {
        case holding, charging, unplugged
        var title: String {
            switch self {
            case .holding: "충전 보류"
            case .charging: "충전 중"
            case .unplugged: "방전 중"
            }
        }
    }
    // Preserve the 55:32 source ratio at the requested 16pt menu-bar height.
    static let displaySize = NSSize(width: 27.5, height: 16)
    private static let images: [State: NSImage] = {
        var result: [State: NSImage] = [:]
        for state in State.allCases {
            guard let url = AppResources.bundle.url(forResource: state.rawValue, withExtension: "png", subdirectory: "MenuBarIcons"),
                  let image = NSImage(contentsOf: url) else { continue }
            image.size = displaySize
            image.isTemplate = true
            result[state] = image
        }
        return result
    }()

    static func image(for state: State) -> NSImage? { images[state] }

    static func make(percentage: Int?, isCharging: Bool, adapterConnected: Bool? = nil, isDischarging: Bool = false) -> NSImage {
        let state: State?
        if percentage == nil { state = nil }
        else if isCharging { state = .charging }
        // The minus artwork also represents pack drain while AC stays attached.
        else if isDischarging { state = .unplugged }
        else if adapterConnected == true { state = .holding }
        else if adapterConnected == false { state = .unplugged }
        else { state = nil }
        if let state, let image = images[state] { return image }
        let unknown = NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: "배터리 정보 N/A") ?? NSImage(size: displaySize)
        unknown.size = displaySize
        unknown.isTemplate = true
        return unknown
    }
}
