import AppKit

/// Menu bar battery artwork drawn in code: a translucent battery shell with an
/// opaque glyph inside (Apple's powerplug symbol plus simple bars). No third-party art.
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
    // 55×32 px drawn at 2x, shown at the 16pt menu-bar height.
    static let displaySize = NSSize(width: 27.5, height: 16)
    private static let images: [State: NSImage] = {
        var result: [State: NSImage] = [:]
        for state in State.allCases {
            guard let image = draw(state) else { continue }
            image.isTemplate = true
            result[state] = image
        }
        return result
    }()

    /// Pixel geometry (bottom-left origin) matches the earlier artwork so the
    /// status item keeps its size: shell 45×24 at 60% ink, 4 px glyph strokes.
    private static func draw(_ state: State) -> NSImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 55, pixelsHigh: 32, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let shell = NSBezierPath(roundedRect: NSRect(x: 3, y: 5, width: 43, height: 22), xRadius: 6, yRadius: 6)
        shell.lineWidth = 2
        NSColor.black.withAlphaComponent(0.6).setStroke()
        shell.stroke()
        NSColor.black.withAlphaComponent(0.6).setFill()
        let tip = NSBezierPath()
        tip.move(to: NSPoint(x: 51, y: 12))
        tip.appendArc(withCenter: NSPoint(x: 51, y: 16), radius: 4, startAngle: -90, endAngle: 90)
        tip.close()
        tip.fill()
        func bar(_ rect: NSRect) { NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill() }
        NSColor.black.setFill()
        switch state {
        case .unplugged:
            bar(NSRect(x: 17, y: 14, width: 16, height: 4))
        case .charging:
            plug(NSRect(x: 7, y: 10, width: 17, height: 12))
            bar(NSRect(x: 29, y: 14.5, width: 12, height: 3))
            bar(NSRect(x: 33.5, y: 10, width: 3, height: 12))
        case .holding:
            plug(NSRect(x: 7, y: 10, width: 17, height: 12))
            bar(NSRect(x: 30, y: 10, width: 3, height: 12))
            bar(NSRect(x: 37, y: 10, width: 3, height: 12))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: displaySize)
        image.addRepresentation(rep)
        return image
    }

    /// Apple's landscape plug symbol, fitted inside the shell to the left of the glyph.
    private static func plug(_ box: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: 24, weight: .bold)
        guard let symbol = NSImage(systemSymbolName: "powerplug.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let scale = min(box.width / symbol.size.width, box.height / symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
    }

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
