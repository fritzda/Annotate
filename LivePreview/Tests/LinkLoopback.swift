import Darwin
import Foundation
import Network

// Both peers use a fresh TLS identity on loopback. All payloads are synthetic.
@MainActor
private final class LinkLoopback {
    private let fixture: FixtureIdentity
    private var listener: LiveListener?
    private var challenge: ChallengePeer?
    private var mac: LiveLink?
    private var tablet: LiveLink?
    private var pictures = [Data]()
    private var ink = [Data]()
    private let firstPicture = Data(repeating: 0x78, count: 2 * 1024 * 1024)
    private let lastPicture = Data([0x11, 0x22, 0x33])
    private let firstInk = Data(repeating: 0x7b, count: 512 * 1024)
    private let lastInk = Data([0x5b, 0x5d])

    init(config: String) throws { fixture = try FixtureIdentity(config: config) }

    private func listening() throws -> LiveListener {
        try LiveListener(listener: FixtureTLS.listener(identity: fixture.identity), address: .loopback, pin: fixture.pin)
    }

    private func connect(_ invitation: ProbeInvitation, onReady: @escaping (LiveLink) -> Void,
                         onError: @escaping (String) -> Void) -> ChallengePeer {
        let peer = ChallengePeer.tablet(invitation, interface: .loopback) { result in
            if case .failure(let error) = result { onError(error.description) }
        }
        return LiveLink.start(peer, onReady: onReady)
    }

    func run() throws {
        let instance = UUID().uuidString.lowercased()
        let invitation = ["LIVEP2P1", instance, "12345", fixture.pin.base64EncodedString(),
                          ProbeInvitation.randomBytes().base64EncodedString()].joined(separator: "|")
        guard try ProbeInvitation.parse(invitation).text == invitation,
              (try? ProbeInvitation.parse(invitation.replacingOccurrences(of: instance, with: "unrelated-service"))) == nil
        else { fail("Private Bonjour invitation round trip or service-name validation failed") }
        print("PASS private Bonjour invitation round trip with exact instance validation")
        try checkBonjour()
    }

    private func checkBonjour() throws {
        let instance = UUID()
        let socket = try FixtureTLS.peerToPeerListener(identity: fixture.identity, instance: instance, interface: .loopback)
        listener = try LiveListener(listener: socket, destination: .bonjour(instance), pin: fixture.pin)
        listener?.start { [self] invitation in
            do {
                let imported = try ProbeInvitation.parse(invitation.text)
                challenge = connect(imported, onReady: { [self] link in
                    tablet = link
                    link.onMessage = { [self] type, bytes in
                        guard type == 1, bytes == Data([0x44]) else { fail("Unexpected Bonjour reply") }
                        print("PASS registered and resolved the invited Bonjour instance and exchanged authenticated payloads")
                        tablet?.stop()
                        listener?.stop()
                        tablet = nil
                        mac = nil
                        do { try checkDirect() } catch { fail(String(describing: error)) }
                    }
                    link.startReading()
                    link.sendLatest(type: 2, data: Data([0x33]))
                }, onError: { fail($0) })
            } catch { fail(String(describing: error)) }
        } onReady: { [self] link in
            mac = link
            link.onMessage = { [weak link] type, bytes in
                guard type == 2, bytes == Data([0x33]) else { fail("Unexpected Bonjour ink") }
                link?.sendLatest(type: 1, data: Data([0x44]))
            }
            link.startReading()
        } onError: { fail($0) }
    }

    private func checkDirect() throws {
        listener = try listening()
        listener?.start { [self] invitation in
            challenge = connect(invitation, onReady: { [self] link in
                tablet = link
                link.onMessage = { [self] type, data in
                    guard type == 1 else { fail("Wrong tablet message type") }
                    pictures.append(data)
                    checkDelivery()
                }
                link.startReading()
                sendWhenReady()
            }, onError: { fail($0) })
        } onReady: { [self] link in
            mac = link
            link.onMessage = { [self] type, data in
                guard type == 2 else { fail("Wrong Mac message type") }
                ink.append(data)
                checkDelivery()
            }
            link.startReading()
            sendWhenReady()
        } onError: { fail($0) }
    }

    private func sendWhenReady() {
        guard let mac, let tablet else { return }
        // Outbound messages outside the negotiated direction and limits must be dropped.
        mac.sendLatest(type: 2, data: firstInk)
        tablet.sendLatest(type: 1, data: lastPicture)
        mac.sendLatest(type: 1, data: firstPicture + Data([0]))
        tablet.sendLatest(type: 2, data: firstInk + Data([0]))
        // All three sends happen on the same queue turn. Only first and last may arrive.
        mac.sendLatest(type: 1, data: firstPicture)
        mac.sendLatest(type: 1, data: Data([0xff]))
        mac.sendLatest(type: 1, data: lastPicture)
        tablet.sendLatest(type: 2, data: firstInk)
        tablet.sendLatest(type: 2, data: Data([0xff]))
        tablet.sendLatest(type: 2, data: lastInk)
    }

    private func checkDelivery() {
        guard pictures.count >= 2, ink.count >= 2 else { return }
        guard pictures == [firstPicture, lastPicture], ink == [firstInk, lastInk] else {
            fail("Payload integrity or latest-message replacement failed")
        }
        print("PASS authenticated full-size payloads in both directions and latest-message replacement")
        tablet?.onMessage = { _, _ in fail("Unexpected extra picture") }
        mac?.onClose = { _ in fail("The idle Mac disconnected before its heartbeat test") }
        tablet?.onClose = { _ in fail("The idle tablet disconnected before its heartbeat test") }
        mac?.onMessage = { [self] type, data in
            guard type == 2, data == Data([0x42]) else { fail("Unexpected extra ink") }
            print("PASS idle peers remained connected beyond the silence deadline")
            disconnectTablet()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 13) { [self] in
            tablet?.sendLatest(type: 2, data: Data([0x42]))
        }
    }

    private func disconnectTablet() {
        mac?.onClose = { [self] _ in
            print("PASS remote close reported after the tablet disconnected")
            do { try rejectCredential(changingPin: false) } catch { fail(String(describing: error)) }
        }
        tablet?.onClose = nil
        tablet?.stop()
    }

    private func rejectCredential(changingPin: Bool) throws {
        listener?.stop()
        listener = try listening()
        var failures = 0
        func rejected(_: String) {
            failures += 1
            guard failures == 2 else { return }
            if changingPin {
                print("PASS incorrect leaf pin denied live access on both peers")
                do { try requireHeartbeat() } catch { fail(String(describing: error)) }
                return
            }
            print("PASS incorrect invitation token denied live access on both peers")
            do { try rejectCredential(changingPin: true) } catch { fail(String(describing: error)) }
        }
        listener?.start { [self] invitation in
            var pin = invitation.pin, token = invitation.token
            if changingPin { pin[0] ^= 1 } else { token[0] ^= 1 }
            let altered = ProbeInvitation(address: .loopback, port: invitation.port, pin: pin, token: token)
            challenge = connect(altered, onReady: { _ in
                fail("Tablet received a live link with the wrong credential")
            }, onError: rejected)
        } onReady: { _ in fail("Mac received a live link with the wrong credential") } onError: { rejected($0) }
    }

    private func requireHeartbeat() throws {
        listener?.stop()
        listener = try listening()
        listener?.start { [self] invitation in
            // Keep the authenticated connection open without starting its heartbeat.
            challenge = connect(invitation, onReady: { [self] link in tablet = link }, onError: { fail($0) })
        } onReady: { [self] link in
            mac = link
            let started = ContinuousClock.now
            link.onClose = { _ in
                guard started.duration(to: .now) >= .seconds(10) else { fail("Premature watchdog close") }
                print("PASS a silent authenticated peer triggered the disconnect callback")
                exit(EXIT_SUCCESS)
            }
            link.startReading()
        } onError: { fail($0) }
    }
}

private func fail(_ detail: String) -> Never {
    FileHandle.standardError.write(Data(("FAIL " + detail + "\n").utf8))
    exit(EXIT_FAILURE)
}

@main
private enum RunLinkLoopback {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 2 else { fail("Pass the fixture configuration path") }
        do {
            let test = try LinkLoopback(config: CommandLine.arguments[1])
            DispatchQueue.global().asyncAfter(deadline: .now() + 40) { fail("Loopback test timed out") }
            try test.run()
            withExtendedLifetime(test) { dispatchMain() }
        } catch { fail(String(describing: error)) }
    }
}
