import AppKit
import Network

@main
struct HostDisplayChecks {
    static func main() throws {
        let first = display(id: 1)
        let second = display(id: 2)
        var session = HostDisplaySession()
        let a = session.authorize(first)
        precondition(session.select(a))
        let firstEpoch = session.epoch
        precondition(!session.acceptsInk(epoch: firstEpoch))
        precondition(session.acknowledge(display: a, epoch: firstEpoch))
        precondition(!session.videoFrozen)
        session.rotateEpoch()
        precondition(!session.acknowledge(display: a, epoch: firstEpoch, wantsFrozen: true) && !session.videoFrozen)
        precondition(session.acknowledge(display: a, epoch: session.epoch, wantsFrozen: true) && session.videoFrozen)
        session.rotateEpoch()
        precondition(session.acknowledge(display: a, epoch: session.epoch) && session.videoFrozen)
        let packet = try LiveDisplayControl.acknowledge(display: a, epoch: session.epoch, wantsFrozen: true).encode()
        guard case let .acknowledge(acknowledgedDisplay, epoch, held, supportsInkReset) = try LiveDisplayControl.decode(packet) else {
            preconditionFailure("Lost frozen display acknowledgement")
        }
        precondition(acknowledgedDisplay == a && epoch == session.epoch && held && !supportsInkReset)
        precondition(!HostDisplaySession().videoFrozen)
        let drawing = LiveInk(strokes: [.init(points: [.init(x: 0.5, y: 0.5)], width: 0.01, color: [1, 0, 0, 1])])
        session.replaceActiveDrawing(drawing)
        precondition(session.catalog.count == 1 && !session.select(UUID()))

        let b = session.authorize(second)
        precondition(session.select(b) && session.epoch != firstEpoch)
        precondition(!session.acceptsInk(epoch: firstEpoch))
        precondition(!session.acknowledge(display: a, epoch: firstEpoch))
        precondition(session.active?.drawing.strokes.isEmpty == true)
        precondition(session.select(a) && session.active?.drawing.strokes.count == 1)
        precondition(session.catalog.map(\.id) == [a, b])
        let fenced = session.epoch
        _ = session.reconcile(attached: [second])
        precondition(session.active == nil && session.epoch == fenced && !session.acceptsInk(epoch: fenced))
        precondition(!session.select(a) && session.catalog.map(\.id) == [b])
        precondition(session.select(b))

        let replacement = session.authorize(first)
        precondition(replacement != a && session.select(replacement))
        precondition(session.active?.drawing.strokes.isEmpty == true)
        session.restrict(to: replacement)
        precondition(!session.select(b) && session.catalog.map(\.id) == [replacement])
        session.replaceActiveDrawing(drawing)
        let originalDocument = session.active?.descriptor.documentID
        let altered = display(id: 1, rotation: 90)
        _ = session.reconcile(attached: [altered, second])
        precondition(session.active == nil && session.catalog.isEmpty)
        let reapproved = session.authorize(altered)
        precondition(reapproved != replacement && session.select(reapproved))
        precondition(session.active?.descriptor.documentID == originalDocument && session.active?.drawing.strokes.count == 1)
        _ = session.authorize(second)
        precondition(session.select(b))
        session.replaceActiveDrawing(drawing)
        session.restrict(to: b)
        session.clearAuthorizedDrawings()
        precondition(session.active?.drawing.strokes.isEmpty == true)
        _ = session.authorize(altered)
        precondition(session.select(reapproved) && session.active?.drawing.strokes.count == 1)
        session.clearAuthorizedDrawings()
        precondition(session.active?.drawing.strokes.isEmpty == true)

        let invitation = ProbeInvitation(destination: .bonjour(UUID()), port: 32002,
                                         pin: Data(repeating: 1, count: 32), token: Data(repeating: 2, count: 32))
        let routeRecord = try LiveRouteHandoff.encode(invitation)
        let decoded = try LiveRouteHandoff.decode(routeRecord)
        precondition(decoded?.text == invitation.text)
        let unrelated = try LiveRouteHandoff.decode(Data(#"{"kind":"studio.scene"}"#.utf8))
        precondition(unrelated == nil)
        do {
            _ = try LiveRouteHandoff.decode(Data(#"{"kind":"route.invitation","invitation":"broken"}"#.utf8))
            preconditionFailure("Accepted a malformed handoff")
        } catch { }
        print("Host display grants, epoch fencing, drawing restoration and route handoff passed.")
    }

    private static func display(id: UInt32, rotation: Double = 0) -> HostDisplayGrant {
        let frame = CGRect(x: Int(id) * 800, y: 0, width: 800, height: 600)
        return HostDisplayGrant(id: id, uuid: String(id), name: "Display", mode: 1, frame: frame,
                                quartzBounds: frame, pixels: frame.size, backingScale: 1, rotation: rotation)
    }
}
