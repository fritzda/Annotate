import CryptoKit
import Foundation
import Network

/// Standalone macOS test. Use a new temporary Keychain account on each run.
@main @MainActor
private enum PairingChecks {
    enum Route { case local, bonjour, cable }
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw ProbeFailure(message) }
    }

    static func main() async throws {
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--read" {
            let stored = try LivePairKeychain(account: CommandLine.arguments[2]).read()
            try require(stored.map { Data(SHA256.hash(data: $0.secret)).base64EncodedString() } ==
                        CommandLine.arguments[3], "Restarted process could not recover its remembered key")
            return
        }
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 1 || args.count == 2 && ["--full-minute", "--media-only"].contains(args[1]) else {
            throw ProbeFailure("Supply the TLS configuration and optionally --full-minute or --media-only.")
        }
        let limit = Task { try await Task.sleep(for: .seconds(120)); exit(2) }
        defer { limit.cancel() }
        try primitives()
        if args.last == "--media-only" {
            let key = ProbeInvitation.randomBytes()
            try await media(config: args[0], mac: LivePairRecord(name: "Test iPad", secret: key),
                            pad: LivePairRecord(name: "Test Mac", secret: key), fullMinute: false)
            return
        }
        let mac = LivePairKeychain(account: "test-mac-" + UUID().uuidString)
        let pad = LivePairKeychain(account: "test-pad-" + UUID().uuidString)
        defer { try? mac.forget(); try? pad.forget() }
        try await enrollment(mac, pad, correct: false, approved: true)
        try await enrollment(mac, pad, correct: true, approved: false)
        try await enrollment(mac, pad, correct: true, approved: true)
        guard let first = try mac.read(), let second = try pad.read() else { throw ProbeFailure("Pair not saved") }
        try require(first.secret.count == 32 && first.secret == second.secret &&
                    first.name == "Test iPad" && second.name == "Test Mac", "Stored peer mismatch")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        child.arguments = ["--read", mac.account, Data(SHA256.hash(data: first.secret)).base64EncodedString()]
        try child.run()
        child.waitUntilExit()
        try require(child.terminationStatus == 0, "Keychain restart failed")
        print("PASS wrong digits and declined Mac approval store no key; approved pairing survives a process restart")
        try await interruptedReceipt()
        try await media(config: args[0], mac: first, pad: second, fullMinute: args.count == 2)
        try mac.forget()
        try pad.forget()
        try require(try mac.read() == nil && pad.read() == nil, "Forget left a Keychain item behind")
        let revokedBeacon = LivePairBeacon(instance: UUID(), request: false, record: try mac.read())
        let revoked = LivePairGreeting(beacon: revokedBeacon, challenge: ProbeInvitation.randomBytes())
        try require((try? LivePairSession.returning(second, greeting: revoked, nonce: ProbeInvitation.randomBytes())) == nil,
                    "Forgotten pairing could authenticate")
        print("PASS Forget deletes both test Keychain records and prevents a previous peer from obtaining a ticket")
    }

    static func primitives() throws {
        let mac = LivePairExchange(.mac, name: "Mac"), pad = LivePairExchange(.pad, name: "iPad")
        let first = try mac.verify(commitment: pad.commitment, opening: pad.opening)
        let other = try pad.verify(commitment: mac.commitment, opening: mac.opening)
        try require(first.digits == other.digits && first.digits.count == 6 && first.digits.allSatisfy(\.isNumber),
                    "Six-digit comparison mismatch")
        let changed = LivePairExchange(.pad, name: "iPad")
        try require((try? mac.verify(commitment: pad.commitment, opening: changed.opening)) == nil,
                    "Substituted opening passed")
        try require((try? mac.verify(commitment: mac.commitment, opening: mac.opening)) == nil, "Reflected role passed")
        let record = LivePairRecord(name: "peer", secret: ProbeInvitation.randomBytes())
        let instance = UUID()
        let beacon = LivePairBeacon(instance: instance, request: false, record: record)
        let nonce = ProbeInvitation.randomBytes()
        let greeting = LivePairGreeting(beacon: beacon, challenge: ProbeInvitation.randomBytes())
        let old = try LivePairSession.returning(record, greeting: greeting, nonce: nonce)
        let fresh = try LivePairSession.returning(record,
            greeting: LivePairGreeting(beacon: beacon, challenge: ProbeInvitation.randomBytes()), nonce: nonce)
        let bytes = try old.seal(Data("request".utf8), label: "iPad request")
        try require((try? fresh.open(bytes, label: "iPad request")) == nil &&
                    (try? old.open(bytes, label: "Mac invitation")) == nil, "Wrong challenge or role was accepted")
        try require(!beacon.txt.dictionary.values.contains(record.secret.base64EncodedString()), "Secret in discovery")
        let now = ContinuousClock.now
        var attempts = LivePairAttempts()
        for _ in 0..<3 { try require(attempts.allow(at: now), "Attempt limiter rejected early") }
        try require(!attempts.allow(at: now) && attempts.allow(at: now.advanced(by: .seconds(60))), "Attempt limit failed")
        print("PASS commitment, role, fresh challenge, authenticated encryption and attempt limit")
    }

    /// Use the same framed TCP messages and async operations as the two installed apps.
    static func exchange(via route: Route = .local, mac: @escaping @MainActor (NWConnection) async throws -> Void,
                         pad: @escaping @MainActor (NWConnection) async throws -> Void) async throws -> (Bool, Bool) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = LiveCableIO.loopback(.any)
        let listener = try NWListener(using: parameters)
        let instance = UUID()
        let beacon = LivePairBeacon(instance: instance, request: true, record: nil)
        if route == .bonjour {
            listener.service = NWListener.Service(name: instance.uuidString.lowercased(), type: LivePairBeacon.service,
                                                   domain: "local.", txtRecord: beacon.txt)
        }
        let (incoming, send) = AsyncStream<NWConnection>.makeStream()
        listener.newConnectionHandler = { send.yield($0) }
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port { continuation.resume(returning: port) }
                    else { continuation.resume(throwing: LivePairWire.invalid) }
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .main)
        }
        defer { listener.cancel(); send.finish() }
        let tablet: NWConnection
        let relay = LivePadCableTransport()
        var forwarding: Task<Void, Error>?
        defer { forwarding?.cancel(); relay.stop() }
        switch route {
        case .local: tablet = LiveCableIO.localConnection(port)
        case .bonjour:
            let settings = NWParameters.tcp
            settings.requiredInterfaceType = .loopback
            let browse = NWBrowser(for: .bonjourWithTXTRecord(type: LivePairBeacon.service, domain: "local."), using: settings)
            let (found, updates) = AsyncStream<NWEndpoint>.makeStream()
            browse.browseResultsChangedHandler = { results, _ in
                for item in results {
                    if let visible = LivePairBeacon(result: item), visible.instance == instance,
                       visible.name == beacon.name, visible.request { updates.yield(item.endpoint) }
                }
            }
            browse.start(queue: .main)
            var results = found.makeAsyncIterator()
            guard let endpoint = await results.next() else { throw LivePairWire.invalid }
            browse.cancel()
            updates.finish()
            tablet = NWConnection(to: endpoint, using: settings)
        case .cable:
            let (found, updates) = AsyncStream<LivePadCableTransport.Candidate>.makeStream()
            relay.onCandidate = { updates.yield($0) }
            try relay.startDiscovery()
            forwarding = Task {
                let usb = LiveCableIO.localConnection(LiveCableLane.devicePort)
                defer { usb.cancel() }
                LiveCableIO.start(usb)
                try await LiveMacCableTransport.forward(usb, lane: .pairing, sessionID: instance, target: port) {}
            }
            var results = found.makeAsyncIterator()
            guard let candidate = await results.next(), candidate.sessionID == instance, candidate.lane == .pairing else {
                throw LivePairWire.invalid
            }
            updates.finish()
            relay.selectCandidate(instance)
            let local = NWParameters.tcp
            local.requiredInterfaceType = .loopback
            tablet = NWConnection(to: candidate.endpoint, using: local)
        }
        LiveCableIO.start(tablet)
        var iterator = incoming.makeAsyncIterator()
        guard let host = await iterator.next() else { throw LivePairWire.invalid }
        LiveCableIO.start(host)
        let macTask = Task { defer { host.cancel() }; try await mac(host) }
        let padTask = Task { defer { tablet.cancel() }; try await pad(tablet) }
        let macOK: Bool, padOK: Bool
        switch await macTask.result { case .success: macOK = true; case .failure: macOK = false }
        switch await padTask.result { case .success: padOK = true; case .failure: padOK = false }
        return (macOK, padOK)
    }

    static func enrollment(_ mac: LivePairKeychain, _ pad: LivePairKeychain, correct: Bool, approved: Bool) async throws {
        var digits: String?
        let results = try await exchange(via: correct && approved ? .bonjour : .local, mac: { socket in
            let commitment = try await LivePairWire.expect(.enroll, on: socket)
            try await LivePairProtocol.enrollMac(on: socket, name: "Test Mac", commitment: commitment,
                showCode: { code, _ in digits = code }, approve: { _, _ in approved }, remember: mac.add)
        }, pad: { socket in
            try await LivePairProtocol.enrollPad(on: socket, name: "Test iPad", enter: { _ in
                while digits == nil { try? await Task.sleep(for: .milliseconds(1)) }
                return correct ? digits : (digits == "000000" ? "111111" : "000000")
            }, matched: { _ in }, stage: { _ in }, remember: pad.add)
        })
        let expected = correct && approved
        try require(results == (expected, expected), "Enrollment outcome mismatch (correct=\(correct), approved=\(approved))")
        try require(try (mac.read() != nil) == expected && (pad.read() != nil) == expected, "Unapproved key stored")
    }

    static func interruptedReceipt() async throws {
        let staged = LivePairKeychain(account: "test-stage-" + UUID().uuidString)
        defer { try? staged.forget() }
        var mac: LivePairRecord?
        var digits: String?
        let result = try await exchange(via: .cable, mac: { socket in
            let commitment = try await LivePairWire.expect(.enroll, on: socket)
            try await LivePairProtocol.enrollMac(on: socket, name: "USB Mac", commitment: commitment,
                showCode: { code, _ in digits = code }, approve: { _, _ in true }, remember: { mac = $0 })
        }, pad: { socket in
            try await LivePairProtocol.enrollPad(on: socket, name: "USB iPad", enter: { _ in
                while digits == nil { try? await Task.sleep(for: .milliseconds(1)) }
                return digits
            }, matched: { _ in }, stage: staged.add, remember: { _ in throw CancellationError() })
        })
        guard result == (true, false), let mac, let recovered = try staged.read() else { throw LivePairWire.invalid }
        let reply = try await reconnect(mac: mac, pad: recovered, makeOffer: { .waiting })
        try require(reply.invitation == nil, "Recovered trust improperly granted a display")
        print("PASS advertised Bonjour pairing, both USB setup relays and recovery after an interrupted final acknowledgement")
    }

    static func reconnect(mac: LivePairRecord, pad: LivePairRecord,
                          makeOffer: @escaping @MainActor () -> LivePairOffer) async throws -> LivePairOffer {
        var result: LivePairOffer?
        let beacon = LivePairBeacon(instance: UUID(), request: false, record: mac)
        let hello = LivePairGreeting(beacon: beacon, challenge: ProbeInvitation.randomBytes())
        let success = try await exchange(mac: { socket in
            try await LivePairWire.send(.hello, JSONEncoder().encode(hello), on: socket)
            let request = try await LivePairWire.expect(.reconnect, on: socket)
            try await LivePairProtocol.answer(on: socket, payload: request, peer: mac, greeting: hello) { _ in makeOffer() }
        }, pad: { socket in
            let hello = try await LivePairProtocol.greeting(on: socket)
            result = try await LivePairProtocol.request(on: socket, peer: pad, greeting: hello,
                request: LivePairRequest(askToShare: false, stoppedRun: nil))
        })
        guard success == (true, true), let result else { throw ProbeFailure("No authenticated reconnect response") }
        return result
    }

    static func media(config: String, mac: LivePairRecord, pad: LivePairRecord, fullMinute: Bool) async throws {
        let identity = try FixtureIdentity(config: config)
        let instance = UUID()
        let native = try FixtureTLS.peerToPeerListener(identity: identity.identity, instance: instance, interface: .loopback)
        let listener = try LiveListener(listener: native, destination: .bonjour(instance), pin: identity.pin)
        var granted = false
        let run = UUID()
        listener.allowsRememberedReturn = { granted }
        if !fullMinute { listener.resumeDuration = .milliseconds(150) }
        listener.requiresRememberedRequest = true
        var offered = false
        var interrupted: ChallengePeer?
        var canRetry = false
        var macLink: LiveLink?
        var failed: String?
        listener.onDiagnostic = { message in
            if message == "Waiting for the paired iPad" { offered = true }
            if message == "Received a connection; checking TLS", let first = interrupted {
                interrupted = nil
                first.cancel()
            }
            if message == "Waiting for the paired iPad to authenticate" { canRetry = true }
        }
        listener.start(onInvitation: { _ in failed = "A paired-only listener emitted an initial invitation." },
                       onReady: { macLink = $0 }, onError: { failed = $0 })
        defer { listener.stop() }
        while !offered && failed == nil { try await Task.sleep(for: .milliseconds(5)) }
        let offer: @MainActor () -> LivePairOffer = {
            guard let ticket = listener.invitationForRememberedPeer() else { return .waiting }
            return LivePairOffer(runID: run, invitation: ticket.text)
        }
        let waiting = try await reconnect(mac: mac, pad: pad, makeOffer: offer)
        try require(waiting.invitation == nil, "A pair without display consent received an invitation")
        granted = true
        var previous: String?
        for iteration in 0..<2 {
            let reply = try await reconnect(mac: mac, pad: pad, makeOffer: offer)
            guard reply.runID == run, let text = reply.invitation, text != previous else { throw LivePairWire.invalid }
            previous = text
            let invitation = try ProbeInvitation.parse(text)
            if iteration == 0 {
                // A legitimate paired client can drop its connection during TLS and retry before the original deadline.
                let first = ChallengePeer.tablet(invitation, interface: .loopback) { _ in }
                interrupted = first
                LiveLink.start(first) { $0.stop() }
                while !canRetry && failed == nil { try await Task.sleep(for: .milliseconds(5)) }
                try require(canRetry && failed == nil, "An interrupted initial handshake consumed the paired offer")
            }
            var padLink: LiveLink?
            let peer = ChallengePeer.tablet(invitation, interface: .loopback) { if case .failure(let error) = $0 { failed = error.description } }
            LiveLink.start(peer) { padLink = $0 }
            while (padLink == nil || macLink == nil) && failed == nil { try await Task.sleep(for: .milliseconds(5)) }
            guard failed == nil else { throw ProbeFailure(failed ?? "Media handshake failed") }
            if iteration == 0 {
                try require(listener.beginResumeWindow(), "Media pause failed")
                padLink?.stop()
                macLink = nil
                try await Task.sleep(for: fullMinute ? .seconds(62) : .milliseconds(300))
            } else { padLink?.stop() }
        }
        listener.stop()
        try require(listener.invitationForRememberedPeer() == nil, "Stop still issued invitations")
        print("PASS fresh TLS invitation requires a selected display; same grant reconnected after ticket expiry; Stop revoked sharing")
    }
}
