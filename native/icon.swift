// Draws the app icon: swift icon.swift <output.png>
import AppKit
let size = 1024.0
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
NSColor(red: 0.10, green: 0.16, blue: 0.20, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
NSColor(red: 0.97, green: 0.80, blue: 0.45, alpha: 1).setFill()
for (i, h) in [150.0, 330, 520, 270, 420, 200, 110].enumerated() {
    NSBezierPath(roundedRect: NSRect(x: 217 + Double(i) * 88, y: (size - h) / 2, width: 62, height: h), xRadius: 31, yRadius: 31).fill()
}
try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
