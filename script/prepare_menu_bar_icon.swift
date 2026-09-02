import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(
        Data("usage: prepare_menu_bar_icon.swift OUTPUT\n".utf8)
    )
    exit(2)
}

guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 36,
    pixelsHigh: 36,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    throw NSError(domain: "NuphyMicroMenuBarIcon", code: 1)
}

NSGraphicsContext.saveGraphicsState()
defer { NSGraphicsContext.restoreGraphicsState() }
NSGraphicsContext.current = context
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: 36, height: 36).fill(using: .copy)

// A compact keycap silhouette remains recognizable at menu-bar size and ties
// the mark to the keyboard product without reproducing the full app icon.
let keycap = NSBezierPath(
    roundedRect: NSRect(x: 3.5, y: 5.5, width: 29, height: 25),
    xRadius: 6,
    yRadius: 6
)
keycap.lineWidth = 2.2
keycap.lineCapStyle = .round
keycap.lineJoinStyle = .round
NSColor.black.setStroke()
keycap.stroke()

// One compact connected gesture: an n-like entry, a low u/p transition, a
// tall h ascender, and a short y finish. The rhythm echoes the app wordmark,
// while the square proportions are designed specifically for 18-point use.
let signature = NSBezierPath()
signature.move(to: NSPoint(x: 8, y: 13))
signature.curve(
    to: NSPoint(x: 13.2, y: 22),
    controlPoint1: NSPoint(x: 10.2, y: 13),
    controlPoint2: NSPoint(x: 10.2, y: 22)
)
signature.curve(
    to: NSPoint(x: 17.1, y: 15.2),
    controlPoint1: NSPoint(x: 16.2, y: 22),
    controlPoint2: NSPoint(x: 14.4, y: 15.2)
)
signature.curve(
    to: NSPoint(x: 20.2, y: 15.2),
    controlPoint1: NSPoint(x: 19.2, y: 15.2),
    controlPoint2: NSPoint(x: 18.8, y: 18.8)
)
signature.curve(
    to: NSPoint(x: 23.1, y: 24.4),
    controlPoint1: NSPoint(x: 22.4, y: 15.2),
    controlPoint2: NSPoint(x: 20.8, y: 24.4)
)
signature.curve(
    to: NSPoint(x: 27.8, y: 14.2),
    controlPoint1: NSPoint(x: 26.4, y: 24.4),
    controlPoint2: NSPoint(x: 24.4, y: 14.2)
)
signature.lineWidth = 2.8
signature.lineCapStyle = .round
signature.lineJoinStyle = .round
signature.stroke()
context.flushGraphics()

guard let png = bitmap.representation(using: .png, properties: [:]) else {
    throw NSError(domain: "NuphyMicroMenuBarIcon", code: 2)
}
try png.write(
    to: URL(fileURLWithPath: CommandLine.arguments[1]),
    options: .atomic
)
