import AVFoundation
import UIKit

/// A bundled single-frame movie keeps the same four quadrants on screen while drawing.
final class MovieBackdrop: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var onStateChange: (() -> Void)?
    private let player = AVPlayer()
    private let url = Bundle.main.url(forResource: "corners", withExtension: "mov")
    private var readiness: NSKeyValueObservation?
    private var itemStatus: NSKeyValueObservation?
    private var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var isFrameReady: Bool { !isHidden && videoLayer.isReadyForDisplay }

    var status: String? {
        guard !isHidden else { return nil }
        guard url != nil else { return "Movie missing" }
        if player.currentItem?.status == .failed || player.status == .failed { return "Movie failed" }
        return isFrameReady ? "Movie frame ready" : "Movie loading"
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isOpaque = true
        isUserInteractionEnabled = false
        backgroundColor = .black
        videoLayer.videoGravity = .resizeAspect
        videoLayer.player = player
        player.isMuted = true
        player.actionAtItemEnd = .pause
        readiness = videoLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.onStateChange?() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func toggle() {
        isHidden.toggle()
        if isHidden {
            player.pause()
        } else if let url {
            if player.currentItem == nil {
                let item = AVPlayerItem(url: url)
                itemStatus = item.observe(\.status, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.onStateChange?() }
                }
                player.replaceCurrentItem(with: item)
            }
            player.seek(to: .zero)
            player.play()
        }
        onStateChange?()
    }
}
