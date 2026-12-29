// Renders Resources/icon.svg (and icon-small.svg for 16 and 32 px) into
// Resources/Mysli.icns. Run from the repo root after editing either SVG:
//
//   swift scripts/make-icon.swift
import AppKit

let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
let iconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("Mysli-\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

func load(_ name: String) -> NSImage {
    guard let image = NSImage(contentsOf: resources.appendingPathComponent(name)) else {
        fatalError("can't read Resources/\(name); run this from the repo root")
    }
    return image
}
let full = load("icon.svg")
let small = load("icon-small.svg")

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        (pixels <= 32 ? small : full).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!
            .write(to: iconset.appendingPathComponent(name))
    }
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("Mysli.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("✓ Resources/Mysli.icns")
