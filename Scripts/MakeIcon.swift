import AppKit
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let sourceURL = URL(fileURLWithPath: "Packaging/Icons/MacCharge-blue.png")
guard let source = NSImage(contentsOf: sourceURL),
      let sourceData = try? Data(contentsOf: sourceURL),
      let sourceBitmap = NSBitmapImageRep(data: sourceData), sourceBitmap.hasAlpha else {
    fatalError("A transparent MacCharge icon master is required")
}
// Guard against accidentally packaging a white rectangular background.
for (x, y) in [(0, 0), (sourceBitmap.pixelsWide - 1, 0), (0, sourceBitmap.pixelsHigh - 1),
               (sourceBitmap.pixelsWide - 1, sourceBitmap.pixelsHigh - 1)] {
    guard sourceBitmap.colorAt(x: x, y: y)?.alphaComponent == 0 else {
        fatalError("The icon's outer corners must be fully transparent")
    }
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = NSSize(width: pixels, height: pixels)
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                    from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
print("Created RGBA icon sizes; transparent corners verified")
