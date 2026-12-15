import Darwin
import Foundation
import Network

/// Send a second loopback-only TLS invitation over the first connection. The new
/// projection must restore the committed ink before offering its first scoped frame.
@MainActor
private final class RouteTrial {
    private let identity: FixtureIdentity
    private let direct: LiveListener
    private let nearby: LiveListener
    private var challenges = [ChallengePeer]()
    private var rejectedFirstCandidate = false
    private var provenSecondCandidate = false
    private lazy var candidate = LivePadRouteCandidate { [unowned self] invitation, ready, failed in
        let attempt = ChallengePeer.tablet(invitation, interface: .loopback) { result in
            if case .failure(let error) = result { failed(error.description) }
        }
        if !rejectedFirstCandidate { failed("Unreachable candidate"); return attempt }
        return LiveLink.start(attempt, onReady: ready)
    }
    private var source: LiveLink?
    private var tablet: LiveLink?
    private var nextSource: LiveLink?
    private var nextTablet: LiveLink?
    private var initial: ProbeInvitation?
    private var offered = false
    private var savedOffer: Data?
    private var drained = false
    private var committed = false
    private var activated = false
    private let display = UUID()
    private let oldEpoch = UUID()
    private let newEpoch = UUID()
    private let sample = Data([0x41])
    private let drawing = LiveInk(strokes: [.init(points: [.init(x: 0.2, y: 0.5)], width: 0.01, color: [1, 0, 0, 1])])

    init(config: String) throws {
        let identity = try FixtureIdentity(config: config)
        self.identity = identity
        direct = try LiveListener(listener: FixtureTLS.listener(identity: identity.identity), address: .loopback, pin: identity.pin)
        let instance = UUID()
        let socket = try FixtureTLS.peerToPeerListener(identity: identity.identity, instance: instance, interface: .loopback)
        nearby = try LiveListener(listener: socket, destination: .bonjour(instance), pin: identity.pin)
    }

    func run() {
        direct.start(onInvitation: { [self] invitation in
            initial = invitation
            connect(invitation) { [self] peer in
                tablet = peer
                peer.onMessage = { [self] type, bytes in
                    guard type == 7, let offer = try? LiveRouteHandoff.decode(bytes), offer.usesBonjour,
                          offer.pin == identity.pin, offer.token != initial?.token else { fail("Invalid route invitation") }
                    guard let initial else { fail("Lost initial grant") }
                    let wrongPin = ProbeInvitation(destination: offer.destination, port: offer.port,
                                                   pin: Data(repeating: 0, count: 32), token: offer.token)
                    do {
                        try candidate.start(wrongPin, using: LivePadResume(initial)) { _, _ in fail("Accepted a different Mac") }
                            failed: { fail("Dialed a different Mac") }
                        fail("A different pin passed the session check")
                    } catch { }
                    do {
                        try candidate.start(offer, using: LivePadResume(initial)) { next, resumed in
                            guard self.rejectedFirstCandidate, resumed.ticket != nil, !self.drained else { fail("Closed prior to proof") }
                            self.provenSecondCandidate = true
                            guard let ink = try? LiveDisplayInkUpdate.encode(self.drawing, isPreview: false) else { fail("Ink encode") }
                            peer.sendInkCommit(LiveDisplayPacket.wrap(ink, epoch: self.oldEpoch))
                            peer.end(.pause)
                            self.installTablet(next)
                        } failed: {
                            guard !self.rejectedFirstCandidate else { fail("The real candidate failed") }
                            self.rejectedFirstCandidate = true
                            peer.sendControl(Data("retry".utf8))
                        }
                    } catch { fail("Could not stage a same-session route") }
                }
                peer.startReading()
                offerIfReady()
            }
        }, onReady: { [self] peer in
            source = peer
            peer.onMessage = { [self] type, bytes in
                switch type {
                case 7:
                    guard rejectedFirstCandidate, !drained, bytes == Data("retry".utf8), let offer = savedOffer else { fail("Lost healthy source after rejection") }
                    peer.sendControl(offer)
                case 2:
                    guard let packet = LiveDisplayPacket.unwrap(bytes), packet.epoch == oldEpoch,
                          let last = LiveDisplayInkUpdate.read(packet.payload), !last.isPreview,
                          last.ink.strokes.count == 1 else { fail("Old route final drawing was lost") }
                    committed = true
                case 5:
                    guard committed, provenSecondCandidate, direct.beginResumeWindow() else { fail("Pause overtook the committed drawing") }
                    drained = true
                    activateIfReady()
                default: fail("Unexpected old-route control")
                }
            }
            peer.startReading()
            offerIfReady()
        }, onError: { fail($0) })
    }

    private func connect(_ invitation: ProbeInvitation, onReady: @escaping (LiveLink) -> Void) {
        let challenge = ChallengePeer.tablet(invitation, interface: .loopback) { result in
            if case .failure = result { fail("Loopback TLS authentication failed") }
        }
        challenges.append(LiveLink.start(challenge, onReady: onReady))
    }

    private func offerIfReady() {
        guard let source, tablet != nil, !offered else { return }
        offered = true
        nearby.start(onInvitation: { [self] invitation in
            guard let bytes = try? LiveRouteHandoff.encode(invitation) else { fail("Route encode") }
            savedOffer = bytes
            source.sendControl(bytes)
        }, onReady: { [self] peer in
            nextSource = peer
            peer.onMessage = { [self] type, bytes in
                guard type == 7, case .acknowledge(display, newEpoch) = try? LiveDisplayControl.decode(bytes)
                else { fail("Unexpected new-route acknowledgement") }
                peer.sendLatest(type: 1, data: LiveDisplayPacket.wrap(sample, epoch: newEpoch))
            }
            peer.startReading()
            activateIfReady()
        }, onError: { fail($0) })
    }

    private func activateIfReady() {
        guard let nextSource, drained, !activated else { return }
        activated = true
        guard let bytes = try? LiveDisplayControl.activate(display: display, epoch: newEpoch, ink: drawing).encode()
        else { fail("Could not issue new display activation") }
        nextSource.sendControl(bytes)
    }

    private func installTablet(_ peer: LiveLink) {
        nextTablet = peer
        peer.onMessage = { [self] type, bytes in
            if type == 7 {
                guard case let .activate(id, epoch, ink) = try? LiveDisplayControl.decode(bytes),
                      id == display, epoch == newEpoch, ink.strokes.count == 1,
                      let ack = try? LiveDisplayControl.acknowledge(display: display, epoch: epoch).encode()
                else { fail("New route did not restore the selected drawing") }
                peer.sendControl(ack)
            } else {
                guard type == 1, let frame = LiveDisplayPacket.unwrap(bytes),
                      frame.epoch == newEpoch, frame.epoch != oldEpoch, frame.payload == sample else { fail("Stale route frame") }
                print("PASS rejected candidate kept the old link usable; pinned candidate and fresh ticket preceded ink drain, display restore and the new frame epoch")
                exit(EXIT_SUCCESS)
            }
        }
        peer.startReading()
    }
}

private func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data(("FAIL " + reason + "\n").utf8))
    exit(EXIT_FAILURE)
}

@main
private enum RunRouteHandoff {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { fail("Pass the TLS fixture configuration path") }
        let trial = try RouteTrial(config: CommandLine.arguments[1])
        trial.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { fail("Route handoff timed out") }
        withExtendedLifetime(trial) { dispatchMain() }
    }
}
