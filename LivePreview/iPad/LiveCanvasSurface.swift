import CoreVideo
import Metal
import PencilKit
import UIKit

/// The CVMetalTexture wrapper and its image must outlive GPU access to the texture.
private struct TextureLease: @unchecked Sendable {
    let source: LiveVideoFrame
    let wrapper: CVMetalTexture
}

@MainActor
final class LiveVideoView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private let queue: any MTLCommandQueue
    private let cache: CVMetalTextureCache
    private var active = true
    private var presenting = false
    private var holding = false
    private var presentationGeneration: UInt = 0
    private var pending: LiveVideoFrame?
    private(set) var presentedFrame: LiveVideoFrame?
    var onPresented: ((Int, Int, UInt64?) -> Void)?
    var onError: (() -> Void)?

    init?(device: any MTLDevice) {
        var textureCache: CVMetalTextureCache?
        guard let queue = device.makeCommandQueue(),
              CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache) == kCVReturnSuccess,
              let textureCache else { return nil }
        self.queue = queue
        cache = textureCache
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.isOpaque = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        active = false
        pending = nil
        presentedFrame = nil
        onPresented = nil
        onError = nil
        removeFromSuperview()
    }

    func submit(_ frame: LiveVideoFrame) {
        guard !holding else { return }
        pending = frame
        presentNext()
    }

    func hold() {
        holding = true
        presentationGeneration &+= 1
        pending = nil
    }

    func resume() { holding = false }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        presentNext()
    }

    func presentNext() {
        guard active, !holding, !presenting, window?.windowScene?.activationState == .foregroundActive,
              let frame = pending else { return }
        pending = nil
        let width = frame.width
        let height = frame.height
        let size = CGSize(width: width, height: height)
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        var wrapped: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, frame.pixels, nil, .bgra8Unorm,
                                                        width, height, 0, &wrapped) == kCVReturnSuccess,
              let wrapped, let source = CVMetalTextureGetTexture(wrapped),
              let drawable = metalLayer.nextDrawable(), let command = queue.makeCommandBuffer(),
              let blit = command.makeBlitCommandEncoder() else { onError?(); return }
        // The drawable has the display's pixel dimensions. Core Animation fits it into the board.
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: drawable.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()
        presenting = true
        let lease = TextureLease(source: frame, wrapper: wrapped)
        command.addCompletedHandler { [weak self] result in
            withExtendedLifetime(lease) {}
            if result.status == .error {
                Task { @MainActor [weak self] in self?.onError?() }
            }
        }
        let signature = frame.signature
        let generation = presentationGeneration
        drawable.addPresentedHandler { [weak self] drawable in
            let shown = drawable.presentedTime > 0
            Task { @MainActor [weak self] in
                guard let self, active else { return }
                if shown {
                    presentedFrame = frame
                    if generation == presentationGeneration { onPresented?(width, height, signature) }
                } else if generation == presentationGeneration, !holding {
                    // Core Animation may skip the first drawable while installing the layer.
                    // A still desktop sends no more pictures. Retry locally with the newest one.
                    pending = pending ?? frame
                    try? await Task.sleep(for: .milliseconds(50))
                }
                presenting = false
                presentNext()
            }
        }
        command.present(drawable)
        command.commit()
    }
}

/// Keep PencilKit in stable display coordinates while the view resizes or rotates.
@MainActor
final class LiveCanvasSurface: UIView {
    let canvas = LiveHistoryCanvas()
    /// Static backdrop and display guides sit between the Metal frame and all annotations.
    let backdrop = UIView()
    let guides = UIView()
    var toolbarInset: CGFloat = 0 { didSet { if oldValue != toolbarInset { setNeedsLayout() } } }
    var toolbarEdge = LiveToolbarEdge.bottom { didSet { if oldValue != toolbarEdge { setNeedsLayout() } } }
    var onSizeChange: (() -> Void)?
    private var lastLayoutSize = CGSize.zero
    private let board = UIView()
    private(set) var video: LiveVideoView?

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        board.clipsToBounds = true
        board.isHidden = true
        addSubview(board)
        for view in [backdrop, guides] {
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            board.addSubview(view)
        }
        board.addSubview(canvas)
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .anyInput
        canvas.overrideUserInterfaceStyle = .light
        canvas.accessibilityIdentifier = "liveDrawingCanvas"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func install(_ video: LiveVideoView) {
        self.video?.stop()
        self.video = video
        board.insertSubview(video, at: 0)
    }

    func pauseVideo() {
        board.isHidden = true
        video?.stop()
        video = nil
        canvas.isUserInteractionEnabled = false
    }

    func reset() {
        pauseVideo()
        canvas.drawing = PKDrawing()
        canvas.undoManager?.removeAllActions()
    }

    /// The share grant supplies the coordinate system before either ink or pixels is installed.
    func configure(for display: LiveDisplayDescriptor) -> CGSize {
        let width: CGFloat = 1024
        let size = CGSize(width: width, height: width * display.height / display.width)
        if board.bounds.size != size {
            board.bounds = CGRect(origin: .zero, size: size)
            canvas.frame = board.bounds
            canvas.contentSize = size
            canvas.contentOffset = .zero
            video?.frame = board.bounds
            setNeedsLayout()
        }
        return size
    }

    func showFrozenDrawing() {
        // Fencing the previous display removed its Metal view before this epoch was acknowledged.
        guard video == nil else { return }
        board.isHidden = false
    }

    func show(_ frame: LiveVideoFrame) {
        // A new video layer also needs its frame when reconnecting at the same resolution.
        video?.frame = board.bounds
        layoutIfNeeded()
        board.isHidden = false
        video?.submit(frame)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            onSizeChange?()
        }
        guard bounds.width > 0, bounds.height > 0, board.bounds.width > 0, board.bounds.height > 0 else { return }
        let area = toolbarEdge.canvas(in: bounds, reserving: toolbarInset)
        let scale = min(max(1, area.width) / board.bounds.width, max(1, area.height) / board.bounds.height)
        board.transform = CGAffineTransform(scaleX: scale, y: scale)
        board.center = CGPoint(x: area.midX, y: area.midY)
    }
}
