import Foundation
import Network

@main
enum DisplaySessionChecks {
    static func main() throws {
        let a = LiveDisplayDescriptor(id: UUID(), documentID: UUID(), name: "Projector", width: 1920, height: 1080, rotation: 0)
        let b = LiveDisplayDescriptor(id: UUID(), documentID: UUID(), name: "Projector", width: 1080, height: 1920, rotation: 90)
        let first = UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F")!
        let second = UUID(), third = UUID()
        let packet = LiveDisplayPacket.wrap(Data([0x55]), epoch: first)
        precondition(Array(packet) == Array(UInt8(0)...15) + [0x55])
        precondition(LiveDisplayPacket.unwrap(packet)?.epoch == first)
        precondition(LiveDisplayPacket.unwrap(Data(repeating: 0, count: 16)) == nil)
        let unrelated = try LiveDisplayControl.decode(Data(#"{"kind":"tool.change"}"#.utf8))
        precondition(unrelated == nil)
        let catalog = try LiveDisplayControl.catalog([a, b]).encode()
        guard case .catalog(let decoded) = try LiveDisplayControl.decode(catalog) else { fatalError("Missing catalog") }
        precondition(decoded == [a, b])
        do {
            _ = try LiveDisplayControl.catalog([a, a]).encode()
            fatalError("Duplicate display in catalog")
        } catch {}
        let activation = try LiveDisplayControl.activate(display: a.id, epoch: first, ink: .init(strokes: [])).encode()
        guard case .activate(let display, let epoch, let ink) = try LiveDisplayControl.decode(activation)
        else { fatalError("Missing activation") }
        precondition(display == a.id && epoch == first && ink.strokes.isEmpty)
        let draft = try LiveDisplayInkUpdate.encode(ink, isPreview: true)
        let committed = try LiveDisplayInkUpdate.encode(ink, isPreview: false)
        precondition(LiveDisplayInkUpdate.read(draft)?.isPreview == true)
        precondition(LiveDisplayInkUpdate.read(committed)?.isPreview == false)
        precondition(LiveDisplayInkUpdate.read(Data(#"{"strokes":[],"preview":4}"#.utf8)) == nil)

        var selection = LivePadDisplaySelection()
        selection.replaceCatalog([a, b])
        precondition(selection.activate(a.id, epoch: first) == a)
        guard case .select(let selected, let previous) = selection.request(b.id) else { fatalError("Unavailable picker") }
        precondition(selected == b.id && previous == first)
        precondition(!selection.accepts(first) && selection.request(a.id) == nil)
        precondition(selection.activate(b.id, epoch: second) == b)
        precondition(selection.accepts(second) && !selection.accepts(first))
        _ = selection.request(a.id)
        precondition(selection.activate(a.id, epoch: third) == a && !selection.accepts(first))
        selection.replaceCatalog([b])
        precondition(!selection.accepts(third))
        precondition(selection.activate(a.id, epoch: UUID()) == nil)
        precondition(selection.request(b.id) != nil)
        selection = LivePadDisplaySelection()
        precondition(selection.request(b.id) == nil && !selection.accepts(second))
        selection.replaceCatalog([b])
        selection.awaitSelection(epoch: third)
        guard case .select(let available, let standby) = selection.request(b.id)
        else { fatalError("Cannot choose another approved display when the first one was unplugged before connecting") }
        precondition(available == b.id && standby == third && !selection.accepts(third))
        checkRoutePin()
        print("Display wire, A–B–A fences, duplicate names, revocation, and pinned route handoff passed.")
    }

    static func checkRoutePin() {
        let pin = Data(repeating: 1, count: 32)
        let initial = ProbeInvitation(address: IPv4Address("192.168.0.8")!, port: 49152, pin: pin,
                                      token: Data(repeating: 2, count: 32))
        var authorization = LivePadResume(initial)
        authorization.authenticated(using: initial)
        let oldTicket = ProbeInvitation(destination: initial.destination, port: initial.port, pin: pin,
                                        token: Data(repeating: 3, count: 32))
        precondition(authorization.accept(oldTicket))
        let nearby = ProbeInvitation.Destination.bonjour(UUID())
        let wrongHost = ProbeInvitation(destination: nearby, port: 49153, pin: Data(repeating: 9, count: 32),
                                        token: Data(repeating: 4, count: 32))
        precondition(!authorization.redirect(to: wrongHost))
        let reused = ProbeInvitation(destination: nearby, port: 49153, pin: pin, token: oldTicket.token)
        precondition(!authorization.redirect(to: reused))
        let next = ProbeInvitation(destination: nearby, port: 49153, pin: pin, token: Data(repeating: 5, count: 32))
        precondition(authorization.redirect(to: next))
        precondition(authorization.ticket?.endpoint == next.endpoint)
        let deadline = authorization.pause()
        precondition(authorization.pause() == deadline)
        authorization.authenticated(using: next)
        precondition(!authorization.accept(oldTicket))
    }
}
