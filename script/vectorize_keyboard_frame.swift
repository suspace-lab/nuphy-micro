#!/usr/bin/env swift

import AppKit
import CoreImage
import CoreGraphics
import Foundation
import Vision

guard CommandLine.arguments.count == 3 else {
    fputs("usage: vectorize_keyboard_frame.swift INPUT.png OUTPUT.svg\n", stderr)
    exit(2)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])

guard let image = NSImage(contentsOf: inputURL),
      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("unable to read input image\n", stderr)
    exit(1)
}

// The approved raster has a few antialiased one-pixel gaps. Expand the dark
// strokes by less than one source pixel before contour detection so the SVG
// remains visually the same weight while producing continuous paths.
let sourceImage = CIImage(cgImage: cgImage)
let connectedImage = sourceImage
    .applyingFilter(
        "CIColorControls",
        parameters: [
            kCIInputContrastKey: 1.65,
            kCIInputBrightnessKey: -0.015,
        ]
    )
    .applyingFilter(
        "CIMorphologyMinimum",
        parameters: ["inputRadius": 0.78]
    )
let renderContext = CIContext(options: [.useSoftwareRenderer: true])
guard let contourImage = renderContext.createCGImage(connectedImage, from: sourceImage.extent) else {
    fputs("unable to prepare source image for contour detection\n", stderr)
    exit(1)
}

let request = VNDetectContoursRequest()
request.contrastAdjustment = 1.0
request.detectsDarkOnLight = true
request.maximumImageDimension = max(contourImage.width, contourImage.height)

let handler = VNImageRequestHandler(cgImage: contourImage, orientation: .up)
try handler.perform([request])

guard let observation = request.results?.first else {
    fputs("no contours detected\n", stderr)
    exit(1)
}

var contours: [VNContour] = []
func collect(_ contour: VNContour) {
    contours.append(contour)
    contour.childContours.forEach(collect)
}
observation.topLevelContours.forEach(collect)

let width = CGFloat(cgImage.width)
let height = CGFloat(cgImage.height)
var transform = CGAffineTransform(a: width, b: 0, c: 0, d: -height, tx: 0, ty: height)

func number(_ value: CGFloat) -> String {
    String(format: "%.2f", Double(value))
}

func svgCommands(for path: CGPath) -> String {
    var commands: [String] = []
    path.applyWithBlock { pointer in
        let element = pointer.pointee
        switch element.type {
        case .moveToPoint:
            commands.append("M\(number(element.points[0].x)) \(number(element.points[0].y))")
        case .addLineToPoint:
            commands.append("L\(number(element.points[0].x)) \(number(element.points[0].y))")
        case .addQuadCurveToPoint:
            commands.append(
                "Q\(number(element.points[0].x)) \(number(element.points[0].y)) " +
                "\(number(element.points[1].x)) \(number(element.points[1].y))"
            )
        case .addCurveToPoint:
            commands.append(
                "C\(number(element.points[0].x)) \(number(element.points[0].y)) " +
                "\(number(element.points[1].x)) \(number(element.points[1].y)) " +
                "\(number(element.points[2].x)) \(number(element.points[2].y))"
            )
        case .closeSubpath:
            commands.append("Z")
        @unknown default:
            break
        }
    }
    return commands.joined(separator: " ")
}

struct TracedContour {
    let index: Int
    let path: CGPath
    let bounds: CGRect
}

let tracedContours = contours.enumerated().compactMap { index, contour -> TracedContour? in
    guard let path = contour.normalizedPath.copy(using: &transform) else { return nil }
    return TracedContour(index: index, path: path, bounds: path.boundingBox)
}

// Vision traces a dark outline as two filled contours: its outside edge and
// its inside edge. Pair those contours and replace each ring with one true SVG
// stroke centred at the same location. This preserves the approved geometry
// while giving every shell/key outline one consistent visual weight.
let rectangleCandidates = tracedContours.filter {
    $0.bounds.width > 45 && $0.bounds.height > 35
}
var consumedRectangleContours = Set<Int>()
var cleanRectangles: [CGRect] = []

for outerCandidate in rectangleCandidates.sorted(by: {
    $0.bounds.width * $0.bounds.height > $1.bounds.width * $1.bounds.height
}) {
    guard !consumedRectangleContours.contains(outerCandidate.index) else { continue }

    let outer = outerCandidate.bounds
    let match = rectangleCandidates
        .filter { candidate in
            guard candidate.index != outerCandidate.index,
                  !consumedRectangleContours.contains(candidate.index) else { return false }

            let inner = candidate.bounds
            return inner.width < outer.width
                && inner.height < outer.height
                && outer.width - inner.width < 10
                && outer.height - inner.height < 10
                && abs(outer.midX - inner.midX) < 2
                && abs(outer.midY - inner.midY) < 2
        }
        .min { lhs, rhs in
            let lhsDelta = (outer.width - lhs.bounds.width) + (outer.height - lhs.bounds.height)
            let rhsDelta = (outer.width - rhs.bounds.width) + (outer.height - rhs.bounds.height)
            return lhsDelta < rhsDelta
        }

    guard let match else { continue }
    let inner = match.bounds
    consumedRectangleContours.insert(outerCandidate.index)
    consumedRectangleContours.insert(match.index)
    cleanRectangles.append(
        CGRect(
            x: (outer.minX + inner.minX) / 2,
            y: (outer.minY + inner.minY) / 2,
            width: (outer.maxX + inner.maxX) / 2 - (outer.minX + inner.minX) / 2,
            height: (outer.maxY + inner.maxY) / 2 - (outer.minY + inner.minY) / 2
        )
    )
}

func cornerRadius(for rect: CGRect) -> CGFloat {
    if rect.width > 1_530 { return 37 }
    if rect.width > 1_480 { return 25 }
    return 12
}

let rectangleElements = cleanRectangles
    .sorted {
        if abs($0.minY - $1.minY) > 2 { return $0.minY < $1.minY }
        return $0.minX < $1.minX
    }
    .map { rect in
        "  <rect x=\"\(number(rect.minX))\" y=\"\(number(rect.minY))\" " +
        "width=\"\(number(rect.width))\" height=\"\(number(rect.height))\" " +
        "rx=\"\(number(cornerRadius(for: rect)))\" class=\"outline\"/>"
    }
    .joined(separator: "\n")

// Keep the approved glyph contours and small side details at their original
// coordinates. Only the large traced outline rings are replaced.
let detailPathData = tracedContours
    .filter { !consumedRectangleContours.contains($0.index) }
    .map { svgCommands(for: $0.path) }
    .joined(separator: " ")

let svg = """
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="\(cgImage.width)" height="\(cgImage.height)" viewBox="0 0 \(cgImage.width) \(cgImage.height)" preserveAspectRatio="xMidYMid meet">
  <title>NuPhy keyboard top view</title>
  <desc>Vector contours traced from the approved clean keyboard line drawing.</desc>
  <rect width="100%" height="100%" fill="#fbfbfb"/>
  <style>
    .outline { fill: none; stroke: #202020; stroke-width: 2; vector-effect: non-scaling-stroke; }
  </style>
\(rectangleElements)
  <path d="\(detailPathData)" fill="#202020" fill-rule="evenodd"/>
</svg>
"""

try svg.write(to: outputURL, atomically: true, encoding: .utf8)
print(
    "wrote \(cleanRectangles.count) uniform outlines and " +
    "\(tracedContours.count - consumedRectangleContours.count) detail contours to \(outputURL.path)"
)
