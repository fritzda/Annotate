import Foundation
import Network

@main
enum BluetoothTransportChecks {
    @MainActor static func main() async throws {
        let id = UUID().uuidString.lowercased()
        let key = Data(repeating: 0x42, count: 32).base64EncodedString()
        let invitation = "LIVEBLE1|\(id)|52572|\(key)|\(key)"
        guard let value = try? ProbeInvitation.parse(invitation), value.text == invitation else {
            print("FAIL the Bluetooth invitation did not select the authenticated radio endpoint")
            exit(1)
        }
        guard (try? ProbeInvitation.parse(invitation.replacingOccurrences(of: "52572", with: "52570"))) == nil else {
            print("FAIL Bluetooth invitation redirected into the USB endpoint")
            exit(1)
        }
        print("PASS Bluetooth invitation isolation")
        let instance = UUID()
        let advert = LiveBluetoothAdvertisement(instance: instance, control: 0x81, pairing: 0x83)
        guard advert.data.count == 20, advert.data.suffix(4) == Data([0x81, 0, 0x83, 0]),
              LiveBluetoothAdvertisement(advert.data) == advert, LiveBluetoothAdvertisement(Data()) == nil,
              LiveBluetoothAdvertisement(LiveBluetoothAdvertisement(instance: instance, control: 0x81, pairing: 0x81).data) == nil else {
            print("FAIL incorrect Bluetooth endpoint discovery"); exit(1)
        }
        print("PASS compact Bluetooth advertisement and invalid PSM rejection")
        let characteristics = advert.discoveryUUIDs
        guard LiveBluetoothAdvertisement(discovering: Array(characteristics.reversed())) == advert,
              LiveBluetoothAdvertisement(discovering: [characteristics[0]]) == nil,
              LiveBluetoothAdvertisement(discovering: [characteristics[0], characteristics[0], characteristics[1]]) == nil else {
            print("FAIL discovering the channel list without an ATT value read"); exit(1)
        }
        print("PASS unordered GATT discovery and incomplete channel list rejection")
        let repetitive = Data(repeating: 42, count: 90_000)
        let packed = LiveLink.packInk(repetitive)
        guard packed.count < repetitive.count / 10, LiveLink.unpackInk(packed) == repetitive,
              LiveLink.unpackInk(Data([255, 255, 255, 255, 0])) == nil,
              LiveLink.unpackInk(Data([0, 0, 0, 12, 0, 0])) == nil else {
            print("FAIL bounded Bluetooth ink compression"); exit(1)
        }
        print("PASS compressed ink round trip and invalid length rejection")
        if let config = CommandLine.arguments.dropFirst().first { try await StreamCheck(config: config).run() }
    }
}

/// Only the radio is substituted. Bounded Foundation streams exercise both ends of the real stream bridge.
@MainActor
private final class StreamCheck {
    let identity: FixtureIdentity
    var macBridge: LiveBluetoothStreamBridge?
    var padBridge: LiveBluetoothStreamBridge?
    var macLink: LiveLink?
    var padLink: LiveLink?
    var peer: ChallengePeer?
    let picture = Data((0..<163_871).map { UInt8(truncatingIfNeeded: $0 * 7) })
    let ink = Data((0..<82_459).map { UInt8(truncatingIfNeeded: $0 * 13) })

    init(config: String) throws { identity = try FixtureIdentity(config: config) }

    func run() async throws {
        var macInput: InputStream?, macOutput: OutputStream?, padInput: InputStream?, padOutput: OutputStream?
        Stream.getBoundStreams(withBufferSize: 853, inputStream: &macInput, outputStream: &padOutput)
        Stream.getBoundStreams(withBufferSize: 113, inputStream: &padInput, outputStream: &macOutput)
        guard let macInput, let macOutput, let padInput, let padOutput else { throw ProbeFailure("No fixture streams") }
        let clients = try LiveCableIO.localListener(.any)
        let host = try LiveListener(listener: FixtureTLS.listener(identity: identity.identity), address: .loopback, pin: identity.pin)
        defer { host.stop(); clients.cancel(); macLink?.stop(); padLink?.stop(); macBridge?.stop(); padBridge?.stop() }
        let attachPad: @MainActor @Sendable (NWConnection) -> Void = { [self] connection in
            padBridge = LiveBluetoothStreamBridge(input: padInput, output: padOutput, network: connection) { _ in }
            padBridge?.start()
        }
        clients.newConnectionHandler = { connection in MainActor.assumeIsolated { attachPad(connection) } }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            clients.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    clients.stateUpdateHandler = nil
                    ready.resume()
                case .failed(let error), .waiting(let error):
                    clients.stateUpdateHandler = nil
                    ready.resume(throwing: error)
                default: break
                }
            }
            clients.start(queue: .main)
        }
        guard let fixturePort = clients.port else { Self.fail("Bluetooth fixture did not bind a loopback port") }
        let deadline = Task { try await Task.sleep(for: .seconds(40)); Self.fail("Stream TLS check timed out") }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            var gotPicture = false, gotInk = false
            func arrived() { if gotPicture && gotInk { done.resume() } }
            host.start { [self] invite in
                macBridge = LiveBluetoothStreamBridge(input: macInput, output: macOutput, network: LiveCableIO.localConnection(invite.port)) { _ in }
                macBridge?.start()
                let local = ProbeInvitation(address: .loopback, port: fixturePort, pin: invite.pin, token: invite.token)
                let candidate = ChallengePeer.tablet(local, interface: .loopback) { result in
                    if case .failure(let error) = result { Self.fail(error.description) }
                }
                peer = LiveLink.start(candidate) { [self] link in
                    link.usesBluetooth = true; padLink = link
                    link.onMessage = { [self] type, data in
                        guard type == 1, data == picture else { Self.fail("Wrong picture across partial writes") }
                        gotPicture = true; arrived()
                    }
                    link.startReading(); link.sendLatest(type: 2, data: ink)
                }
            } onReady: { [self] link in
                link.usesBluetooth = true; macLink = link
                link.onMessage = { [self] type, data in
                    guard type == 2, data == ink else { Self.fail("Wrong returning ink across partial writes") }
                    gotInk = true; arrived()
                }
                link.startReading(); link.sendLatest(type: 1, data: picture)
            } onError: { Self.fail($0) }
        }
        guard peer?.pinnedLeafVerified == true, peer?.tls13ExporterVerified == true, let macBridge, let padBridge,
              macBridge.traffic.toRadio >= picture.count, padBridge.traffic.fromRadio >= picture.count,
              padBridge.traffic.toRadio >= ink.count, macBridge.traffic.fromRadio >= ink.count else { Self.fail("Missing TLS or byte proof") }
        print("PASS pinned TLS 1.3 and duplex stream backpressure, 163871 picture bytes and 82459 ink bytes")
        guard let host = macLink, let pad = padLink else { Self.fail("Missing authenticated links") }
        let before = host.radioReceiptCount
        var pictures = [UInt8]()
        var commits = [UInt8]()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            var finished = false
            func check() {
                if !finished, pictures.last == 31, commits.last == 99 {
                    finished = true
                    done.resume()
                }
            }
            pad.onMessage = { type, bytes in
                guard type == 1, let first = bytes.first else { Self.fail("Wrong paced picture") }
                pictures.append(first); check()
            }
            host.onMessage = { type, bytes in
                guard type == 2, let first = bytes.first else { Self.fail("Wrong paced ink") }
                commits.append(first); check()
            }
            for value in UInt8(0)...31 {
                host.sendLatest(type: 1, data: Data(repeating: value, count: 4096))
                pad.sendLatest(type: 2, data: Data(repeating: value, count: 6000))
            }
            pad.sendInkCommit(Data(repeating: 99, count: 9000))
        }
        guard pictures == [0, 31], commits == [0, 99], host.radioReceiptCount > before else {
            Self.fail("An obsolete Bluetooth frame or ink preview was queued: \(pictures), \(commits)")
        }
        print("PASS slow radio kept the first and newest picture, and delivered the ink commit before stale previews")
    }

    static func fail(_ text: String) -> Never { print("FAIL \(text)"); exit(1) }
}
