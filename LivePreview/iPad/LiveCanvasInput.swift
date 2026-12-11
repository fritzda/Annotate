import PencilKit
import UIKit

@MainActor
final class LiveCanvasInput: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    private let canvas: PKCanvasView
    private let encoder = JSONEncoder()
    private var committed = [LiveInkStroke]()
    private var previewPoints = [LiveInkPoint]()
    private var previewTool: PKInkingTool?
    private var previewBaseCount = 0
    private var lastPreview = -Double.infinity
    private var lastSent: Data?
    private var reconcile: Task<Void, Never>?
    var onSnapshot: ((Data) -> Void)?
    var onContact: ((UITouch.TouchType) -> Void)?
    var onCommitted: ((Int) -> Void)?

    init(canvas: PKCanvasView) {
        self.canvas = canvas
        super.init()
        canvas.delegate = self
        canvas.drawingGestureRecognizer.addTarget(self, action: #selector(drawingGesture(_:)))
        let observer = UIGestureRecognizer(target: nil, action: nil)
        observer.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.requiresExclusiveTouchType = false
        observer.delegate = self
        canvas.addGestureRecognizer(observer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if canvas.isUserInteractionEnabled { onContact?(touch.type) }
        return false // PencilKit alone recognizes and owns drawing gestures.
    }

    func reset() {
        reconcile?.cancel()
        reconcile = nil
        previewTool = nil
        previewPoints = []
        committed = []
        lastSent = nil
        lastPreview = -.infinity
    }

    func clear() {
        guard canvas.isUserInteractionEnabled else { return }
        previewTool = nil
        previewPoints = []
        canvas.drawing = PKDrawing()
        publishCommitted()
    }

    func synchronize(force: Bool = false) {
        reconcile?.cancel()
        reconcile = nil
        if force { lastSent = nil }
        publishCommitted()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard canvas.isUserInteractionEnabled else { return }
        if previewTool != nil, canvas.drawing.strokes.count == previewBaseCount { return }
        scheduleCommit()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        scheduleCommit()
    }

    private func scheduleCommit() {
        reconcile?.cancel()
        reconcile = Task { [weak self] in
            // PencilKit can announce tool-up before it assigns the finished drawing.
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, let self else { return }
            reconcile = nil
            publishCommitted()
        }
    }

    private func publishCommitted() {
        guard canvas.isUserInteractionEnabled else { return }
        previewPoints = []
        previewTool = nil
        var drawing = canvas.drawing
        if drawing.strokes.count > LiveInk.maximumStrokes {
            drawing = PKDrawing(strokes: Array(drawing.strokes.prefix(LiveInk.maximumStrokes)))
            canvas.drawing = drawing
        }
        committed = CanvasInk.committed(drawing, in: canvas.bounds.size)
        onCommitted?(drawing.strokes.count)
        send(committed)
    }

    @objc private func drawingGesture(_ gesture: UIGestureRecognizer) {
        guard canvas.isUserInteractionEnabled else { return }
        switch gesture.state {
        case .began:
            if reconcile != nil {
                reconcile?.cancel()
                reconcile = nil
                publishCommitted()
            }
            guard let ink = canvas.tool as? PKInkingTool, committed.count < LiveInk.maximumStrokes else { return }
            previewTool = ink
            previewBaseCount = canvas.drawing.strokes.count
            previewPoints = []
            lastPreview = -.infinity
            preview(gesture.location(in: canvas))
        case .changed: preview(gesture.location(in: canvas))
        case .ended:
            preview(gesture.location(in: canvas), force: true)
            scheduleCommit()
        case .cancelled, .failed: scheduleCommit()
        default: break
        }
    }

    private func preview(_ location: CGPoint, force: Bool = false) {
        guard let tool = previewTool else { return }
        let size = canvas.bounds.size
        let point = CanvasInk.point(location, in: size)
        if let last = previewPoints.last, last.x == point.x, last.y == point.y, !force { return }
        if previewPoints.count >= 2048 {
            previewPoints = stride(from: 0, to: previewPoints.count, by: 2).map { previewPoints[$0] }
        }
        previewPoints.append(point)
        let now = CACurrentMediaTime()
        guard force || now - lastPreview >= 1.0 / 20 else { return }
        lastPreview = now
        let stroke = LiveInkStroke(points: previewPoints, width: CanvasInk.width(tool.width, in: size),
                                   color: CanvasInk.color(tool.color))
        send(committed + [stroke])
    }

    private func send(_ strokes: [LiveInkStroke]) {
        guard let bytes = try? encoder.encode(LiveInk(strokes: strokes)), bytes.count <= LiveInk.maximumBytes,
              bytes != lastSent else { return }
        lastSent = bytes
        onSnapshot?(bytes)
    }
}
