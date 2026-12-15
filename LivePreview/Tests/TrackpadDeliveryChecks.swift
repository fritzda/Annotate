import AppKit
import Network

/// Send the UIKit fixture through pinned loopback links into a private, hidden NSScrollView.
@main @MainActor
private enum TrackpadDeliveryChecks {
    private final class Document: NSView {
        var pointerLocations = [CGPoint]()
        override func mouseMoved(with event: NSEvent) {
            if let point = event.cgEvent?.location { pointerLocations.append(point) }
        }
    }

    static func main() throws {
        _ = NSApplication.shared
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let trace = try JSONDecoder().decode([Data].self, from: Data(contentsOf: source))
        let controls = try exchange(trace, config: CommandLine.arguments[2])
        let announced = try JSONDecoder().decode(LiveStudioCommand.self, from: trace[1])
        let epoch = announced.epoch
        precondition(announced.kind == "studio.trackpadGrant" && announced.flag == true)
        let grant = try JSONDecoder().decode(TrackpadGrant.self, from: announced.payload!)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: bounds)
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.usesPredominantAxisScrolling = false
        let document = Document(frame: CGRect(x: 0, y: 0, width: 1200, height: 1600))
        scroll.documentView = document
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: CGPoint(x: 200, y: 500))
        scroll.reflectScrolledClipView(scroll.contentView)
        let initial = scroll.documentVisibleRect.origin
        guard let screen = NSScreen.screens.first else { fatalError("Run the native view check in a logged-in Mac session") }
        let display = CGRect(x: 0, y: screen.frame.maxY - bounds.height, width: bounds.width, height: bounds.height)
        let start = CGPoint(x: 65, y: display.minY + 80)
        var wheelPoints = [CGPoint]()
        let target = TrackpadDisplay(name: grant.app, bounds: display, hitTest: { display.contains($0) }, warp: { _ in }) { record in
            guard let event = NSEvent(cgEvent: record) else { preconditionFailure("No AppKit event") }
            switch event.type {
            case .mouseMoved: document.mouseMoved(with: event)
            case .scrollWheel:
                precondition(event.hasPreciseScrollingDeltas)
                wheelPoints.append(record.location)
                document.scrollWheel(with: event)
            default: preconditionFailure("Unexpected AppKit event")
            }
        }

        var session = TrackpadSession()
        for (index, bytes) in controls.enumerated() {
            precondition(LiveStudioCommand.read(bytes, epoch: UUID()) == nil)
            let command = LiveStudioCommand.read(bytes, epoch: epoch)!
            let input = TrackpadInput.read(command.payload!)!
            let now = Double(index) / 40
            if index == 0 {
                precondition(!session.accept(input, epoch: epoch, now: now))
                session.arm(grant.id, epoch: epoch)
            }
            let point = TrackpadInput.point(input.u, input.v, in: display)!
            precondition(session.accept(input, epoch: epoch, now: now) && target.permits(input.action, at: point))
            target.deliver(input, at: point)
            precondition(!session.accept(input, epoch: epoch, now: now))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        let result = scroll.documentVisibleRect.origin
        precondition(document.pointerLocations.first == CGPoint(x: 20, y: display.minY + 30))
        precondition(document.pointerLocations.last == CGPoint(x: 86, y: display.minY + 45))
        precondition(wheelPoints == [start, start])
        precondition(result.y == initial.y + 58 && abs(result.x - initial.x) == 15,
                     "Native scroll offset did not follow the UIKit two-finger swipe")
        print("PASS authenticated cursor request, grant and UIKit control records moved the AppKit pointer and scrolled a native document 15 × 58 points")
    }

    private static func exchange(_ trace: [Data], config: String) throws -> [Data] {
        let identity = try FixtureIdentity(config: config)
        let listener = try LiveListener(listener: FixtureTLS.listener(identity: identity.identity),
                                        address: .loopback, pin: identity.pin)
        let request = trace[0], approval = trace[1], inputs = Array(trace.dropFirst(2))
        var client: ChallengePeer?, tablet: LiveLink?, host: LiveLink?
        var responded = false, received = [Data]()
        var failure: String?
        listener.start { invitation in
            let peer = ChallengePeer.tablet(invitation, interface: .loopback) { result in
                if case .failure(let error) = result { failure = error.description }
            }
            client = LiveLink.start(peer) { link in
                tablet = link
                link.onMessage = { type, bytes in
                    precondition(type == 7 && bytes == approval)
                    inputs.forEach(link.sendControl)
                }
                link.startReading()
                link.sendControl(request)
            }
        } onReady: { link in
            host = link
            link.onMessage = { type, bytes in
                precondition(type == 7)
                if responded { received.append(bytes) }
                else {
                    precondition(bytes == request)
                    responded = true
                    link.sendControl(approval)
                }
            }
            link.startReading()
        } onError: { failure = $0 }
        defer {
            tablet?.onMessage = nil
            host?.onMessage = nil
            tablet?.stop()
            listener.stop()
            withExtendedLifetime(client) {}
        }
        let deadline = Date(timeIntervalSinceNow: 8)
        while received.count < inputs.count, failure == nil, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        guard failure == nil, responded, received == inputs else {
            throw ProbeFailure(failure ?? "Timed out waiting for ordered trackpad controls on loopback")
        }
        return received
    }
}
