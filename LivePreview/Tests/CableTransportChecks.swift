import Darwin
import Foundation
import Network

@main
enum CableTransportChecks {
    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--inventory" {
            do {
                let devices = try await LiveMacUSBMux.list()
                print("Physical USB devices reported by the Mac service: \(devices.count)")
            } catch { print("USB inventory unavailable: \(error)"); exit(1) }
            return
        }
        let id = UUID().uuidString.lowercased()
        let key = Data(repeating: 5, count: 32).base64EncodedString()
        let invitation = "LIVEUSB1|\(id)|52570|\(key)|\(key)"
        guard let imported = try? ProbeInvitation.parse(invitation), imported.text == invitation else {
            print("FAIL an app-owned USB invitation must reach the USB transport")
            exit(1)
        }
        for invalid in [invitation.replacingOccurrences(of: "52570", with: "12345"),
                        invitation.replacingOccurrences(of: id, with: "127.0.0.1"),
                        "M0TLS1|127.0.0.1|52570|\(key)|\(key)"] {
            guard (try? ProbeInvitation.parse(invalid)) == nil else {
                print("FAIL an unscoped local destination was accepted"); exit(1)
            }
        }
        print("PASS USB invitation round trip and rejection of arbitrary loopback ports and addresses")
        let devices: [[String: Any]] = [["DeviceID": 3, "Properties": ["ConnectionType": "Network"]],
                                        ["DeviceID": 4, "Properties": ["ConnectionType": "USB"]],
                                        ["DeviceID": 5, "Properties": [:]]]
        guard try LiveMacUSBMux.usbHandles(["DeviceList": devices]) == [4] else {
            print("FAIL Wi-Fi was mistaken for an attached USB peer"); exit(1)
        }
        print("PASS USB peer filtering excludes Wi-Fi devices")
        if let config = CommandLine.arguments.dropFirst().first {
            let pair = try EncryptedCableCheck(config: config)
            try await pair.run()
        }
    }
}

/// Substitute loopback for only the physical medium. The Mac and iPad relays, TLS and both application records are real.
@MainActor
private final class EncryptedCableCheck {
    let id = UUID()
    let lease = UUID()
    let fixture: FixtureIdentity
    let pad = LivePadCableTransport()
    var listener: LiveListener?
    var peer: ChallengePeer?
    var mac: LiveLink?
    var tablet: LiveLink?
    var transport: Task<Void, Never>?
    let picture = Data(repeating: 0x8F, count: 1_100_013)
    let ink = Data(repeating: 0x47, count: 401_007)

    init(config: String) throws { fixture = try FixtureIdentity(config: config) }

    func run() async throws {
        try pad.startDiscovery()
        defer { mac?.stop(); tablet?.stop(); listener?.stop(); pad.stop(); transport?.cancel() }
        let server = try LiveListener(listener: FixtureTLS.listener(identity: fixture.identity), address: .loopback, pin: fixture.pin)
        listener = server
        let timeout = Task { try await Task.sleep(for: .seconds(25)); Self.fail("Timed out waiting for authenticated duplex traffic.") }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            var receivedInk = false, receivedPicture = false
            func arrived() { if receivedInk && receivedPicture { done.resume() } }
            server.start { [self] offer in
                let invitation = ProbeInvitation(destination: .cable(id), port: ProbeInvitation.cablePort,
                                                 pin: offer.pin, token: offer.token)
                pad.prepare(sessionID: id, lease: lease) { [self] result in
                    if case .failure(let error) = result { Self.fail(String(describing: error)) }
                    let candidate = ChallengePeer.tablet(invitation, interface: .loopback) { result in
                        if case .failure(let error) = result { Self.fail(error.description) }
                    }
                    peer = LiveLink.start(candidate, releaseTransport: { [self] in pad.release(lease: lease) }) { [self] link in
                        tablet = link
                        link.onMessage = { [self] kind, payload in
                            guard kind == 1, payload == picture else { Self.fail("Incorrect picture after relay.") }
                            receivedPicture = true; arrived()
                        }
                        link.startReading()
                        link.sendLatest(type: 2, data: ink)
                    }
                }
                transport = Task { [self] in
                    // Listeners start asynchronously. Wait for the bound service before injecting the physical link.
                    let raw = LiveCableIO.localConnection(LiveCableLane.devicePort)
                    LiveCableIO.start(raw)
                    do { try await LiveMacCableTransport.forward(raw, lane: .control, sessionID: id, target: offer.port) {} }
                    catch { if !Task.isCancelled { Self.fail(String(describing: error)) } }
                }
            } onReady: { [self] link in
                mac = link
                link.onMessage = { [self] kind, payload in
                    guard kind == 2, payload == ink else { Self.fail("Incorrect returning ink after relay.") }
                    receivedInk = true; arrived()
                }
                link.startReading()
                link.sendLatest(type: 1, data: picture)
            } onError: { Self.fail($0) }
        }
        guard peer?.pinnedLeafVerified == true, peer?.tls13ExporterVerified == true else {
            Self.fail("The iPad did not verify the certificate and TLS 1.3 exporter.")
        }
        print("PASS pinned TLS 1.3 across both cable relays, 1,100,013 picture bytes and 401,007 returning ink bytes")
        guard let mac, let tablet else { Self.fail("Missing authenticated USB peers.") }
        let finalInk = Data(repeating: 0x9A, count: 490_027)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            var sawInk = false, sawPause = false
            mac.onMessage = { kind, payload in
                if kind == 2, !sawInk, payload == finalInk { sawInk = true }
                else if kind == LiveLink.EndControl.pause.rawValue, sawInk, !sawPause {
                    sawPause = true
                    mac.stop()
                } else { Self.fail("Unexpected USB record while backgrounding.") }
            }
            mac.onClose = { _ in
                if !sawPause { Self.fail("USB closed before the Mac received final ink and pause.") }
            }
            pad.applicationDidEnterBackground()
            tablet.sendInkCommit(finalInk)
            tablet.end(.pause) {
                guard sawPause else { Self.fail("USB released the lease before the Mac processed pause.") }
                done.resume()
            }
        }
        print("PASS USB app switch delivered the final 490,027 ink bytes before pause and lease teardown")
        try await checkBackgroundCleanup()
    }

    private func checkBackgroundCleanup() async throws {
        let idle = LivePadCableTransport()
        try idle.startDiscovery()
        defer { idle.stop() }
        try await requireListener(on: LiveCableLane.devicePort, open: true)
        idle.applicationDidEnterBackground()
        for port in [LiveCableLane.devicePort, LiveCableLane.control.localPort, LiveCableLane.pairing.localPort] {
            try await requireListener(on: port, open: false)
        }

        // Leave both ends open to exercise the fallback when the app or peer cannot finish its pause.
        try idle.startDiscovery()
        let stream = LiveCableIO.localConnection(LiveCableLane.devicePort)
        let client = LiveCableIO.localConnection(LiveCableLane.control.localPort)
        defer { stream.cancel(); client.cancel() }
        let session = UUID()
        idle.prepare(sessionID: session, lease: UUID()) { result in
            if case .failure(let error) = result { Self.fail(String(describing: error)) }
            LiveCableIO.start(client)
        }
        LiveCableIO.start(stream)
        try await LiveCableIO.send(LiveCableLane.control.offer(session: session), to: stream)
        guard try await LiveCableIO.read(stream, count: 1) == Data([1]) else { Self.fail("Missing cable lease.") }
        idle.applicationDidEnterBackground()
        try await requireListener(on: LiveCableLane.devicePort, open: false)
        try await LiveCableIO.send(Data([0x37]), to: client)
        guard try await LiveCableIO.read(stream, count: 1) == Data([0x37]) else { Self.fail("USB drain lost its leased stream.") }
        if (try? await LiveCableIO.read(stream, count: 1)) != nil { Self.fail("Unexpected data from stalled cable.") }
        print("PASS idle USB listeners close immediately and an abandoned control relay expires")
    }

    private func requireListener(on port: NWEndpoint.Port, open: Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await acceptsConnection(on: port) != open {
            guard ContinuousClock.now < deadline else { Self.fail("USB listener \(port) did not reach the expected state (open = \(open)).") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func acceptsConnection(on port: NWEndpoint.Port) async -> Bool {
        let probe = LiveCableIO.localConnection(port)
        return await withCheckedContinuation { result in
            probe.stateUpdateHandler = { state in
                guard probe.stateUpdateHandler != nil else { return }
                let connected: Bool
                switch state {
                case .ready: connected = true
                case .waiting, .failed: connected = false
                default: return
                }
                probe.stateUpdateHandler = nil
                probe.cancel()
                result.resume(returning: connected)
            }
            probe.start(queue: .main)
        }
    }

    static func fail(_ reason: String) -> Never { print("FAIL \(reason)"); exit(1) }
}
