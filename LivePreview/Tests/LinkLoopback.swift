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
    private var pictureDrained = false
    private var ink = [Data]()
    private let firstPicture = Data(repeating: 0x78, count: 2 * 1024 * 1024 + 16)
    private let lastPicture = Data([0x11, 0x22, 0x33])
    private let firstInk = Data(repeating: 0x7b, count: 512 * 1024 + 32)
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
        mac.sendPicture(lastPicture) { [self] in
            pictureDrained = true
            checkDelivery()
        }
        tablet.sendLatest(type: 2, data: firstInk)
        tablet.sendLatest(type: 2, data: Data([0xff]))
        tablet.sendLatest(type: 2, data: lastInk)
    }

    private func checkDelivery() {
        guard pictureDrained, pictures.count >= 2, ink.count >= 2 else { return }
        guard pictures == [firstPicture, lastPicture], ink == [firstInk, lastInk] else {
            fail("Payload integrity or latest-message replacement failed")
        }
        print("PASS authenticated full-size payloads in both directions and latest-message replacement")
        tablet?.onMessage = { _, _ in fail("Unexpected extra picture") }
        mac?.onClose = { _ in fail("The idle Mac disconnected before its heartbeat test") }
        tablet?.onClose = { _ in fail("The idle tablet disconnected before its heartbeat test") }
        var expected: [(UInt8, Data)] = [(7, Data([1])), (2, Data([3])), (7, Data([4])), (2, Data([5])), (2, Data([6])), (2, Data([8])),
                                         (7, Data([9])), (7, Data([11])), (7, Data([12])), (7, Data([13]))]
        mac?.onMessage = { [self] type, data in
            guard let next = expected.first, next.0 == type, next.1 == data else { fail("Control crossed an ink update") }
            expected.removeFirst()
            guard expected.isEmpty else { return }
            print("PASS ordered controls fence pending ink and laser positions before release and the next touch")
            mac?.onMessage = { [self] type, data in
                guard type == 2, data == Data([0x42]) else { fail("Unexpected extra ink") }
                print("PASS idle peers remained connected beyond the silence deadline")
                disconnectTablet()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { [self] in
                tablet?.sendLatest(type: 2, data: Data([0x42]))
            }
        }
        tablet?.sendControl(Data([1]))
        tablet?.sendLatest(type: 2, data: Data([2]))
        tablet?.sendLatest(type: 2, data: Data([3]))
        tablet?.sendControl(Data([4]))
        tablet?.sendLatest(type: 2, data: Data([5]))
        tablet?.sendInkCommit(Data([6]))
        tablet?.sendLatest(type: 2, data: Data([7]))
        tablet?.sendLatest(type: 2, data: Data([8]))
        tablet?.sendControl(Data([9]))          // touch-down
        tablet?.sendControlPreview(Data([10]))
        tablet?.sendControlPreview(Data([11]))
        tablet?.sendControl(Data([12]))         // lift
        tablet?.sendControl(Data([13]))         // next touch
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
                do { try self.checkResume() } catch { fail(String(describing: error)) }
            }
            link.startReading()
        } onError: { fail($0) }
    }

    func checkResume() throws {
        listener?.stop()
        let instance = UUID()
        let nw = try FixtureTLS.peerToPeerListener(identity: fixture.identity, instance: instance, interface: .loopback)
        let server = try LiveListener(listener: nw, destination: .bonjour(instance), pin: fixture.pin)
        listener = server
        var initial: ProbeInvitation?
        var previous: ProbeInvitation?
        var current: ProbeInvitation?
        var connections = 0
        var phase = 0
        var finalInk = [Data]()
        func denied(_ ticket: ProbeInvitation, then: @escaping () -> Void) {
            // Use the listener's bound loopback port so a revoked Bonjour record does not wait on DNS.
            let target = ProbeInvitation(address: .loopback, port: ticket.port, pin: ticket.pin, token: ticket.token)
            challenge = connect(target, onReady: { _ in fail("An unavailable or spent invitation was accepted") },
                                onError: { _ in then() })
        }
        func join(_ invitation: ProbeInvitation) {
            challenge = connect(invitation, onReady: { [self] link in
                tablet = link
                link.onResumeInvitation = { ticket in
                    guard ticket.pin == invitation.pin, ticket.port == invitation.port,
                          ticket.endpoint == invitation.endpoint, ticket.token != invitation.token else {
                        fail("The resumed credential changed endpoint or reused its token")
                    }
                    current = ticket
                    if phase == 0 {
                        previous = ticket
                        denied(ticket) {
                            link.sendLatest(type: 2, data: Data([0x11]))
                            link.sendLatest(type: 2, data: Data([0x22]))
                            link.sendLatest(type: 2, data: Data([0x33]))
                            link.end(.pause)
                        }
                    } else if phase == 1 {
                        guard previous?.token != ticket.token else { fail("Resume ticket was not rotated") }
                        link.end(.pause)
                    } else {
                        link.end(.stop)
                    }
                }
                link.startReading()
            }, onError: { fail("Authorized resume failed: " + $0) })
        }
        server.start { invitation in
            guard initial == nil else { fail("A second cable invitation was issued") }
            initial = invitation
            join(invitation)
        } onReady: { [self] link in
            connections += 1
            mac = link
            link.onMessage = { type, data in
                if type == 2 { finalInk.append(data); return }
                guard data.isEmpty, let initial, let current, let previous else { fail("Missing resume credentials") }
                if type == LiveLink.EndControl.pause.rawValue {
                    guard finalInk == [Data([0x11]), Data([0x33])] else { fail("Pause lost the committed ink") }
                    guard server.beginResumeWindow(), server.beginResumeWindow() else { fail("No resume window") }
                    phase += 1
                    denied(phase == 1 ? initial : previous) { join(current) }
                } else if type == LiveLink.EndControl.stop.rawValue, phase == 2 {
                    DispatchQueue.main.async {
                        guard connections == 3, !server.beginResumeWindow() else { fail("Stop left a live resume lease") }
                        denied(current) {
                            print("PASS pause, repeated authenticated resume, active-peer rejection, ticket rotation, replay rejection and stop revocation")
                            exit(EXIT_SUCCESS)
                        }
                    }
                } else { fail("Unexpected end control") }
            }
            link.startReading()
        } onError: { fail($0) }
    }

    func checkExpiry() throws {
        let instance = UUID()
        let socket = try FixtureTLS.peerToPeerListener(identity: fixture.identity, instance: instance, interface: .loopback)
        let server = try LiveListener(listener: socket, destination: .bonjour(instance), pin: fixture.pin)
        listener = server
        var started: ContinuousClock.Instant?
        var ticket: ProbeInvitation?
        server.start { [self] invitation in
            challenge = connect(invitation, onReady: { [self] link in
                tablet = link
                link.onResumeInvitation = { invitation in
                    ticket = invitation
                    link.end(.pause)
                }
                link.startReading()
            }, onError: { fail($0) })
        } onReady: { [self] link in
            mac = link
            link.onMessage = { type, _ in
                guard type == LiveLink.EndControl.pause.rawValue, server.beginResumeWindow() else { fail("Pause failed") }
                started = .now
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                    guard server.beginResumeWindow() else { fail("Resume window expired early") }
                }
            }
            link.startReading()
        } onError: { [self] reason in
            guard let started, let ticket, started.duration(to: .now) >= .seconds(59), !server.beginResumeWindow() else {
                fail("Unexpected or early resume expiry: " + reason)
            }
            let expired = ProbeInvitation(address: .loopback, port: ticket.port, pin: ticket.pin, token: ticket.token)
            challenge = connect(expired, onReady: { _ in fail("Expired ticket was accepted") }, onError: { _ in
                print("PASS the 60-second resume deadline survived a duplicate pause and revoked the ticket")
                exit(EXIT_SUCCESS)
            })
        }
    }
}

private func fail(_ detail: String) -> Never {
    FileHandle.standardError.write(Data(("FAIL " + detail + "\n").utf8))
    exit(EXIT_FAILURE)
}

@main
private enum RunLinkLoopback {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.count == 2 || (args.count == 3 && ["--resume", "--expiry"].contains(args[2])) else {
            fail("Pass the fixture configuration path and optionally --resume or --expiry")
        }
        do {
            let test = try LinkLoopback(config: CommandLine.arguments[1])
            let mode = args.dropFirst(2).first
            DispatchQueue.global().asyncAfter(deadline: .now() + (mode == "--expiry" ? 80 : 60)) { fail("Loopback test timed out") }
            switch mode {
            case "--resume": try test.checkResume()
            case "--expiry": try test.checkExpiry()
            default: try test.run()
            }
            withExtendedLifetime(test) { dispatchMain() }
        } catch { fail(String(describing: error)) }
    }
}
