import PencilKit
import UIKit

/// Run offscreen with the production iPad sources on Mac Catalyst, as in InkPaletteChecks.
@main @MainActor
private enum LaserCanvasChecks {
    private final class Contact: UITouch {
        let input: UITouch.TouchType
        var point: CGPoint
        init(_ type: UITouch.TouchType, _ point: CGPoint) { input = type; self.point = point; super.init() }
        override var type: UITouch.TouchType { input }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    static func main() throws {
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 760)
        let studio = controller.studio!, epoch = UUID()
        let display = LiveDisplayDescriptor(id: UUID(), documentID: UUID(), name: "Test display", width: 1600, height: 1000, rotation: 0)
        try controller.receiveControl(LiveDisplayControl.catalog([display]).encode())
        try controller.receiveControl(LiveDisplayControl.activate(display: display.id, epoch: epoch, ink: LiveInk(strokes: [])).encode())
        // A synthetic display supplies the board without capturing or streaming desktop pixels.
        studio.canvas.isUserInteractionEnabled = true
        controller.view.layoutIfNeeded()
        let trackpad = studio.feature(StudioTrackpad.self)!
        let always = trackpad.gesturesWhileDrawing
        defer { trackpad.gesturesWhileDrawing = always }
        trackpad.gesturesWhileDrawing = true
        let grant = try JSONEncoder().encode(TrackpadGrant(id: UUID(), app: "Fixture"))
        precondition(trackpad.receive(LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: true, payload: grant)))
        let recognizer = studio.canvas.superview!.gestureRecognizers!.compactMap { $0 as? StudioTrackpadRecognizer }.first!
        precondition(recognizer.isEnabled)
        studio.select(.laser)
        let touch = studio.touchView
        precondition(touch.bounds.size == CGSize(width: 1024, height: 640) && touch.isUserInteractionEnabled)
        precondition(!studio.canvas.drawingGestureRecognizer.isEnabled && !recognizer.isEnabled)
        precondition(studio.toolbar.button(for: .laser)?.accessibilityLabel == "Laser pointer")

        let line = LiveInkStroke(points: [.init(x: 0.1, y: 0.8), .init(x: 0.9, y: 0.8)], width: 0.02,
                                 color: [0, 0.3, 1, 1], shape: .line)
        studio.restoreVectors([line])
        let history = studio.feature(StudioEditHistory.self)!
        precondition(history.receive(.init(kind: "studio.historyStatus", epoch: epoch,
                                           historyStatus: .init(undoCount: 1, redoCount: 1))))
        let capture = studio.feature(StudioCapture.self)!
        let desktop = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 25)).image { output in
            UIColor.darkGray.setFill()
            output.fill(CGRect(x: 0, y: 0, width: 40, height: 25))
        }.cgImage!
        func png(_ background: CGImage?) -> Data {
            capture.renderPNG(in: touch.bounds, desktop: background, scale: 0.25)
        }
        let paper = png(nil), picture = png(desktop)
        let pencil = Contact(.pencil, CGPoint(x: 256, y: 192)), finger = Contact(.direct, CGPoint(x: 768, y: 384))
        touch.touchesBegan([pencil], with: nil)
        precondition(touch.laserPoint == LiveInkPoint(x: 0.25, y: 0.3))
        touch.touchesBegan([finger], with: nil)
        touch.touchesEnded([finger], with: nil)
        precondition(touch.laserPoint == LiveInkPoint(x: 0.25, y: 0.3), "Another finger ended the primary pointing contact")
        pencil.point = finger.point
        touch.touchesMoved([pencil], with: nil)
        precondition(touch.laserPoint == LiveInkPoint(x: 0.75, y: 0.6))
        precondition(png(nil) == paper && png(desktop) == picture, "A held dot leaked into a screenshot")
        let library = studio.feature(StudioDrawingLibrary.self)!
        let saved = try library.snapshot(on: LibraryDisplayTarget(display: display.id, epoch: epoch))
        precondition(saved.vectors == [line] && saved.drawing.strokes.isEmpty && history.canUndo && history.canRedo)
        touch.touchesCancelled([pencil], with: nil)
        precondition(touch.laserPoint == nil)
        studio.visible = false
        touch.touchesBegan([finger], with: nil)
        precondition(touch.laserPoint == LiveInkPoint(x: 0.75, y: 0.6))
        studio.select(.pen)
        precondition(touch.laserPoint == nil)
        studio.select(.laser)
        touch.touchesMoved([finger], with: nil)
        precondition(touch.laserPoint == nil, "An old contact resumed after switching tools")
        touch.touchesBegan([pencil], with: nil)
        touch.touchesEnded([finger], with: nil)
        precondition(touch.laserPoint != nil, "A retired finger prevented or ended the new Pencil contact")
        touch.touchesEnded([pencil], with: nil)
        precondition(touch.laserPoint == nil)
        studio.visible = true
        try checkTransmission(studio, epoch: epoch)
        touch.touchesBegan([pencil], with: nil)
        try controller.receiveControl(LiveDisplayControl.suspended.encode())
        precondition(touch.laserPoint == nil && controller.activeDisplayEpoch == nil)
        touch.touchesMoved([pencil], with: nil)
        precondition(touch.laserPoint == nil)
        print("PASS UIKit finger/Pencil contact, hover exclusion, parked cursor gestures, normalized controls and heartbeat, cancel and lift, PNG, saved drawing and undo")
    }

    private static func checkTransmission(_ studio: LiveStudioPad, epoch: UUID) throws {
        var samples = [(LiveLaserUpdate, Bool)]()
        let laser = StudioLaser(studio: studio) { bytes, preview in
            let command = LiveStudioCommand.read(bytes, epoch: epoch)!
            precondition(command.kind == "studio.laser" && command.stroke == nil && command.historyAction == nil)
            samples.append((command.laser!, preview))
        }
        let p = CGPoint(x: 256, y: 192), q = CGPoint(x: 768, y: 384)
        laser.track(.regionEntered, at: p, type: .pencil)
        laser.track(.regionMoved, at: q, type: .pencil)
        laser.track(.began, at: p, type: .indirectPointer)
        precondition(samples.isEmpty)
        laser.track(.began, at: p, type: .direct)
        laser.track(.moved, at: q, type: .direct)
        let deadline = Date(timeIntervalSinceNow: 2)
        while samples.count < 3, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        precondition(samples.count >= 3 && samples[0].0.phase == .begin && !samples[0].1)
        precondition(samples[0].0.point == LiveInkPoint(x: 0.25, y: 0.3))
        precondition(samples.dropFirst().allSatisfy { $0.0.phase == .move && $0.0.point == LiveInkPoint(x: 0.75, y: 0.6) && $0.1 })
        laser.track(.moved, at: CGPoint(x: -10, y: 20), type: .direct)
        precondition(samples.last?.0.phase == .end && samples.last?.1 == false)
        laser.track(.moved, at: q, type: .direct)
        precondition(samples.last?.0.phase == .begin && samples.last?.1 == false)
        laser.track(.ended, at: q, type: .direct)
        precondition(samples.last?.0.phase == .end && samples.last?.0.point == nil && samples.last?.1 == false)
        let count = samples.count
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        precondition(samples.count == count && samples.map { $0.0.sequence } == (1...count).map(UInt64.init))
    }
}
