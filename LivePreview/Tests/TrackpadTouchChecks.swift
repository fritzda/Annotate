import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A live display and an in-memory control channel for the production StudioTrackpad.
@MainActor
final class LiveStudioPad {
    final class Controller {
        var activeDisplayEpoch: UUID? = UUID()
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
    func refresh() { refreshFeature?() }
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
        studio.refreshFeature = { [weak feature] in feature?.refresh() }
        feature.refresh()
        studio.tool = .cursor
        feature.refresh()
        feature.refresh()
        let recognizer = studio.board.gestureRecognizers!.compactMap { $0 as? StudioTrackpadRecognizer }.first!
        precondition(studio.controls.map(\.kind) == ["studio.trackpadRequest"] && !recognizer.isEnabled)
        let epoch = studio.controller.activeDisplayEpoch!, encoder = JSONEncoder()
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
        let revoked = LiveStudioCommand(kind: "studio.trackpadGrant", epoch: epoch, flag: false)
        precondition(feature.receive(revoked) && !recognizer.isEnabled)
        precondition(studio.controls.filter { $0.kind == "studio.trackpadRequest" }.count == 1)
        print("PASS cursor requests local approval once, reports permission status, preserves grants in flight, and sends UIKit move and scroll controls")
    }
}
