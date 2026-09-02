import AppKit
@preconcurrency import AVFoundation
import SwiftUI

struct KeyboardVideoView: NSViewRepresentable {
    var videoURL: URL?
    var videoGravity: AVLayerVideoGravity
    var onReadyToDisplay: () -> Void
    var onPlaybackCompleted: () -> Void
    var onPlaybackFailed: (Error) -> Void

    init(
        videoURL: URL? = KeyboardVideoController.bundledTransitionURL(),
        videoGravity: AVLayerVideoGravity = .resizeAspect,
        onReadyToDisplay: @escaping () -> Void = {},
        onPlaybackCompleted: @escaping () -> Void,
        onPlaybackFailed: @escaping (Error) -> Void
    ) {
        self.videoURL = videoURL
        self.videoGravity = videoGravity
        self.onReadyToDisplay = onReadyToDisplay
        self.onPlaybackCompleted = onPlaybackCompleted
        self.onPlaybackFailed = onPlaybackFailed
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> KeyboardPlayerView {
        let view = KeyboardPlayerView()
        view.videoGravity = videoGravity
        context.coordinator.startPlayback(in: view)
        return view
    }

    func updateNSView(_ nsView: KeyboardPlayerView, context: Context) {
        context.coordinator.parent = self
        nsView.videoGravity = videoGravity
    }

    static func dismantleNSView(_ nsView: KeyboardPlayerView, coordinator: Coordinator) {
        coordinator.stopPlayback()
        nsView.player = nil
    }

    @MainActor
    final class Coordinator {
        var parent: KeyboardVideoView
        private var controller: KeyboardVideoController?
        private var readinessTask: Task<Void, Never>?
        private var hasStarted = false
        private var hasDeliveredReadiness = false

        init(parent: KeyboardVideoView) {
            self.parent = parent
        }

        func startPlayback(in view: KeyboardPlayerView) {
            guard !hasStarted else { return }
            hasStarted = true

            guard let videoURL = parent.videoURL else {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onPlaybackFailed(KeyboardVideoController.PlaybackError.missingResource)
                }
                return
            }

            let controller = KeyboardVideoController(videoURL: videoURL)
            self.controller = controller
            controller.play(
                onCompletion: { [weak self] in
                    self?.parent.onPlaybackCompleted()
                },
                onFailure: { [weak self] error in
                    self?.parent.onPlaybackFailed(error)
                }
            )
            view.player = controller.player

            readinessTask = Task { @MainActor [weak self, weak view] in
                // Keep the poster above the paused player until AVPlayerLayer
                // has decoded the first frame. The poster is the exact first
                // video frame, so the handoff does not need a crossfade or a
                // second seek that could expose a transient frame.
                for _ in 0..<180 {
                    guard !Task.isCancelled else { return }
                    if view?.isReadyForDisplay == true {
                        self?.deliverReadiness()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                self?.deliverReadiness()
            }
        }

        func stopPlayback() {
            readinessTask?.cancel()
            readinessTask = nil
            controller?.stop()
            controller = nil
        }

        private func deliverReadiness() {
            guard !hasDeliveredReadiness else { return }
            hasDeliveredReadiness = true
            parent.onReadyToDisplay()
            // Let SwiftUI commit the visibility change before advancing away
            // from the poster-matched first frame.
            DispatchQueue.main.async { [weak self] in
                self?.controller?.resumePlayback()
            }
        }
    }
}

final class KeyboardPlayerView: NSView {
    private let playerLayer = AVPlayerLayer()

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    var videoGravity: AVLayerVideoGravity {
        get { playerLayer.videoGravity }
        set { playerLayer.videoGravity = newValue }
    }

    var isReadyForDisplay: Bool { playerLayer.isReadyForDisplay }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let artworkBackground = NSColor(
            srgbRed: 251.0 / 255.0,
            green: 251.0 / 255.0,
            blue: 251.0 / 255.0,
            alpha: 1
        )
        layer?.backgroundColor = artworkBackground.cgColor
        playerLayer.backgroundColor = artworkBackground.cgColor
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
