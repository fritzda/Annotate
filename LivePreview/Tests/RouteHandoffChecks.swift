import Darwin
import Foundation
import Network

/// Send a second loopback-only TLS invitation over the first connection. The new
/// projection must restore the committed ink before offering its first scoped frame.
@MainActor
private final class RouteTrial {
    private let stopping: Bool
    private let identity: FixtureIdentity
    private let direct: LiveListener
    private let nearby: LiveListener
    private var challenges = [ChallengePeer]()
    private let proposal = UUID()
    private var abandonedCandidate = false
    private var withdrewProvenCandidate = false
    private var rejectedFirstCandidate = false
    private var provenSecondCandidate = false
    private lazy var candidate = LivePadRouteCandidate { [unowned self] invitation, ready, failed in
        let attempt = ChallengePeer.tablet(invitation, interface: .loopback) { result in
            if case .failure(let error) = result { failed(error.description) }
        }
        if !abandonedCandidate { return attempt }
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

    init(config: String, stopping: Bool) throws {
        self.stopping = stopping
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
                            if !self.withdrewProvenCandidate {
                                next.end(self.stopping ? .stop : .pause)
                                return
                            }
                            self.provenSecondCandidate = true
                            guard let ink = try? LiveDisplayInkUpdate.encode(self.drawing, isPreview: false) else { fail("Ink encode") }
                            peer.sendInkCommit(LiveDisplayPacket.wrap(ink, epoch: self.oldEpoch))
                            peer.end(.pause)
                            self.installTablet(next)
                        } failed: {
                            guard !self.rejectedFirstCandidate else { fail("The real candidate failed") }
                            self.rejectedFirstCandidate = true
                            peer.sendControl(Data("retry".utf8))
                        } abandoned: {
                            guard !self.abandonedCandidate, let decline = try? LiveRouteHandoff.declined(self.proposal) else {
                                fail("The pending proposal was not canceled exactly once")
                            }
                            self.abandonedCandidate = true
                            peer.sendControl(decline)
                        }
                        if !abandonedCandidate {
                            candidate.cancel()
                            candidate.cancel()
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
                    guard !drained, let offer = savedOffer else { fail("Lost healthy source before handoff") }
                    if rejectedFirstCandidate {
                        guard bytes == Data("retry".utf8) else { fail("Missing failed-candidate retry") }
                    } else {
                        guard abandonedCandidate, LiveRouteHandoff.declinedProposal(bytes) == proposal else { fail("Lost background decline") }
                    }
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
        nearby.allowsRememberedReturn = { true }
        nearby.start(onInvitation: { [self] invitation in
            guard let bytes = try? LiveRouteHandoff.encode(invitation, proposal: proposal) else { fail("Route encode") }
            savedOffer = bytes
            source.sendControl(bytes)
        }, onReady: { [self] peer in
            nextSource = peer
            peer.monitorRouteCandidate(onStop: { [self, weak peer] in
                guard stopping, let peer, nextSource === peer, !drained, !activated else { fail("Unexpected Stop while staging") }
                peer.onClose = nil
                direct.stop()
                nearby.stop()
                guard direct.hasStopped, nearby.hasStopped, !source.isOpen, !peer.isOpen else { fail("Stop left an active grant") }
                print("PASS Stop on the proven candidate revoked both routes before the previous connection drained")
                exit(EXIT_SUCCESS)
            }, onWithdrawn: { [self, weak peer] in
                guard !stopping, let peer, nextSource === peer, !drained, !withdrewProvenCandidate else { fail("Candidate withdrawal was not isolated") }
                nextSource = nil
                withdrewProvenCandidate = true
                guard nearby.beginResumeWindow(), !peer.isOpen, let renewal = nearby.invitationForRememberedPeer(),
                      let reused = nearby.reusableOfferForRememberedPeer(), renewal.text == reused.text,
                      let bytes = try? LiveRouteHandoff.encode(renewal, proposal: proposal) else { fail("Stale candidate or rotated duplicate offer") }
                savedOffer = bytes
                source.sendControl(bytes)
            })
            activateIfReady()
        }, onError: { fail($0) })
    }

    private func activateIfReady() {
        guard let nextSource, drained, !activated else { return }
        activated = true
        nextSource.onClose = nil
        nextSource.onMessage = { [self] type, data in
            guard type == 7, case .acknowledge(display, newEpoch, _, _) = try? LiveDisplayControl.decode(data)
            else { fail("Unexpected new-route acknowledgement") }
            nextSource.sendLatest(type: 1, data: LiveDisplayPacket.wrap(sample, epoch: newEpoch))
        }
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
                print("PASS background decline, failed dial and withdrawn proven candidate preserved the active link; duplicate offer reused its ticket, then pinned TLS, ink drain, display restore and the new epoch")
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
        let args = Array(CommandLine.arguments.dropFirst())
        guard let config = args.first, args.count == 1 || (args.count == 2 && args[1] == "--stop-candidate")
        else { fail("Pass the TLS fixture configuration path and optional --stop-candidate") }
        let trial = try RouteTrial(config: config, stopping: args.count == 2)
        trial.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { fail("Route handoff timed out") }
        withExtendedLifetime(trial) { dispatchMain() }
    }
}
