import Darwin
import Foundation
import Network
import SystemConfiguration

struct HostInterface {
    let address: IPv4Address
    let type: NWInterface.InterfaceType
    static let loopback = HostInterface(address: .loopback, type: .loopback)

    static func localLAN(named name: String) throws -> Self {
        let hardware = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        guard let selected = hardware.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }),
              let medium = SCNetworkInterfaceGetInterfaceType(selected) else {
            throw ProbeFailure("Unknown hardware interface.")
        }
        let type: NWInterface.InterfaceType
        if medium == kSCNetworkInterfaceTypeIEEE80211 { type = .wifi }
        else if medium == kSCNetworkInterfaceTypeEthernet { type = .wiredEthernet }
        else { throw ProbeFailure("Select a Wi-Fi or Ethernet interface.") }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw ProbeFailure("Cannot inspect the selected interface.") }
        defer { freeifaddrs(first) }
        var addresses = Set<IPv4Address>()
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let info = entry.pointee
            guard String(cString: info.ifa_name) == name, (info.ifa_flags & UInt32(IFF_UP)) != 0,
                  let socketAddress = info.ifa_addr, socketAddress.pointee.sa_family == AF_INET else { continue }
            var raw = UnsafeRawPointer(socketAddress).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            if let address = withUnsafeBytes(of: &raw, { IPv4Address(Data($0)) }), ProbeInvitation.isPrivateLAN(address) {
                addresses.insert(address)
            }
        }
        guard addresses.count == 1, let address = addresses.first else {
            throw ProbeFailure("The interface needs one unambiguous private or link-local IPv4 address.")
        }
        return Self(address: address, type: type)
    }
}

@MainActor
private final class DeviceHost {
    private let listener: NWListener
    private let token = ProbeInvitation.randomBytes()
    private let fixture: FixtureIdentity
    private let interface: HostInterface
    private let trace: ((String) -> Void)?
    private var peer: ChallengePeer?
    private var finished = false

    init(_ fixture: FixtureIdentity, _ interface: HostInterface, trace: ((String) -> Void)? = nil) throws {
        self.fixture = fixture
        self.interface = interface
        self.trace = trace
        self.listener = try FixtureTLS.listener(identity: fixture.identity, address: interface.address, interface: interface.type)
    }

    func run(ready: @escaping @MainActor (ProbeInvitation) -> Void,
             done: @escaping @MainActor (Result<Void, ProbeFailure>) -> Void) {
        let finish: @MainActor @Sendable (Result<Void, ProbeFailure>) -> Void = { [self] result in
            guard !finished else { return }
            finished = true
            listener.cancel()
            done(result)
        }
        listener.stateUpdateHandler = { [self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    guard let port = listener.port else { finish(.failure(ProbeFailure("Missing listener port."))); return }
                    trace?("listener ready on the selected local link")
                    ready(ProbeInvitation(address: interface.address, port: port, pin: fixture.pin, token: token))
                case .failed(let error): finish(.failure(ProbeFailure("Listener failed (\(error)).")))
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [self] connection in
            MainActor.assumeIsolated {
                guard peer == nil, !finished else { connection.cancel(); return }
                trace?("received one candidate connection; starting its TLS handshake")
                listener.cancel()  // The first candidate consumes the single-use invitation.
                let session = ChallengePeer(role: .mac, connection: connection, token: token, report: finish)
                peer = session
                session.onObservation = { [weak self] event in self?.trace?(event.summary) }
                session.start()
            }
        }
        listener.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
            if let self, self.peer == nil { finish(.failure(ProbeFailure("Invitation expired."))) }
        }
    }
}

@MainActor
enum DeviceMode {
    private static func privateInvitationFile(_ invitation: ProbeInvitation, at requested: URL? = nil) throws -> URL {
        let fd: Int32
        let url: URL
        if let requested {
            url = requested
            fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        } else {
            let template = FileManager.default.temporaryDirectory.appendingPathComponent("m0-tls-invitation.XXXXXX").path
            var path = Array(template.utf8CString)
            fd = mkstemp(&path)
            url = URL(fileURLWithPath: String(decoding: path.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self))
        }
        guard fd >= 0 else { throw ProbeFailure("Cannot create the private invitation file.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data((invitation.text + "\n").utf8))
            try file.close()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    static func serve(interface: String, config: String, invitationFile: URL?) throws -> Never {
        let selected = try HostInterface.localLAN(named: interface)
        let started = DispatchTime.now().uptimeNanoseconds
        let host = try DeviceHost(FixtureIdentity(config: config), selected) { message in
            let elapsed = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            FileHandle.standardOutput.write(Data("HOST +\(elapsed)ms \(message)\n".utf8))
        }
        var file: URL?
        func removeInvitation() {
            if let file { try? FileManager.default.removeItem(at: file) }
        }
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { removeInvitation(); exit(128 + number) }
            source.resume()
            return source
        }
        host.run { invitation in
            do {
                let location = try privateInvitationFile(invitation, at: invitationFile)
                file = location
                let notice = "Transfer this private invitation to TLS Probe on the iPad within three minutes.\n"
                FileHandle.standardOutput.write(Data((notice + location.path + "\n").utf8))
            } catch { fail("cannot write the private invitation") }
        } done: { outcome in
            removeInvitation()
            switch outcome {
            case .success: print("PASS the tablet proved the token and confirmed this TLS 1.3 exporter"); exit(EXIT_SUCCESS)
            case .failure(let error): fail(String(describing: error))
            }
        }
        withExtendedLifetime((host, signals)) { dispatchMain() }
    }

    static func exercise(config: String) throws -> Never {
        let fixture = try FixtureIdentity(config: config)
        try checkPrivateInvitation(pin: fixture.pin)
        @MainActor func run(wrongToken: Bool) throws {
            let host = try DeviceHost(fixture, .loopback)
            var hostResult: Result<Void, ProbeFailure>?
            var clientResult: Result<Void, ProbeFailure>?
            func check() {
                guard let hostResult, let clientResult else { return }
                switch (wrongToken, hostResult, clientResult) {
                case (false, .success, .success):
                    print("PASS device challenge and mutual exporter confirmation over loopback")
                    do { try run(wrongToken: true) } catch { fail(String(describing: error)) }
                case (true, .failure(let hostError), .failure) where hostError.description == "Peer proof did not match.":
                    print("PASS wrong invitation token rejected before peer confirmation"); exit(EXIT_SUCCESS)
                default: fail("unexpected device challenge result")
                }
            }
            host.run { invitation in
                var token = invitation.token
                if wrongToken { token[0] ^= 1 }
                let test = ProbeInvitation(address: .loopback, port: invitation.port, pin: invitation.pin, token: token)
                let client = ChallengePeer.tablet(test, interface: .loopback) { clientResult = $0; check() }
                client.start()
            } done: { hostResult = $0; check() }
        }
        try run(wrongToken: false)
        dispatchMain()
    }

    private static func checkPrivateInvitation(pin: Data) throws {
        // Exercise the handoff format without connecting to this example address.
        let example = ProbeInvitation(address: IPv4Address("192.168.1.2")!, port: 12345,
                                      pin: pin, token: ProbeInvitation.randomBytes())
        let url = try privateInvitationFile(example)
        defer { try? FileManager.default.removeItem(at: url) }
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        let restored = try ProbeInvitation.parse(String(contentsOf: url, encoding: .utf8))
        guard permissions?.intValue == 0o600, example.text == restored.text else {
            throw ProbeFailure("Private invitation permissions or contents did not round-trip.")
        }
        let loopbackText = ProbeInvitation(address: .loopback, port: example.port, pin: pin, token: example.token).text
        guard (try? ProbeInvitation.parse(loopbackText)) == nil else { throw ProbeFailure("Unexpected device address.") }
        print("PASS device invitation round-tripped through a private mode-0600 file")
    }
}
