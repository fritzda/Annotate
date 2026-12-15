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
        let inks = studio.feature(StudioInkPalettes.self)!
        let buttons = inks.toolbarButtons()
        let previousSlot = buttons.firstIndex { $0.isSelected }!, previousColor = inks.swatch(1)
        defer {
            buttons[1].sendActions(for: .touchUpInside)
            inks.setSelectedColor(previousColor)
            buttons[previousSlot].sendActions(for: .touchUpInside)
        }
        precondition(studio.toolbar.button(for: .laser)?.accessibilityCustomActions?.contains { $0.name == "Choose laser color" } == true)
        buttons[1].sendActions(for: .touchUpInside)
        inks.setSelectedColor(UIColor(red: 0x13 / 255, green: 0x36 / 255, blue: 0xA4 / 255, alpha: 1))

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
        precondition(touch.laserDot?.point == LiveInkPoint(x: 0.25, y: 0.3))
        precondition(centerPixel(of: touch, at: pencil.point) == [0x13, 0x36, 0xA4, 255], "The iPad dot lost its custom palette color")
        inks.setSelectedColor(.white)
        precondition(centerPixel(of: touch, at: pencil.point) == [255, 255, 255, 255], "A held dot must follow the active swatch")
        touch.touchesBegan([finger], with: nil)
        touch.touchesEnded([finger], with: nil)
        precondition(touch.laserDot?.point == LiveInkPoint(x: 0.25, y: 0.3), "Another finger ended the primary pointing contact")
        pencil.point = finger.point
        touch.touchesMoved([pencil], with: nil)
        precondition(touch.laserDot?.point == LiveInkPoint(x: 0.75, y: 0.6))
        precondition(png(nil) == paper && png(desktop) == picture, "A held dot leaked into a screenshot")
        let library = studio.feature(StudioDrawingLibrary.self)!
        let saved = try library.snapshot(on: LibraryDisplayTarget(display: display.id, epoch: epoch))
        precondition(saved.vectors == [line] && saved.drawing.strokes.isEmpty && history.canUndo && history.canRedo)
        touch.touchesCancelled([pencil], with: nil)
        precondition(touch.laserDot?.point == nil)
        studio.visible = false
        touch.touchesBegan([finger], with: nil)
        precondition(touch.laserDot?.point == LiveInkPoint(x: 0.75, y: 0.6))
        studio.select(.pen)
        precondition(touch.laserDot?.point == nil)
        precondition(CanvasInk.color((studio.canvas.tool as! PKInkingTool).color).prefix(3) == [1, 1, 1])
        studio.select(.laser)
        touch.touchesMoved([finger], with: nil)
        precondition(touch.laserDot?.point == nil, "An old contact resumed after switching tools")
        touch.touchesBegan([pencil], with: nil)
        touch.touchesEnded([finger], with: nil)
        precondition(touch.laserDot?.point != nil, "A retired finger prevented or ended the new Pencil contact")
        touch.touchesEnded([pencil], with: nil)
        precondition(touch.laserDot?.point == nil)
        studio.visible = true
        try checkTransmission(studio, epoch: epoch)
        touch.touchesBegan([pencil], with: nil)
        try controller.receiveControl(LiveDisplayControl.suspended.encode())
        precondition(touch.laserDot?.point == nil && controller.activeDisplayEpoch == nil)
        touch.touchesMoved([pencil], with: nil)
        precondition(touch.laserDot?.point == nil)
        print("PASS UIKit Laser palette pixels, finger/Pencil contact, hover exclusion, color controls and heartbeat, cancel and lift, PNG, saved drawing and undo")
    }

    private static func centerPixel(of view: UIView, at center: CGPoint) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { storage in
            let cg = CGContext(data: storage.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            cg.translateBy(x: -center.x, y: -center.y)
            UIGraphicsPushContext(cg)
            view.draw(view.bounds)
            UIGraphicsPopContext()
        }
        return pixel
    }

    private static func checkTransmission(_ studio: LiveStudioPad, epoch: UUID) throws {
        var samples = [(LiveLaserUpdate, Bool)]()
        var colors: [Int?] = []
        let laser = StudioLaser(studio: studio) { bytes, preview in
            let command = LiveStudioCommand.read(bytes, epoch: epoch)!
            precondition(command.kind == "studio.laser" && command.stroke == nil && command.historyAction == nil)
            samples.append((command.laser!, preview))
            let object = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            colors.append((object["laser"] as! [String: Any])["rgb"] as? Int)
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
        precondition(colors.allSatisfy { $0 == 0xFFFFFF }, "Touch-down, motion, and the stationary heartbeat must carry the palette color")
        precondition(samples[0].0.point == LiveInkPoint(x: 0.25, y: 0.3))
        precondition(samples.dropFirst().allSatisfy { $0.0.phase == .move && $0.0.point == LiveInkPoint(x: 0.75, y: 0.6) && $0.1 })
        studio.feature(StudioInkPalettes.self)!.setSelectedColor(.black)
        laser.refresh()
        let recolorDeadline = Date(timeIntervalSinceNow: 2)
        while colors.last != .some(0), Date() < recolorDeadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        precondition(colors.last == .some(0) && samples.last?.0.point == LiveInkPoint(x: 0.75, y: 0.6) && samples.last?.1 == true)
        laser.track(.moved, at: CGPoint(x: -10, y: 20), type: .direct)
        precondition(samples.last?.0.phase == .end && samples.last?.1 == false)
        laser.track(.moved, at: q, type: .direct)
        precondition(samples.last?.0.phase == .begin && samples.last?.1 == false)
        laser.track(.ended, at: q, type: .direct)
        precondition(samples.last?.0.phase == .end && samples.last?.0.point == nil && samples.last?.1 == false)
        precondition(colors.last == .some(nil), "Touch-up must omit color and position")
        let count = samples.count
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        precondition(samples.count == count && samples.map { $0.0.sequence } == (1...count).map(UInt64.init))
    }
}
