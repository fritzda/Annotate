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
                pad.prepare(sessionID: id) { [self] result in
                    if case .failure(let error) = result { Self.fail(String(describing: error)) }
                    let candidate = ChallengePeer.tablet(invitation, interface: .loopback) { result in
                        if case .failure(let error) = result { Self.fail(error.description) }
                    }
                    peer = LiveLink.start(candidate) { [self] link in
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
    }

    static func fail(_ reason: String) -> Never { print("FAIL \(reason)"); exit(1) }
}
