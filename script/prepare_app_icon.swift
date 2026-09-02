import AppKit
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: prepare_app_icon.swift INPUT OUTPUT\n".utf8))
    exit(2)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])
let inputData = try Data(contentsOf: inputURL)

guard let input = NSBitmapImageRep(data: inputData) else {
    throw NSError(domain: "NuphyMicroIcon", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "Unable to decode \(inputURL.path)",
    ])
}

let width = input.pixelsWide
let height = input.pixelsHigh
guard let output = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    throw NSError(domain: "NuphyMicroIcon", code: 2, userInfo: [
        NSLocalizedDescriptionKey: "Unable to allocate icon bitmap",
    ])
}

NSGraphicsContext.saveGraphicsState()
defer { NSGraphicsContext.restoreGraphicsState() }

guard let context = NSGraphicsContext(bitmapImageRep: output) else {
    throw NSError(domain: "NuphyMicroIcon", code: 3, userInfo: [
        NSLocalizedDescriptionKey: "Unable to create icon graphics context",
    ])
}

NSGraphicsContext.current = context
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
NSColor.clear.setFill()
canvas.fill(using: .copy)

// The generated artwork already contains the desired black squircle. This
// inset clip removes only its white canvas corners while preserving the mark.
let inset = CGFloat(width) * 0.014
let iconBounds = canvas.insetBy(dx: inset, dy: inset)
let cornerRadius = CGFloat(width) * 0.25
NSBezierPath(
    roundedRect: iconBounds,
    xRadius: cornerRadius,
    yRadius: cornerRadius
).addClip()

input.draw(in: canvas)
context.flushGraphics()

guard let png = output.representation(using: .png, properties: [:]) else {
    throw NSError(domain: "NuphyMicroIcon", code: 4, userInfo: [
        NSLocalizedDescriptionKey: "Unable to encode icon PNG",
    ])
}
try png.write(to: outputURL, options: .atomic)
