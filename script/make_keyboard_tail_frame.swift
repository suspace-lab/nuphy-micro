#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let targetWidth = Int(arguments[1]),
      let targetHeight = Int(arguments[2]) else {
    fputs("usage: make_keyboard_tail_frame.swift <width> <height> <source>\n", stderr)
    exit(2)
}

let sourceURL = URL(fileURLWithPath: arguments[3])
let outputURL = sourceURL
    .deletingLastPathComponent()
    .appendingPathComponent("keyboard-binding-tail-frame.png")

guard let sourceImage = NSImage(contentsOf: sourceURL),
      let source = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
          data: nil,
          width: targetWidth,
          height: targetHeight,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else {
    fputs("unable to initialize renderer for: \(sourceURL.path)\n", stderr)
    exit(1)
}

let width = CGFloat(targetWidth)
let height = CGFloat(targetHeight)
let sourceWidth = CGFloat(source.width)
let sourceHeight = CGFloat(source.height)
let scale = width / sourceWidth
let fittedHeight = sourceHeight * scale
let imageRect = CGRect(x: 0, y: (height - fittedHeight) / 2, width: width, height: fittedHeight)

context.setFillColor(NSColor.white.cgColor)
context.fill(CGRect(x: 0, y: 0, width: width, height: height))

context.interpolationQuality = .high
context.draw(source, in: imageRect)

// Keep the number and QWERTY rows crisp. Lower rows progressively lose
// contrast and disappear into white without a hard crop.
let gradientColors = [
    NSColor(calibratedWhite: 1, alpha: 1).cgColor,
    NSColor(calibratedWhite: 1, alpha: 1).cgColor,
    NSColor(calibratedWhite: 1, alpha: 0.64).cgColor,
    NSColor(calibratedWhite: 1, alpha: 0).cgColor,
] as CFArray
let locations: [CGFloat] = [0, 0.31, 0.47, 0.61]

guard let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations) else {
    fputs("unable to create fade gradient\n", stderr)
    exit(1)
}

context.drawLinearGradient(
    gradient,
    start: CGPoint(x: 0, y: 0),
    end: CGPoint(x: 0, y: height),
    options: [.drawsAfterEndLocation]
)

guard let rendered = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:]) else {
    fputs("unable to encode output PNG\n", stderr)
    exit(1)
}

do {
    try png.write(to: outputURL, options: .atomic)
    print(outputURL.path)
} catch {
    fputs("unable to write output: \(error)\n", stderr)
    exit(1)
}
