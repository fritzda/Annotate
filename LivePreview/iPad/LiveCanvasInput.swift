import PencilKit
import UIKit

@MainActor
final class LiveCanvasInput: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    private let canvas: PKCanvasView
    private(set) var committed = [LiveInkStroke]()
    private(set) var committedDrawing = PKDrawing()
    private(set) var nativeRevision: UUID?
    private var previewPoints = [LiveInkPoint]()
    private var previewTool: PKInkingTool?
    private var previewBaseCount = 0
    private var lastPreview = -Double.infinity
    private var lastSent: LiveInk?
    private var lastWasPreview = false
    private var reconcile: Task<Void, Never>?
    var onSnapshot: ((Data, Bool) -> Void)?
    var onContact: ((UITouch.TouchType) -> Void)?
    var onCommitted: ((Int) -> Void)?
    var additionalStrokes: (() -> [LiveInkStroke])?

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
        committedDrawing = PKDrawing()
        nativeRevision = nil
        lastSent = nil
        lastWasPreview = false
        lastPreview = -.infinity
    }

    func restore(_ drawing: PKDrawing, strokes: [LiveInkStroke], nativeRevision: UUID? = nil) {
        reset()
        canvas.drawing = drawing
        canvas.undoManager?.removeAllActions()
        committedDrawing = drawing
        self.nativeRevision = nativeRevision
        committed = strokes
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

    /// A Mac vector can arrive during a Pencil drag. Echo the previous committed
    /// PencilKit drawing and keep its active recognizer and pending commit intact.
    func synchronizeMacVector() {
        let vectors = additionalStrokes?() ?? []
        onCommitted?(committedDrawing.strokes.count + vectors.count)
        send(committed, vectors: vectors, isPreview: false)
    }

    var hasUnfinishedGesture: Bool {
        let state = canvas.drawingGestureRecognizer.state
        return reconcile != nil || state == .began || state == .changed
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        let state = canvas.drawingGestureRecognizer.state
        guard canvas.isUserInteractionEnabled, state != .began, state != .changed else { return }
        if previewTool != nil, canvas.drawing.strokes.count == previewBaseCount { return }
        scheduleCommit()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard canvas.isUserInteractionEnabled else { return }
        scheduleCommit()
    }

    func previewVectors(_ transient: [LiveInkStroke]) {
        guard canvas.isUserInteractionEnabled else { return }
        send(committed, vectors: (additionalStrokes?() ?? []) + transient, isPreview: true)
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
        let vectors = additionalStrokes?() ?? []
        let limit = max(0, LiveInk.maximumStrokes - vectors.count)
        if drawing.strokes.count > limit {
            drawing = PKDrawing(strokes: Array(drawing.strokes.prefix(limit)))
            canvas.drawing = drawing
        }
        if committedDrawing != drawing {
            committedDrawing = drawing
            nativeRevision = drawing.strokes.isEmpty ? nil : UUID()
            committed = CanvasInk.committed(drawing, in: canvas.bounds.size)
        }
        onCommitted?(drawing.strokes.count + vectors.count)
        send(committed, vectors: vectors, isPreview: false)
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
            guard let ink = canvas.tool as? PKInkingTool,
                  committed.count + (additionalStrokes?().count ?? 0) < LiveInk.maximumStrokes else { return }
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
                                   color: CanvasInk.color(tool.color), nib: tool.inkType == .marker ? .marker : nil)
        send(committed + [stroke], vectors: additionalStrokes?() ?? [], isPreview: true)
    }

    private func send(_ strokes: [LiveInkStroke], vectors: [LiveInkStroke], isPreview: Bool) {
        let revision = isPreview ? nil : nativeRevision
        guard LiveInk(strokes: strokes + vectors, nativeRevision: revision) != lastSent || isPreview != lastWasPreview,
              let snapshot = Self.fittedSnapshot(strokes, vectors: vectors, isPreview: isPreview, nativeRevision: revision) else { return }
        let ink = LiveInk(strokes: snapshot.strokes + vectors, nativeRevision: revision)
        guard ink != lastSent || isPreview != lastWasPreview else { return }
        if !isPreview { committed = snapshot.strokes }
        lastSent = ink
        lastWasPreview = isPreview
        onSnapshot?(snapshot.bytes, isPreview)
    }

    /// A restore must fit the same committed update as a pen edit before replacing the user's board.
    static func fittedSnapshot(_ strokes: [LiveInkStroke], vectors: [LiveInkStroke], isPreview: Bool, nativeRevision: UUID? = nil)
        -> (strokes: [LiveInkStroke], bytes: Data)? {
        guard vectors.count <= LiveInk.maximumStrokes, strokes.count <= LiveInk.maximumStrokes - vectors.count else { return nil }
        var sampled = strokes
        while true {
            let ink = LiveInk(strokes: sampled + vectors, nativeRevision: nativeRevision)
            if let bytes = try? LiveDisplayInkUpdate.encode(ink, isPreview: isPreview) {
                return (sampled, bytes)
            }
            // Preserve every object and both endpoints when detail must fit alongside stored vectors.
            guard sampled.contains(where: { $0.points.count > 2 }) else { return nil }
            sampled = sampled.map { stroke in
                guard stroke.points.count > 2, let end = stroke.points.last else { return stroke }
                var points = stride(from: 0, to: stroke.points.count - 1, by: 2).map { stroke.points[$0] }
                points.append(end)
                return LiveInkStroke(points: points, width: stroke.width, color: stroke.color,
                                     shape: stroke.shape, macID: stroke.macID, nib: stroke.nib)
            }
        }
    }
}
