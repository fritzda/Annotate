import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A live display and an in-memory control channel for the production StudioTrackpad.
@MainActor
final class LiveStudioPad {
    final class Controller {
        var activeDisplayEpoch: UUID? = UUID()
        var playback = LiveVideoPlayback()
        var cursorVideoStatus: String? { playback.cursorVideoStatus }
        var status: String?
        func showCursorStatus(_ message: String?) { status = message }
    }

    let controller = Controller()
    let board = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    let canvas = PKCanvasView()
    var ready = true
    var showsDesktop = true
    var tool = LiveStudioTool.pen
    var controls = [LiveStudioCommand]()
    var refreshFeature: (() -> Void)?

    init() { canvas.frame = board.bounds; board.addSubview(canvas) }
    func refresh() {
        canvas.drawingGestureRecognizer.isEnabled = ready && tool.isPencilKit
        refreshFeature?()
    }
    func send(_ kind: String, payload: Data? = nil) {
        controls.append(LiveStudioCommand(kind: "studio." + kind, epoch: controller.activeDisplayEpoch!, payload: payload))
    }
}

@main @MainActor
private enum TrackpadTouchChecks {
    private final class Contact: UITouch {
        var point: CGPoint
        init(_ x: CGFloat, _ y: CGFloat) { point = CGPoint(x: x, y: y); super.init() }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private final class Sample: UIEvent {
        var time = 1.0
        override var timestamp: TimeInterval { time }
    }

    static func main() throws {
        let studio = LiveStudioPad(), feature = StudioTrackpad(studio: studio)
        let originalMode = feature.gesturesWhileDrawing
        feature.gesturesWhileDrawing = false
        defer { feature.gesturesWhileDrawing = originalMode }
        studio.refreshFeature = { [weak feature] in feature?.refresh() }
        feature.refresh()
        studio.tool = .cursor
        feature.refresh()
        feature.refresh()
        let recognizer = studio.board.gestureRecognizers!.compactMap { $0 as? StudioTrackpadRecognizer }.first!
        precondition(studio.controls.map(\.kind) == ["studio.trackpadRequest"] && !recognizer.isEnabled)
        precondition(studio.controller.status?.contains(TrackpadAccessStatus.reviewMenuTitle) == false,
                     "A paired user must not be sent to the Mac menu before the Mac answers")
        let epoch = studio.controller.activeDisplayEpoch!, encoder = JSONEncoder()
        let review = try encoder.encode(TrackpadAccessStatus.awaitingApproval)
        precondition(feature.receive(.init(kind: "studio.trackpadGrant", epoch: epoch, flag: false, payload: review)))
        precondition(studio.controller.status?.contains(TrackpadAccessStatus.reviewMenuTitle) == true)
        precondition(studio.controller.status?.contains("Show Annotate Live") == true)
        let waiting = try encoder.encode(TrackpadAccessStatus.accessibility)
        precondition(feature.receive(LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch,
                                                       flag: false, payload: waiting)))
        precondition(!recognizer.isEnabled && studio.controller.status == TrackpadAccessStatus.accessibility.guidance)
        let grant = TrackpadGrant(id: UUID(), app: "Fixture")
        let approval = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: true,
                                         payload: try encoder.encode(grant))
        precondition(feature.receive(approval) && recognizer.isEnabled && feature.controlledApp == grant.app)

        let sample = Sample(), first = Contact(20, 30)
        recognizer.touchesBegan([first], with: sample)
        sample.time += 0.04
        first.point = CGPoint(x: 50, y: 40)
        recognizer.touchesMoved([first], with: sample)
        // A Mac-side checkbox and the iPad request can cross in flight.
        precondition(feature.receive(approval))
        sample.time += 0.006
        first.point = CGPoint(x: 86, y: 45)
        recognizer.touchesEnded([first], with: sample)
        recognizer.reset()

        let left = Contact(45, 80), right = Contact(85, 80)
        sample.time += 1
        recognizer.touchesBegan([left, right], with: sample)
        sample.time += 0.04
        left.point.y += 18
        right.point.y += 18
        recognizer.touchesMoved([left, right], with: sample)
        sample.time += 0.04
        left.point.x += 15
        right.point.x += 15
        left.point.y += 40
        right.point.y += 40
        recognizer.touchesEnded([left, right], with: sample)

        let commands = studio.controls.filter { $0.kind == "studio.trackpad" }
        let inputs = commands.map { TrackpadInput.read($0.payload!)! }
        precondition(inputs.map(\.action) == [.move, .move, .move, .scroll, .scroll])
        precondition(inputs.map(\.sequence) == [1, 2, 3, 4, 5] && inputs.allSatisfy { $0.grant == grant.id })
        let points = inputs.map { TrackpadInput.point($0.u, $0.v, in: studio.board.bounds)! }
        precondition(points[0] == CGPoint(x: 20, y: 30) && points[2] == first.point,
                     "A quick lift lost the final pointer position")
        precondition(points.suffix(2).allSatisfy { $0 == CGPoint(x: 65, y: 80) },
                     "The wheel left the view under the original two-finger contact")
        precondition(inputs[3].dy == 18 && inputs[4].dy == 40 && inputs[4].dx == 15)
        if let output = CommandLine.arguments.dropFirst().first {
            let exchange = [studio.controls[0], approval] + commands
            try encoder.encode(exchange.map(encoder.encode)).write(to: URL(fileURLWithPath: output))
        }
        checkHeldCursorHandoff(studio, feature: feature, recognizer: recognizer)
        studio.controller.playback.accept(.live)
        precondition(studio.controller.playback.requestToggle() == .frozen)
        feature.refresh()
        precondition(!recognizer.isEnabled && feature.controlledApp == nil && studio.ready,
                     "Frozen video kept OS input armed on a drawable canvas")
        precondition(feature.receive(approval) && !recognizer.isEnabled, "An in-flight grant armed the frozen picture")
        precondition(studio.controller.status?.contains("Resume") == true)
        studio.controller.playback.accept(.frozen)
        precondition(studio.controller.playback.requestToggle() == .live)
        studio.controller.playback.accept(.live)
        feature.refresh()
        precondition(!recognizer.isEnabled && studio.controller.status?.contains("fresh Mac picture") == true)
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 1)
        studio.controller.playback.didPresent()
        feature.refresh()
        feature.refresh()
        precondition(!recognizer.isEnabled && studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 2,
                     "A fresh picture must request local approval only once")
        let next = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: true,
                                     payload: try encoder.encode(TrackpadGrant(id: UUID(), app: "New approval")))
        precondition(feature.receive(next) && recognizer.isEnabled && feature.controlledApp == "New approval")
        let revoked = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: false)
        precondition(feature.receive(revoked) && !recognizer.isEnabled)
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 2)
        precondition(feature.receive(next))
        studio.tool = .pen
        feature.gesturesWhileDrawing = true
        precondition(recognizer.isEnabled && studio.canvas.drawingGestureRecognizer.isEnabled)
        let ink = studio.canvas.drawingGestureRecognizer
        precondition(recognizer.delegate?.gestureRecognizer?(recognizer, shouldRecognizeSimultaneouslyWith: ink) == true,
                     "Two scrolling fingers must allow a Pencil stroke to begin on the same canvas")
        precondition(recognizer.delegate?.gestureRecognizer?(recognizer, shouldRecognizeSimultaneouslyWith: UIPanGestureRecognizer()) != true)
        precondition(recognizer.allowedTouchTypes == [NSNumber(value: UITouch.TouchType.direct.rawValue)])
        let count = studio.controls.count
        recognizer.reset()
        let drawingFinger = Contact(30, 50)
        recognizer.touchesBegan([drawingFinger], with: sample)
        drawingFinger.point.x += 12
        recognizer.touchesMoved([drawingFinger], with: sample)
        precondition(studio.controls.count == count, "A single drawing finger sent Mac input")
        recognizer.reset()
        precondition(studio.controller.playback.requestToggle() == .frozen)
        feature.refresh()
        precondition(!recognizer.isEnabled && studio.tool == .pen && studio.canvas.drawingGestureRecognizer.isEnabled)
        studio.controller.playback.accept(.frozen)
        precondition(studio.controller.playback.requestToggle() == .live)
        studio.controller.playback.accept(.live)
        studio.controller.playback.didPresent()
        feature.refresh()
        feature.refresh()
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 3,
                     "Previously enabled gestures while drawing lost their opportunity to request fresh approval")
        let keptOff = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: false,
                                        payload: try encoder.encode(TrackpadAccessStatus.declined))
        precondition(feature.receive(keptOff))
        precondition(studio.controller.playback.requestToggle() == .frozen)
        feature.refresh()
        studio.controller.playback.accept(.frozen)
        precondition(studio.controller.playback.requestToggle() == .live)
        studio.controller.playback.accept(.live)
        studio.controller.playback.didPresent()
        studio.tool = .cursor
        feature.refresh()
        precondition(!recognizer.isEnabled && studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 3)
        let stopped = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: false)
        precondition(feature.receive(stopped))
        feature.cursorSelected()
        feature.refresh()
        feature.refresh()
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 4,
                     "One explicit Cursor tap must retry a stopped request even if the tool is already selected")
        precondition(feature.receive(next) && recognizer.isEnabled)
        precondition(feature.receive(.init(kind: "studio.trackpadGrant", epoch: UUID(), flag: false)) && recognizer.isEnabled,
                     "A delayed status for a previous display must not retire a fresh grant")
        feature.cursorSelected()
        feature.refresh()
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 4)
        print("PASS UIKit cursor and scroll delivery, held-drag handoff, PencilKit gesture arbitration, frozen drawing, fresh-frame approval, Keep Off and one-tap retry")
    }

    private static func checkHeldCursorHandoff(_ studio: LiveStudioPad, feature: StudioTrackpad,
                                               recognizer: StudioTrackpadRecognizer) {
        func lastAction() -> TrackpadAction? {
            studio.controls.last?.payload.flatMap(TrackpadInput.read)?.action
        }
        let requests = studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count
        let approved = feature.controlledApp
        let ink = studio.canvas.drawingGestureRecognizer
        precondition(recognizer.delegate?.gestureRecognizer?(recognizer, shouldRecognizeSimultaneouslyWith: ink) != true)
        recognizer.reset()
        recognizer.touchesBegan([Contact(60, 45)], with: Sample())
        let deadline = Date(timeIntervalSinceNow: 2)
        while lastAction() != .dragBegin, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        precondition(lastAction() == .dragBegin)
        for tool in [LiveStudioTool.pen, .marker, .rectangle] {
            studio.tool = tool
            studio.refresh()
            precondition(lastAction() == .cancel && !recognizer.isEnabled && ink.isEnabled == tool.isPencilKit)
            precondition(feature.controlledApp == approved)
        }
        studio.tool = .cursor
        studio.refresh()
        precondition(recognizer.isEnabled && !ink.isEnabled)
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == requests)
    }
}
