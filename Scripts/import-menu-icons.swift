import AppKit
import Foundation

// Read-only import from the locally installed reference; never loads its code.
let sourceURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/Applications/AlDente.app")
guard let bundle = Bundle(url: sourceURL) else { fatalError("Reference app not found") }
let output = URL(fileURLWithPath: "Sources/MacCharge/Resources/MenuBarIcons")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
func raster(_ resource: String, rect: NSRect) -> NSBitmapImageRep {
    guard let image = bundle.image(forResource: NSImage.Name(resource)) else { fatalError("Missing \(resource)") }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 55, pixelsHigh: 32,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}
let bodyRect = NSRect(x: 2, y: 2, width: 46, height: 28)
let border = raster("macOS_battery_bg", rect: bodyRect)
let tip = raster("macOS_battery_tip", rect: NSRect(x: 49, y: 2, width: 6, height: 28))
for (state, glyphName) in [("holding", "pause"), ("charging", "charging"), ("unplugged", "unplugged")] {
    let glyph = raster("aldente_battery_\(glyphName)", rect: bodyRect)
    let clearance = raster("aldente_battery_\(glyphName)_mask", rect: bodyRect)
    let result = raster("aldente_battery_\(glyphName)", rect: bodyRect)
    for y in 0..<32 { for x in 0..<55 {
        let foreground = glyph.colorAt(x: x, y: y)!.alphaComponent
        let mask = clearance.colorAt(x: x, y: y)!.alphaComponent
        let shell = max(border.colorAt(x: x, y: y)!.alphaComponent,
                        tip.colorAt(x: x, y: y)!.alphaComponent) * 1.2 * (1 - mask)
        let alpha = foreground + shell * (1 - foreground)
        result.setColor(NSColor(deviceRed: 0, green: 0, blue: 0, alpha: alpha), atX: x, y: y)
    }}
    try result.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(state + ".png"))
}
print("Imported original shell, tip and spaced status glyphs: shell alpha raised one step (50% → 60%), transparent interior, no fill")
