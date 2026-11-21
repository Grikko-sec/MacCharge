import AppKit
import Foundation
// Read assets only; never loads the reference executable or modifies its settings.
let source = Bundle(path: "/Applications/AlDente.app")!
let output = URL(fileURLWithPath: "Sources/MacCharge/Resources/ReferenceUI")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for name in ["battery-100-tahoe", "battery-15-tahoe", "battery-pause-tahoe", "battery-limit-tahoe"] {
    guard let image = source.image(forResource: NSImage.Name(name)), let data = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep.imageReps(with: data).compactMap({ $0 as? NSBitmapImageRep }).last,
          let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Missing \(name)") }
    try png.write(to: output.appendingPathComponent(name + ".png"))
}
print("Imported four reference battery illustrations without modifying AlDente")
