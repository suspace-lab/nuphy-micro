@preconcurrency import AVFoundation
import Foundation

@MainActor
final class KeyboardVideoController: NSObject {
    // The source is 3.916667 seconds. Its final source-second runs 20% faster
    // than the preceding section; both sections are then accelerated by the
    // same global factor so the complete transition lands at two seconds.
    static let transitionSourceDuration = 3.916667
    static let transitionTailDuration = 1.0
    static let transitionTailSpeedup = 1.2
    static let transitionTargetDuration = 2.0
    static let transitionPlaybackRate = Float(
        ((transitionSourceDuration - transitionTailDuration)
            + transitionTailDuration / transitionTailSpeedup)
            / transitionTargetDuration
    )
    static let transitionTailPlaybackRate = transitionPlaybackRate * Float(transitionTailSpeedup)

    enum PlaybackError: LocalizedError {
        case missingResource
        case failedToPlay(underlying: Error?)

        var errorDescription: String? {
            switch self {
            case .missingResource:
                "The keyboard transition video is missing from the app bundle."
            case let .failedToPlay(underlying):
                underlying?.localizedDescription ?? "The keyboard transition video could not be played."
            }
        }
    }

    let player = AVPlayer()

    private let videoURL: URL
    private var playerItem: AVPlayerItem?
    private var completion: (() -> Void)?
    private var failure: ((Error) -> Void)?
    private var hasDeliveredResult = false
    private var tailBoundaryObserver: Any?

    init(videoURL: URL) {
        self.videoURL = videoURL
        super.init()
        player.actionAtItemEnd = .pause
    }

    static func bundledTransitionURL() -> URL? {
        if let url = Bundle.main.url(
            forResource: "keyboard-transition",
            withExtension: "mp4",
            subdirectory: "KeyboardAnimation"
        ) {
            return url
        }

        return Bundle.module.url(
            forResource: "keyboard-transition",
            withExtension: "mp4",
            subdirectory: "KeyboardAnimation"
        )
    }

    func play(
        onCompletion: @escaping () -> Void,
        onFailure: @escaping (Error) -> Void
    ) {
        stop()
        completion = onCompletion
        failure = onFailure
        hasDeliveredResult = false

        let item = AVPlayerItem(url: videoURL)
        playerItem = item
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playbackDidFinish(_:)),
            name: .AVPlayerItemDidPlayToEndTime,
            object: item
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playbackDidFail(_:)),
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item
        )

        player.replaceCurrentItem(with: item)
        let tailStart = CMTime(
            seconds: Self.transitionSourceDuration - Self.transitionTailDuration,
            preferredTimescale: 600
        )
        tailBoundaryObserver = player.addBoundaryTimeObserver(
            forTimes: [NSValue(time: tailStart)],
            queue: .main
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.player.rate = Self.transitionTailPlaybackRate
            }
        }
        // AVPlayerLayer can decode and present the first frame while paused.
        // Playback starts only after the view reports isReadyForDisplay, which
        // prevents the previous play -> pause -> seek -> play startup flash.
        player.pause()
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        removeTailBoundaryObserver()
        if let playerItem {
            NotificationCenter.default.removeObserver(
                self,
                name: .AVPlayerItemDidPlayToEndTime,
                object: playerItem
            )
            NotificationCenter.default.removeObserver(
                self,
                name: .AVPlayerItemFailedToPlayToEndTime,
                object: playerItem
            )
        }
        player.replaceCurrentItem(with: nil)
        playerItem = nil
        completion = nil
        failure = nil
    }

    func resumePlayback(rate: Float = transitionPlaybackRate) {
        player.playImmediately(atRate: rate)
    }

    @objc private func playbackDidFinish(_ notification: Notification) {
        guard !hasDeliveredResult else { return }
        hasDeliveredResult = true
        player.pause()
        completion?()
        clearCallbacksAndObservers()
    }

    @objc private func playbackDidFail(_ notification: Notification) {
        guard !hasDeliveredResult else { return }
        hasDeliveredResult = true
        player.pause()
        let underlying = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
        failure?(PlaybackError.failedToPlay(underlying: underlying))
        clearCallbacksAndObservers()
    }

    private func clearCallbacksAndObservers() {
        removeTailBoundaryObserver()
        if let playerItem {
            NotificationCenter.default.removeObserver(
                self,
                name: .AVPlayerItemDidPlayToEndTime,
                object: playerItem
            )
            NotificationCenter.default.removeObserver(
                self,
                name: .AVPlayerItemFailedToPlayToEndTime,
                object: playerItem
            )
        }
        completion = nil
        failure = nil
    }

    private func removeTailBoundaryObserver() {
        if let tailBoundaryObserver {
            player.removeTimeObserver(tailBoundaryObserver)
            self.tailBoundaryObserver = nil
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
