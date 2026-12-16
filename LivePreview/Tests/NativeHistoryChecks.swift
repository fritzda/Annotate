import PencilKit
import UIKit

/// Runs with the iPad sources on Mac Catalyst, without a device or a sharing session.
@main @MainActor
private enum NativeHistoryChecks {
    static func main() throws {
        let archive = NativeInkArchive()
        let document = UUID(), other = UUID()
        let size = CGSize(width: 1024, height: 768)
        let transform = CGAffineTransform(translationX: 5, y: 9)
        var marks = [PKStroke](), revisions = [UUID](), originals = [PKDrawing]()
        var board = PKDrawing()
        for index in 0..<240 {
            var points = [PKStrokePoint]()
            for part in 0..<5 {
                let location = CGPoint(x: CGFloat(index + part), y: CGFloat(40 + part))
                let diameter = CGSize(width: CGFloat(2 + part), height: CGFloat(8 - part))
                points.append(PKStrokePoint(location: location, timeOffset: Double(part) / 120, size: diameter,
                                            opacity: 0.41, force: 0.82, azimuth: 0.4, altitude: 0.7))
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(index)))
            marks.append(PKStroke(ink: PKInk(.marker, color: .magenta), path: path, transform: transform, randomSeed: UInt32(index)))
            revisions.append(UUID())
            board.append(PKDrawing(strokes: [marks[index]]))
            originals.append(board)
            precondition(!archive.remember(board, document: document, revision: revisions[index], size: size))
        }
        for (i, revision) in revisions.enumerated() {
            let restored = archive.drawing(document: document, revision: revision, size: size)!
            precondition(restored == originals[i])
            precondition(restored.strokes.last!.transform == transform && restored.strokes.last!.ink.inkType == .marker)
            precondition(archive.drawing(document: other, revision: revision, size: size) == nil)
        }
        precondition(archive.bytes < 3 * 1024 * 1024)
        let cropped = PKDrawing(strokes: [marks[4], marks[105]])
        let surface = LiveCanvasSurface()
        let row = LiveDisplayDescriptor(id: UUID(), documentID: document, name: "Authorized fixture", width: 1024, height: 768, rotation: 0)
        surface.reset()
        _ = surface.configure(for: row)
        surface.showFrozenDrawing()
        surface.canvas.drawing = cropped
        precondition(surface.video == nil && surface.canvas.superview?.isHidden == false && surface.canvas.drawing == cropped)
        surface.reset()
        precondition(surface.video == nil && surface.canvas.superview?.isHidden == true && surface.canvas.drawing.strokes.isEmpty)
        let erased = UUID()
        precondition(!archive.remember(cropped, document: document, revision: erased, size: size))
        precondition(archive.drawing(document: document, revision: erased, size: size) == cropped)
        let full = archive.drawing(document: document, revision: revisions.last!, size: size)!
        precondition(full.strokes.count == 240 && full.strokes[105].randomSeed == 105)
        let doubled = CGSize(width: size.width * 2, height: size.height * 2)
        let scaled = archive.drawing(document: document, revision: erased, size: doubled)!
        precondition(scaled.bounds == cropped.transformed(using: CGAffineTransform(scaleX: 2, y: 2)).bounds)
        let limited = NativeInkArchive(maxVersions: 2, maxBytes: 4 * 1024 * 1024)
        for i in 0..<3 {
            let didEvict = limited.remember(cropped, document: document, revision: revisions[i], size: size)
            precondition(didEvict == (i == 2))
        }
        precondition(limited.revisions(for: document) == Array(revisions[1...2]))
        limited.keep([])
        precondition(limited.bytes == 0)
        try checkSlideCanvas(drawing: cropped)
        print("PASS 240 exact PencilKit revisions, marker shape, pressure, erasure, document scoping, resize and bounded shared storage (\(archive.bytes) bytes)")
    }

    private static func checkSlideCanvas(drawing: PKDrawing) throws {
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!, epoch = UUID()
        let screen = LiveDisplayDescriptor(id: UUID(), documentID: UUID(), name: "Projector", width: 1024, height: 768, rotation: 0)
        let line = LiveInkStroke(points: [.init(x: 0.1, y: 0.2), .init(x: 0.9, y: 0.8)],
                                 width: 0.02, color: [0, 0, 1, 1], shape: .line, macID: UUID())
        try controller.receiveControl(LiveDisplayControl.catalog([screen]).encode())
        try controller.receiveControl(LiveDisplayControl.activate(display: screen.id, epoch: epoch, ink: .init(strokes: [line])).encode())
        studio.surface.showFrozenDrawing()
        studio.canvas.isUserInteractionEnabled = true
        studio.select(.line)
        let history = studio.feature(StudioEditHistory.self)!
        let capture = studio.feature(StudioCapture.self)!
        func pixels() -> Data { capture.renderPNG(in: studio.canvas.bounds, desktop: nil, scale: 0.25) }
        let blank = pixels()
        studio.input.restore(drawing, strokes: CanvasInk.committed(drawing, in: studio.canvas.bounds.size), nativeRevision: UUID())
        studio.restoreVectors([line])
        studio.input.synchronize()
        precondition(pixels() != blank)
        precondition(history.receive(.init(kind: "studio.historyStatus", epoch: epoch, historyStatus: .init(undoCount: 2, redoCount: 0))))
        history.undo()
        history.undo()
        precondition(history.hasPendingActions && history.isReplaying)
        try controller.receiveControl(LiveDisplayControl.resetInk(epoch: UUID(), requestID: UUID()).encode())
        precondition(history.hasPendingActions && studio.vectors == [line] && studio.canvas.drawing == drawing)
        try controller.receiveControl(LiveDisplayControl.resetInk(epoch: epoch, requestID: UUID()).encode())
        precondition(controller.activeDisplayID == screen.id && controller.activeDisplayEpoch == epoch && studio.tool == .line)
        precondition(studio.canvas.isUserInteractionEnabled && studio.canvas.superview?.isHidden == false)
        precondition(pixels() == blank && studio.canvas.drawing.strokes.isEmpty && studio.input.committed.isEmpty)
        precondition(studio.input.nativeRevision == nil && studio.vectors.isEmpty && !history.hasPendingActions && !history.canUndo)
        precondition(!history.receive(.init(kind: "studio.historyResult", epoch: epoch, historyStatus: .init(undoCount: 1, redoCount: 1),
                                             historyDrawing: .init(strokes: [line]), requestID: UUID())))

        // A Pencil or a shape that is still down when a slide changes may deliver its lift afterward.
        studio.touchView.changed?(.began, CGPoint(x: 200, y: 300), .pencil)
        studio.touchView.changed?(.moved, CGPoint(x: 320, y: 310), .pencil)
        precondition(studio.draft != nil)
        try controller.receiveControl(LiveDisplayControl.resetInk(epoch: epoch, requestID: UUID()).encode())
        studio.touchView.changed?(.ended, CGPoint(x: 450, y: 360), .pencil)
        precondition(studio.draft == nil && studio.vectors.isEmpty && pixels() == blank)
        try checkPendingNavigation(studio, controller: controller, epoch: epoch, line: line)
        print("PASS native PencilKit, Mac vectors, shape lift, pending undo and pixels across successive slides")
    }

    private static func checkPendingNavigation(_ studio: LiveStudioPad, controller: LiveCanvasController,
                                               epoch: UUID, line: LiveInkStroke) throws {
        try controller.receiveControl(JSONEncoder().encode(LiveVideoControl(kind: .state, epoch: epoch, mode: .live)))
        let slides = studio.feature(StudioPresentation.self)!, grant = UUID()
        slides.toolbarButtons()[0].sendActions(for: .touchUpInside)
        let access = try JSONEncoder().encode(SlideAccessReply(status: .ready, grant: grant, inkFence: true))
        try controller.receiveControl(JSONEncoder().encode(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: access)))
        func button(_ identifier: String, in view: UIView) -> UIButton? {
            if view.accessibilityIdentifier == identifier { return view as? UIButton }
            return view.subviews.lazy.compactMap { button(identifier, in: $0) }.first
        }
        let next = button("studio.nextSlide", in: controller.canvasColumn)!
        studio.restoreVectors([line])
        studio.touchView.changed?(.began, CGPoint(x: 100, y: 80), .pencil)
        precondition(studio.draft != nil && next.isEnabled)
        next.sendActions(for: .touchUpInside)
        precondition(studio.draft == nil && studio.vectors == [line] && !studio.touchView.isUserInteractionEnabled)
        studio.select(.pen)
        precondition(studio.slideInkHeld && !studio.canvas.drawingGestureRecognizer.isEnabled)
        // The Mac's new slide could already be visible here. A fresh Pencil contact cannot
        // start until the reset and the matching navigation receipt arrive, in that order.
        try controller.receiveControl(LiveDisplayControl.resetInk(epoch: epoch, requestID: UUID()).encode())
        precondition(studio.vectors.isEmpty && !studio.canvas.drawingGestureRecognizer.isEnabled)
        let answer = try JSONEncoder().encode(SlideInkSettlement(grant: grant, sequence: 1))
        let receipt = try JSONEncoder().encode(LiveStudioCommand(kind: "studio.slideInkSettled", epoch: epoch, payload: answer))
        try controller.receiveControl(receipt)
        precondition(!studio.slideInkHeld && studio.canvas.drawingGestureRecognizer.isEnabled)
        studio.replaceVectors([line])
        try controller.receiveControl(receipt)
        precondition(studio.vectors == [line] && studio.tool == .pen)
        let question = try JSONSerialization.data(withJSONObject: ["status": "ready", "grant": grant.uuidString,
                                                                    "inkQuestion": 1, "choiceFence": true])
        try controller.receiveControl(JSONEncoder().encode(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: question)))
        button("studio.clearSlideMarks", in: controller.canvasColumn)!.sendActions(for: .touchUpInside)
        precondition(studio.slideInkHeld && !studio.canvas.drawingGestureRecognizer.isEnabled)
        studio.select(.line)
        studio.touchView.changed?(.began, CGPoint(x: 15, y: 25), .pencil)
        studio.touchView.changed?(.ended, CGPoint(x: 110, y: 220), .pencil)
        precondition(studio.vectors == [line] && studio.draft == nil, "A new shape started while Clear was on the wire.")
        try controller.receiveControl(LiveDisplayControl.resetInk(epoch: epoch, requestID: UUID()).encode())
        try controller.receiveControl(receipt)
        precondition(studio.slideInkHeld && studio.vectors.isEmpty, "A repeated arrow receipt released a pending Clear.")
        print("PASS Pencil and shape input remain fenced through a delayed slide reset and reopen at the matched settlement")
    }
}
