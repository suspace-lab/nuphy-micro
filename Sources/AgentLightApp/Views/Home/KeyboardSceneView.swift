import SwiftUI

/// Per-key appearance. The model remains independent of these colors so
/// layout, VIA metadata, and visual effects can evolve independently.
struct KeyboardKeyVisualState {
    var borderColor: Color = Color(red: 32 / 255, green: 32 / 255, blue: 32 / 255)
    var fillColor: Color = .clear
    var legendColor: Color = Color(red: 32 / 255, green: 32 / 255, blue: 32 / 255)
    var opacity: Double = 1
    var scale: CGFloat = 1
    var blurAmount: CGFloat = 0
    var frostAmount: Double = 0
    var borderWidth: CGFloat = 2
    var glowColor: Color = .clear
    var glowRadius: CGFloat = 0

    static let `default` = Self()

    var clampedOpacity: Double { min(max(opacity, 0), 1) }
    var clampedFrostAmount: Double { min(max(frostAmount, 0), 1) }
    var clampedScale: CGFloat { min(max(scale, 0.01), 4) }
    var clampedBlurAmount: CGFloat { min(max(blurAmount, 0), 80) }
    var clampedGlowRadius: CGFloat { min(max(glowRadius, 0), 40) }
}

enum KeyboardLEDZone: String, CaseIterable, Identifiable, Sendable {
    case left
    case right

    var id: String { rawValue }
}

/// Independently controllable side-light state. At its default value the
/// vector paths exactly match the dark LED outlines in the source SVG.
struct KeyboardLEDVisualState {
    var color: Color = Color(red: 32 / 255, green: 32 / 255, blue: 32 / 255)
    var intensity: Double = 1
    var glowRadius: CGFloat = 0

    var clampedIntensity: Double { min(max(intensity, 0), 1) }
    var clampedGlowRadius: CGFloat { min(max(glowRadius, 0), 40) }
}

struct KeyboardSpatialEffect {
    var progress: Double = 0
    var focusRect: CGRect = .zero
    var maximumDistance: CGFloat = 1
    var maximumBlur: CGFloat = 2
    var maximumFade: Double = 0.32

    func strength(at point: CGPoint) -> Double {
        guard progress > 0, maximumDistance > 0 else { return 0 }
        let dx = max(focusRect.minX - point.x, 0, point.x - focusRect.maxX)
        let dy = max(focusRect.minY - point.y, 0, point.y - focusRect.maxY)
        return min(hypot(dx, dy) / maximumDistance, 1) * progress
    }
}

/// Native SwiftUI rendering of the keyboard top view.
///
/// Geometry comes from `KeyboardLayout`; legends and side-light silhouettes
/// are parsed from the approved SVG's original vector path. No system font or
/// replacement glyph participates in rendering.
struct KeyboardSceneView: View {
    let layout: KeyboardLayout
    var keyStates: [KeyboardKey.ID: KeyboardKeyVisualState]
    var backgroundColor: Color
    var caseBorderColor: Color
    var caseBorderWidth: CGFloat
    var spatialEffect: KeyboardSpatialEffect
    var leftLEDState: KeyboardLEDVisualState
    var rightLEDState: KeyboardLEDVisualState
    var onKeyTap: ((KeyboardKey) -> Void)?
    var onLEDTap: ((KeyboardLEDZone) -> Void)?

    private let vectorArtwork = KeyboardVectorArtwork.shared

    init(
        layout: KeyboardLayout = .reference,
        keyStates: [KeyboardKey.ID: KeyboardKeyVisualState] = [:],
        backgroundColor: Color = Color(red: 251 / 255, green: 251 / 255, blue: 251 / 255),
        caseBorderColor: Color = Color(red: 32 / 255, green: 32 / 255, blue: 32 / 255),
        caseBorderWidth: CGFloat = 2,
        spatialEffect: KeyboardSpatialEffect = .init(),
        leftLEDState: KeyboardLEDVisualState = .init(),
        rightLEDState: KeyboardLEDVisualState = .init(),
        onKeyTap: ((KeyboardKey) -> Void)? = nil,
        onLEDTap: ((KeyboardLEDZone) -> Void)? = nil
    ) {
        self.layout = layout
        self.keyStates = keyStates
        self.backgroundColor = backgroundColor
        self.caseBorderColor = caseBorderColor
        self.caseBorderWidth = caseBorderWidth
        self.spatialEffect = spatialEffect
        self.leftLEDState = leftLEDState
        self.rightLEDState = rightLEDState
        self.onKeyTap = onKeyTap
        self.onLEDTap = onLEDTap
    }

    var body: some View {
        GeometryReader { proxy in
            let canvas = CGRect(origin: .zero, size: proxy.size)
            let fittedOuterCase = fittedCaseFrame(KeyboardLayout.outerCaseFrame, in: canvas)
            let fittedInnerCase = fittedCaseFrame(KeyboardLayout.innerCaseFrame, in: canvas)
            let scale = min(
                canvas.width / KeyboardLayout.referenceSize.width,
                canvas.height / KeyboardLayout.referenceSize.height
            )
            let fittedOrigin = CGPoint(
                x: canvas.midX - KeyboardLayout.referenceSize.width * scale / 2,
                y: canvas.midY - KeyboardLayout.referenceSize.height * scale / 2
            )

            ZStack(alignment: .topLeading) {
                backgroundColor

                if spatialEffect.progress > 0 && spatialEffect.maximumBlur > 0 {
                    spatialEffectLayer(
                        outerFrame: fittedOuterCase,
                        innerFrame: fittedInnerCase,
                        origin: fittedOrigin,
                        scale: scale,
                        canvasSize: canvas.size
                    )
                } else {
                    keyboardArtwork(
                        outerFrame: fittedOuterCase,
                        innerFrame: fittedInnerCase,
                        origin: fittedOrigin,
                        scale: scale,
                        canvas: canvas
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .aspectRatio(
            KeyboardLayout.referenceSize.width / KeyboardLayout.referenceSize.height,
            contentMode: .fit
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Air60 V2 keyboard")
    }

    /// The complete foreground scene. Keeping every visible part in this one
    /// symbol means the spatial field applies identically to the case, keys,
    /// vector legends, LED strips, and any artwork added here in the future.
    @ViewBuilder
    private func keyboardArtwork(
        outerFrame: CGRect,
        innerFrame: CGRect,
        origin: CGPoint,
        scale: CGFloat,
        canvas: CGRect
    ) -> some View {
        ZStack(alignment: .topLeading) {
            caseOutlineLayer(
                outerFrame: outerFrame,
                innerFrame: innerFrame,
                scale: scale,
                canvasSize: canvas.size
            )

            ledLayer(
                zone: .left,
                subpaths: vectorArtwork.leftLED,
                state: leftLEDState,
                origin: origin,
                scale: scale,
                canvasSize: canvas.size
            )
            ledLayer(
                zone: .right,
                subpaths: vectorArtwork.rightLED,
                state: rightLEDState,
                origin: origin,
                scale: scale,
                canvasSize: canvas.size
            )

            ForEach(layout.keys) { key in
                let frame = layout.frame(of: key, in: canvas)
                keyView(key, frame: frame, scale: scale)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
    }

    private func spatialEffectLayer(
        outerFrame: CGRect,
        innerFrame: CGRect,
        origin: CGPoint,
        scale: CGFloat,
        canvasSize: CGSize
    ) -> some View {
        Canvas { context, _ in
            guard let artwork = context.resolveSymbol(id: 1) else { return }

            // Fine spatial sampling avoids semantic boundaries: a key edge,
            // its glyph, and the case below it all receive the value at their
            // own position. The distance curve itself remains strictly linear.
            let columns = 32
            let rows = 18
            let tileWidth = canvasSize.width / CGFloat(columns)
            let tileHeight = canvasSize.height / CGFloat(rows)

            for row in 0..<rows {
                for column in 0..<columns {
                    let tile = CGRect(
                        x: CGFloat(column) * tileWidth,
                        y: CGFloat(row) * tileHeight,
                        width: tileWidth + 0.5,
                        height: tileHeight + 0.5
                    )
                    let samplePoint = CGPoint(
                        x: (tile.midX - origin.x) / scale,
                        y: (tile.midY - origin.y) / scale
                    )
                    let strength = spatialEffect.strength(at: samplePoint)
                    var tileContext = context
                    tileContext.clip(to: Path(tile))
                    if strength > 0 {
                        tileContext.addFilter(.blur(
                            radius: spatialEffect.maximumBlur * strength
                        ))
                    }
                    tileContext.opacity = 1 - spatialEffect.maximumFade * strength
                    tileContext.draw(artwork, at: .zero, anchor: .topLeading)
                }
            }
        } symbols: {
            keyboardArtwork(
                outerFrame: outerFrame,
                innerFrame: innerFrame,
                origin: origin,
                scale: scale,
                canvas: CGRect(origin: .zero, size: canvasSize)
            )
            .tag(1)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func keyView(_ key: KeyboardKey, frame: CGRect, scale: CGFloat) -> some View {
        let state = keyStates[key.id] ?? .default
        let radius = min(key.cornerRadius * scale, min(frame.width, frame.height) / 2)

        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .circular)
                .fill(state.fillColor)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .circular)
                        .stroke(state.borderColor, lineWidth: state.borderWidth)
                }
                .shadow(color: state.glowColor.opacity(0.68), radius: state.clampedGlowRadius)

            if state.clampedFrostAmount > 0 {
                RoundedRectangle(cornerRadius: radius, style: .circular)
                    .fill(.white.opacity(0.48 * state.clampedFrostAmount))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .circular)
                            .stroke(.white.opacity(0.24 * state.clampedFrostAmount), lineWidth: 0.7)
                    }
            }

            Canvas { context, _ in
                context.fill(
                    glyphPath(for: key, scale: scale),
                    with: .color(state.legendColor),
                    style: FillStyle(eoFill: true)
                )
            }
            .frame(width: frame.width, height: frame.height)
        }
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .circular))
        .scaleEffect(state.clampedScale)
        .opacity(state.clampedOpacity * (spatialEffect.maximumBlur == 0
            ? 1 - spatialEffect.maximumFade * spatialEffect.strength(at: CGPoint(x: key.frame.midX, y: key.frame.midY))
            : 1))
        .blur(radius: state.clampedBlurAmount)
        .onTapGesture {
            onKeyTap?(key)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(for: key))
        .accessibilityAddTraits(onKeyTap == nil ? [] : .isButton)
    }

    private func glyphPath(for key: KeyboardKey, scale: CGFloat) -> Path {
        var path = Path()
        for subpath in vectorArtwork.glyphsByKey[key.id] ?? [] {
            guard let first = subpath.points.first else { continue }
            path.move(to: CGPoint(
                x: (first.x - key.frame.minX) * scale,
                y: (first.y - key.frame.minY) * scale
            ))
            for point in subpath.points.dropFirst() {
                path.addLine(to: CGPoint(
                    x: (point.x - key.frame.minX) * scale,
                    y: (point.y - key.frame.minY) * scale
                ))
            }
            path.closeSubpath()
        }
        return path
    }

    private func caseOutlineLayer(
        outerFrame: CGRect,
        innerFrame: CGRect,
        scale: CGFloat,
        canvasSize: CGSize
    ) -> some View {
        let outerPath = Path(
            roundedRect: outerFrame,
            cornerRadius: KeyboardLayout.outerCaseCornerRadius * scale
        )
        let innerPath = Path(
            roundedRect: innerFrame,
            cornerRadius: KeyboardLayout.innerCaseCornerRadius * scale
        )

        return Canvas { context, _ in
            context.stroke(outerPath, with: .color(caseBorderColor), lineWidth: caseBorderWidth)
            context.stroke(innerPath, with: .color(caseBorderColor), lineWidth: caseBorderWidth)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(false)
    }

    private func ledLayer(
        zone: KeyboardLEDZone,
        subpaths: [KeyboardVectorArtwork.Subpath],
        state: KeyboardLEDVisualState,
        origin: CGPoint,
        scale: CGFloat,
        canvasSize: CGSize
    ) -> some View {
        let path = referencePath(subpaths, origin: origin, scale: scale)
        return Canvas { context, _ in
            if state.clampedGlowRadius > 0 {
                context.addFilter(.shadow(
                    color: state.color.opacity(state.clampedIntensity * 0.65),
                    radius: state.clampedGlowRadius
                ))
            }
            context.fill(
                path,
                with: .color(state.color.opacity(state.clampedIntensity)),
                style: FillStyle(eoFill: true)
            )
        }
            .frame(width: canvasSize.width, height: canvasSize.height)
            .contentShape(referencePath(subpaths, origin: origin, scale: scale))
            .onTapGesture { onLEDTap?(zone) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(zone == .left ? "Left LED strip" : "Right LED strip")
            .accessibilityAddTraits(onLEDTap == nil ? [] : .isButton)
    }

    private func referencePath(
        _ subpaths: [KeyboardVectorArtwork.Subpath],
        origin: CGPoint,
        scale: CGFloat
    ) -> Path {
        var path = Path()
        for subpath in subpaths {
            guard let first = subpath.points.first else { continue }
            path.move(to: CGPoint(
                x: origin.x + first.x * scale,
                y: origin.y + first.y * scale
            ))
            for point in subpath.points.dropFirst() {
                path.addLine(to: CGPoint(
                    x: origin.x + point.x * scale,
                    y: origin.y + point.y * scale
                ))
            }
            path.closeSubpath()
        }
        return path
    }

    private func fittedCaseFrame(_ referenceFrame: CGRect, in canvas: CGRect) -> CGRect {
        let scale = min(
            canvas.width / KeyboardLayout.referenceSize.width,
            canvas.height / KeyboardLayout.referenceSize.height
        )
        let fittedSize = CGSize(
            width: KeyboardLayout.referenceSize.width * scale,
            height: KeyboardLayout.referenceSize.height * scale
        )
        let origin = CGPoint(
            x: canvas.midX - fittedSize.width / 2,
            y: canvas.midY - fittedSize.height / 2
        )
        return CGRect(
            x: origin.x + referenceFrame.minX * scale,
            y: origin.y + referenceFrame.minY * scale,
            width: referenceFrame.width * scale,
            height: referenceFrame.height * scale
        )
    }

    private func accessibilityLabel(for key: KeyboardKey) -> String {
        if let secondary = key.legends.secondary {
            return "\(key.legends.primary), \(secondary)"
        }
        return key.legends.primary
    }
}
