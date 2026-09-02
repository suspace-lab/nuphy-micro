import CoreGraphics
import Foundation

/// Vector layers extracted directly from the approved SVG's single compound
/// path. Nothing here substitutes a font or redraws a legend.
struct KeyboardVectorArtwork {
    struct Subpath: Sendable {
        let points: [CGPoint]
        let bounds: CGRect
    }

    let glyphsByKey: [KeyboardKey.ID: [Subpath]]
    let leftLED: [Subpath]
    let rightLED: [Subpath]
    let sourceSubpathCount: Int

    static let empty = Self(
        glyphsByKey: [:],
        leftLED: [],
        rightLED: [],
        sourceSubpathCount: 0
    )

    static let shared = load()

    static func load(bundle: Bundle = .main) -> Self {
        let bundles = bundle == .main ? [bundle, Bundle.module] : [bundle]
        guard let url = bundles.lazy.compactMap({ candidate in
            candidate.url(
                forResource: "keyboard-top-last-frame",
                withExtension: "svg",
                subdirectory: "KeyboardAnimation"
            ) ?? candidate.url(forResource: "keyboard-top-last-frame", withExtension: "svg")
        }).first,
        let source = try? String(contentsOf: url, encoding: .utf8),
        let pathData = firstPathData(in: source) else {
            return .empty
        }

        let subpaths = parse(pathData)
        let layout = KeyboardLayout.reference
        var glyphsByKey: [KeyboardKey.ID: [Subpath]] = [:]
        var leftLED: [Subpath] = []
        var rightLED: [Subpath] = []

        for subpath in subpaths {
            let center = CGPoint(x: subpath.bounds.midX, y: subpath.bounds.midY)
            if let key = layout.keys.first(where: { $0.frame.contains(center) }) {
                glyphsByKey[key.id, default: []].append(subpath)
            } else if center.x < KeyboardLayout.innerCaseFrame.minX {
                leftLED.append(subpath)
            } else if center.x > KeyboardLayout.innerCaseFrame.maxX {
                rightLED.append(subpath)
            }
        }

        return Self(
            glyphsByKey: glyphsByKey,
            leftLED: leftLED,
            rightLED: rightLED,
            sourceSubpathCount: subpaths.count
        )
    }

    private static func firstPathData(in source: String) -> String? {
        guard let expression = try? NSRegularExpression(
            pattern: #"<path\b[^>]*\bd="([^"]+)""#
        ) else { return nil }
        let range = NSRange(source.startIndex..., in: source)
        guard let match = expression.firstMatch(in: source, range: range),
              let capture = Range(match.range(at: 1), in: source) else { return nil }
        return String(source[capture])
    }

    private static func parse(_ pathData: String) -> [Subpath] {
        guard let expression = try? NSRegularExpression(
            pattern: #"[MLZ]|-?(?:\d+\.\d+|\d+)"#
        ) else { return [] }
        let range = NSRange(pathData.startIndex..., in: pathData)
        let tokens = expression.matches(in: pathData, range: range).compactMap { match -> String? in
            guard let tokenRange = Range(match.range, in: pathData) else { return nil }
            return String(pathData[tokenRange])
        }

        var result: [Subpath] = []
        var points: [CGPoint] = []
        var index = 0

        func finishSubpath() {
            guard !points.isEmpty else { return }
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(),
                  let minY = ys.min(), let maxY = ys.max() else { return }
            result.append(Subpath(
                points: points,
                bounds: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            ))
            points.removeAll(keepingCapacity: true)
        }

        while index < tokens.count {
            let command = tokens[index]
            index += 1
            switch command {
            case "M":
                finishSubpath()
                fallthrough
            case "L":
                guard index + 1 < tokens.count,
                      let x = Double(tokens[index]),
                      let y = Double(tokens[index + 1]) else { return [] }
                points.append(CGPoint(x: x, y: y))
                index += 2
            case "Z":
                finishSubpath()
            default:
                return []
            }
        }
        finishSubpath()
        return result
    }
}
