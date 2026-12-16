import PencilKit
import UIKit

/// Uses an unattached production controller and a synthetic display. Never opens a window or delivers system input.
@main @MainActor
private enum SlideNavigationLayoutChecks {
    private final class Contact: UITouch {
        let input: UITouch.TouchType
        let root: UIView
        var point = CGPoint.zero
        init(_ input: UITouch.TouchType, in root: UIView) {
            self.input = input
            self.root = root
            super.init()
        }
        override var type: UITouch.TouchType { input }
        override func location(in view: UIView?) -> CGPoint { root.convert(point, to: view) }
    }

    private final class ContactEvent: UIEvent {
        let contact: Contact
        init(_ input: UITouch.TouchType, in root: UIView) { contact = Contact(input, in: root); super.init() }
        override var type: UIEvent.EventType { .touches }
        override var allTouches: Set<UITouch>? { [contact] }
        func hit(at point: CGPoint) -> UIView? {
            contact.point = point
            return contact.root.hitTest(point, with: self)
        }
    }

    static func main() throws {
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let root = controller.view!, studio = controller.studio!, epoch = UUID()
        let display = LiveDisplayDescriptor(id: UUID(), documentID: UUID(), name: "Fixture display",
                                            width: 1600, height: 1000, rotation: 0)
        try controller.receiveControl(LiveDisplayControl.catalog([display]).encode())
        try controller.receiveControl(LiveDisplayControl.activate(display: display.id, epoch: epoch, ink: .init(strokes: [])).encode())
        try controller.receiveControl(JSONEncoder().encode(LiveVideoControl(kind: .state, epoch: epoch, mode: .live)))
        studio.surface.showFrozenDrawing()
        studio.canvas.isUserInteractionEnabled = true
        studio.showsDesktop = true
        let statusView = find("liveStatus", in: root) as! LiveCanvasStatusView
        let statusLabel = statusView.label
        let connection = find("liveConnection", in: root) as! UIButton
        // The synthetic display has no link. Render the connected controls without starting a transport.
        connection.setTitle("Stop", for: .normal)
        let displayAndVideo = ["liveDisplayPicker", "liveVideoToggle"].map { find($0, in: root) as! UIButton }
        for button in displayAndVideo { button.isEnabled = true }
        let originalEdge = studio.toolbarEdge
        defer { studio.setToolbarEdge(originalEdge) }
        let toggle = studio.feature(StudioPresentation.self)!.toolbarButtons()[0]
        let events = [ContactEvent(.direct, in: root), ContactEvent(.pencil, in: root)]
        let capture = studio.feature(StudioCapture.self)!
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 250)).image { output in
            UIColor(red: 0.94, green: 0.95, blue: 0.92, alpha: 1).setFill()
            output.fill(CGRect(x: 0, y: 0, width: 400, height: 250))
            let title: NSString = "Slide navigation"
            title.draw(at: CGPoint(x: 28, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 32, weight: .semibold),
                                                                    .foregroundColor: UIColor.darkGray])
        }.cgImage!
        studio.surface.backdrop.layer.contents = picture
        studio.restoreVectors([LiveInkStroke(points: [.init(x: 0.07, y: 0.55), .init(x: 0.62, y: 0.55)],
                                              width: 0.006, color: [0.14, 0.5, 0.43, 1], shape: .line)])
        func layout() {
            root.setNeedsLayout()
            root.layoutIfNeeded()
        }
        func exports() -> [Data] {
            [nil, picture].map { capture.renderPNG(in: studio.canvas.bounds, desktop: $0, scale: 0.25) }
        }
        func status(_ access: SlideAccess, grant: UUID? = nil, paired: Bool? = nil, question: UInt64? = nil) throws {
            let payload = try JSONEncoder().encode(SlideAccessReply(status: access, grant: grant, paired: paired, inkQuestion: question))
            try controller.receiveControl(JSONEncoder().encode(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: payload)))
        }

        for size in [CGSize(width: 1024, height: 768), CGSize(width: 768, height: 1024), CGSize(width: 320, height: 620)] {
            root.frame = CGRect(origin: .zero, size: size)
            let category: UIContentSizeCategory = size.width == 320 ? .accessibilityExtraExtraExtraLarge : .large
            controller.traitOverrides.preferredContentSizeCategory = category
            root.traitOverrides.preferredContentSizeCategory = category
            controller.updateTraitsIfNeeded()
            root.updateTraitsIfNeeded()
            for edge in LiveToolbarEdge.allCases {
                studio.setToolbarEdge(edge)
                studio.select(.pen)
                statusView.showCursorStatus(nil, liveStatus: display.name, displayReady: true)
                if category.isAccessibilityCategory { statusLabel.font = statusLabel.font.withSize(42) }
                layout()
                let fullSurface = studio.surface.convert(studio.surface.bounds, to: root)
                let fullBoard = studio.canvas.convert(studio.canvas.bounds, to: root)
                let pngs = exports()
                toggle.sendActions(for: .touchUpInside)
                layout()
                let strip = find("studio.slideControls", in: root)!
                let previous = find("studio.previousSlide", in: strip) as! UIButton
                let next = find("studio.nextSlide", in: strip) as! UIButton
                try status(.ready, grant: UUID())
                layout()
                precondition(previous.isEnabled && next.isEnabled)
                if size.width == 1024, edge == .top, let path = CommandLine.arguments.dropFirst().first {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let png = UIGraphicsImageRenderer(bounds: root.bounds, format: format).pngData { output in
                        root.layer.render(in: output.cgContext)
                    }
                    try png.write(to: URL(fileURLWithPath: path))
                }

                for tool in [LiveStudioTool.pen, .laser, .cursor] {
                    studio.select(tool)
                    if tool == .cursor {
                        let grant = try JSONEncoder().encode(TrackpadGrant(id: UUID(), app: "Fixture"))
                        let reply = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: true, payload: grant)
                        try controller.receiveControl(JSONEncoder().encode(reply))
                        precondition(studio.canvas.superview?.gestureRecognizers?.contains { $0 is StudioTrackpadRecognizer && $0.isEnabled } == true)
                    }
                    if tool == .cursor, category.isAccessibilityCategory {
                        // Render the connected cursor status without connecting to a real Mac.
                        let message = "Cursor · Fixture · Select a drawing tool to annotate"
                        statusView.showCursorStatus(message, liveStatus: display.name, displayReady: true)
                        layout()
                        for button in displayAndVideo {
                            precondition(!button.isHidden && button.bounds.width >= 44 && root.bounds.contains(button.convert(button.bounds, to: root)))
                        }
                        precondition(connection.currentTitle == "Stop" && !connection.isHidden)
                        precondition(studio.surface.bounds.height >= 240, "The connected status consumed the drawing viewport: \(studio.surface.bounds)")
                        precondition(root.bounds.contains(strip.convert(strip.bounds, to: root)), "The cursor status pushed the arrows offscreen")
                        precondition(statusView.isAccessibilityElement && statusView.accessibilityLabel == message && statusView.accessibilityTraits.contains(.staticText))
                        precondition(statusLabel.font.pointSize == 42 && statusView.bounds.width > 0 && statusView.bounds.width <= 145,
                                     "Expected a narrow connected status field, got \(statusView.bounds.width) pt")
                        let overflow = statusView.contentSize.height - statusView.bounds.height
                        precondition(overflow > 0 && statusView.bounds.height >= statusLabel.font.lineHeight)
                        if edge == .top {
                            print("Connected 42 pt cursor at 320 × 620 measured header \(statusView.bounds.size), surface \(studio.surface.bounds.size), scrollable text \(statusView.contentSize.height) pt")
                        }
                        statusView.setContentOffset(CGPoint(x: 0, y: overflow), animated: false)
                        precondition(abs(statusView.contentOffset.y - overflow) < 1, "The end of the status must be reachable")
                    }
                    layout()
                    checkHits(root, studio, strip, previous, next, events)
                    checkMapping(studio, in: root)
                }
                try status(.boundary, grant: UUID(), paired: true, question: 1)
                let choices = ["studio.clearSlideMarks", "studio.keepSlideMarks"].map { find($0, in: strip) as! UIButton }
                let guidance = find("studio.slideGuidance", in: strip) as! UILabel
                if category.isAccessibilityCategory {
                    guidance.font = guidance.font.withSize(40)
                    for button in choices { button.titleLabel!.font = button.titleLabel!.font.withSize(52) }
                }
                layout()
                precondition(guidance.text == "Did the slide change?" && studio.surface.bounds.height > 100)
                for button in choices {
                    let box = button.convert(button.bounds, to: root)
                    precondition(button.superview?.isHidden == false && box.width >= 44 && box.height >= 44)
                    precondition(root.bounds.contains(box) && box.minY >= studio.surface.convert(studio.surface.bounds, to: root).maxY)
                    let label = button.titleLabel!
                    let fitted = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                    precondition(label.bounds.width > 0 && label.bounds.height + 1 >= fitted.height, "Slide ink choice title is clipped")
                    for event in events { precondition(event.hit(at: CGPoint(x: box.midX, y: box.midY))?.isDescendant(of: button) == true) }
                }
                try status(.automation, paired: true)
                layout()
                guard let retry = find("studio.retrySlideControl", in: strip) as? UIButton, !retry.isHidden else {
                    preconditionFailure("The iPad needs a Retry button for a paired slideshow lookup failure")
                }
                precondition(guidance.adjustsFontForContentSizeCategory && retry.titleLabel!.adjustsFontForContentSizeCategory)
                if category.isAccessibilityCategory {
                    // Unattached Catalyst font metrics keep desktop sizes. Stress the production constraints at iPad accessibility sizes.
                    guidance.font = guidance.font.withSize(40)
                    retry.titleLabel?.font = retry.titleLabel!.font.withSize(52)
                    layout()
                }
                let retryBox = retry.convert(retry.bounds, to: root)
                precondition(retryBox.width >= 44 && retryBox.height >= 44)
                for event in events {
                    let center = CGPoint(x: retryBox.midX, y: retryBox.midY)
                    precondition(event.hit(at: center)?.isDescendant(of: retry) == true)
                }
                let fitted = guidance.sizeThatFits(CGSize(width: guidance.bounds.width, height: .greatestFiniteMagnitude))
                precondition(guidance.bounds.height + 1 >= fitted.height && guidance.bounds.width > 0, "Slide guidance is clipped")
                if category.isAccessibilityCategory {
                    let viewport = guidance.superview as! UIScrollView
                    precondition(viewport.contentSize.height + 1 >= guidance.bounds.height && viewport.contentSize.height > viewport.bounds.height)
                }
                precondition(studio.surface.bounds.height > 100, "Accessibility guidance consumed the drawing viewport")
                precondition(!previous.isEnabled && !next.isEnabled)
                checkHits(root, studio, strip, previous, next, events)
                studio.select(.pen)
                statusView.showCursorStatus(nil, liveStatus: display.name, displayReady: true)
                precondition(statusView.contentOffset == .zero)
                studio.showsDesktop = false
                studio.refresh()
                layout()
                checkHits(root, studio, strip, previous, next, events)
                precondition(exports() == pngs, "Slide navigation changed the ink or desktop PNG")
                studio.showsDesktop = true
                toggle.sendActions(for: .touchUpInside)
                layout()
                precondition(strip.isHidden || strip.superview == nil)
                precondition(studio.surface.convert(studio.surface.bounds, to: root) == fullSurface)
                precondition(studio.canvas.convert(studio.canvas.bounds, to: root) == fullBoard)
            }
        }
        print("PASS iPad slide strip isolates finger and Pencil hits and near misses in pen, laser and cursor; disabled controls, blank paper, four toolbar edges, rotation, Split View, Dynamic Type, normalized mapping, PNG and full size after closing")
    }

    private static func checkHits(_ root: UIView, _ studio: LiveStudioPad, _ strip: UIView,
                                  _ previous: UIButton, _ next: UIButton, _ events: [ContactEvent]) {
        let surface = studio.surface.convert(studio.surface.bounds, to: root)
        let bar = strip.convert(strip.bounds, to: root)
        precondition(!strip.isDescendant(of: studio.surface) && surface.maxY <= bar.minY,
                     "Slide controls at \(bar) must lie outside the drawing surface \(surface)")
        precondition(abs(surface.minX - bar.minX) < 0.5 && abs(surface.maxX - bar.maxX) < 0.5)
        var ancestor: UIView? = strip
        while let view = ancestor {
            let canvasInput = (view.gestureRecognizers ?? []).contains {
                $0 === studio.canvas.drawingGestureRecognizer || $0.delegate === studio.input ||
                    $0 is StudioTrackpadRecognizer || $0 is UIHoverGestureRecognizer
            }
            precondition(!canvasInput, "A canvas gesture recognizer also receives touches in the navigation strip")
            ancestor = view.superview
        }
        let a = previous.convert(previous.bounds, to: root), b = next.convert(next.bounds, to: root)
        precondition(a.width >= 44 && a.height >= 44 && b.width >= 44 && b.height >= 44)
        precondition(bar.insetBy(dx: 4, dy: 4).contains(a) && bar.insetBy(dx: 4, dy: 4).contains(b))
        precondition(b.minX - a.maxX >= 8, "Arrows need a gap that can absorb a missed tap")
        let misses = [CGPoint(x: a.minX - 2, y: a.midY), CGPoint(x: a.midX, y: a.minY - 2),
                      CGPoint(x: a.midX, y: a.maxY + 2), CGPoint(x: a.maxX + 2, y: a.midY),
                      CGPoint(x: (a.maxX + b.minX) / 2, y: b.midY),
                      CGPoint(x: b.minX - 2, y: b.midY), CGPoint(x: b.maxX + 2, y: b.midY),
                      CGPoint(x: b.midX, y: b.minY - 2), CGPoint(x: b.midX, y: b.maxY + 2),
                      CGPoint(x: bar.minX + 0.5, y: bar.minY + 0.5), CGPoint(x: bar.maxX - 0.5, y: bar.maxY - 0.5)]
        for event in events {
            for point in misses {
                let hit = event.hit(at: point)
                precondition(hit != nil && !hit!.isDescendant(of: studio.surface) && !(hit is UIControl),
                             "Miss at \(point) reached \(String(describing: hit))")
            }
            for (button, rect) in [(previous, a), (next, b)] {
                let hit = event.hit(at: CGPoint(x: rect.midX, y: rect.midY))
                precondition(hit != nil && !hit!.isDescendant(of: studio.surface))
                if button.isEnabled { precondition(hit!.isDescendant(of: button)) }
            }
            let center = studio.canvas.convert(CGPoint(x: 512, y: 320), to: root)
            let target = studio.tool.isPencilKit ? studio.canvas as UIView : studio.touchView
            precondition(event.hit(at: center)?.isDescendant(of: target) == true,
                         "Drawing or pointer input no longer reaches the board")
        }
    }

    private static func checkMapping(_ studio: LiveStudioPad, in root: UIView) {
        let surface = studio.surface, board = studio.canvas.convert(studio.canvas.bounds, to: surface)
        precondition(studio.canvas.bounds.size == CGSize(width: 1024, height: 640))
        var available = surface.bounds
        switch studio.toolbarEdge {
        case .top: available.origin.y += surface.toolbarInset; available.size.height -= surface.toolbarInset
        case .bottom: available.size.height -= surface.toolbarInset
        case .left: available.origin.x += surface.toolbarInset; available.size.width -= surface.toolbarInset
        case .right: available.size.width -= surface.toolbarInset
        }
        precondition(available.insetBy(dx: -0.5, dy: -0.5).contains(board))
        precondition(abs(board.width - available.width) < 0.5 || abs(board.height - available.height) < 0.5)
        precondition(abs(board.height - board.width * 0.625) < 0.5)
        let box = studio.canvas.convert(studio.canvas.bounds, to: root)
        let point = root.convert(CGPoint(x: box.minX + box.width * 0.25, y: box.minY + box.height * 0.75), to: studio.touchView)
        precondition(abs(point.x - 256) < 0.01 && abs(point.y - 480) < 0.01)
    }

    private static func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews {
            if let match = find(id, in: child) { return match }
        }
        return nil
    }
}
