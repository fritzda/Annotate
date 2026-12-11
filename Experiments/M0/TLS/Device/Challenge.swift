import CryptoKit
import Foundation
import Network

struct ProbeInvitation {
    enum Destination: Equatable {
        case address(IPv4Address)
        case bonjour(UUID)
        case cable(UUID)
        case bluetooth(UUID)
    }
    static let cablePort: NWEndpoint.Port = 52570
    static let bluetoothPort: NWEndpoint.Port = 52572
    let destination: Destination
    let port: NWEndpoint.Port
    let pin: Data
    let token: Data

    init(destination: Destination, port: NWEndpoint.Port, pin: Data, token: Data) {
        self.destination = destination
        self.port = port
        self.pin = pin
        self.token = token
    }

    init(address: IPv4Address, port: NWEndpoint.Port, pin: Data, token: Data) {
        self.init(destination: .address(address), port: port, pin: pin, token: token)
    }

    var usesBonjour: Bool {
        if case .bonjour = destination { return true }
        return false
    }

    var usesCable: Bool {
        if case .cable = destination { return true }
        return false
    }

    var usesBluetooth: Bool {
        if case .bluetooth = destination { return true }
        return false
    }

    var endpoint: NWEndpoint {
        switch destination {
        case .address(let address):
            .hostPort(host: .ipv4(address), port: port)
        case .bonjour(let instance):
            .service(name: instance.uuidString.lowercased(), type: FixtureTLS.liveServiceType,
                     domain: "local.", interface: nil)
        case .cable:
            .hostPort(host: .ipv4(.loopback), port: Self.cablePort)
        case .bluetooth:
            .hostPort(host: .ipv4(.loopback), port: Self.bluetoothPort)
        }
    }

    static func randomBytes() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func isPrivateLAN(_ address: IPv4Address) -> Bool {
        let octets = Array(address.rawValue)
        return address.isLinkLocal || octets[0] == 10 ||
            (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168)
    }

    var text: String {
        let route: [String]
        switch destination {
        case .address(let address): route = ["M0TLS1", address.rawValue.map(String.init).joined(separator: ".")]
        case .bonjour(let name): route = ["LIVEP2P1", name.uuidString.lowercased()]
        case .cable(let id): route = ["LIVEUSB1", id.uuidString.lowercased()]
        case .bluetooth(let id): route = ["LIVEBLE1", id.uuidString.lowercased()]
        }
        return (route + [String(port.rawValue), pin.base64EncodedString(), token.base64EncodedString()]).joined(separator: "|")
    }

    static func parse(_ input: String) throws -> Self {
        guard input.utf8.count < 200 else { throw ProbeFailure("Invitation is too long.") }
        let fields = input.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
        guard fields.count == 5,
              let value = UInt16(fields[2]), value > 0, let port = NWEndpoint.Port(rawValue: value),
              let pin = Data(base64Encoded: fields[3]), pin.count == 32,
              let token = Data(base64Encoded: fields[4]), token.count == 32
        else { throw ProbeFailure("Enter the complete private invitation from the Mac.") }
        switch fields[0] {
        case "M0TLS1":
            guard let address = IPv4Address(fields[1]), isPrivateLAN(address) else { break }
            return Self(address: address, port: port, pin: pin, token: token)
        case "LIVEP2P1":
            guard let id = UUID(uuidString: fields[1]), id.uuidString.lowercased() == fields[1] else { break }
            return Self(destination: .bonjour(id), port: port, pin: pin, token: token)
        case "LIVEUSB1":
            guard port == cablePort, let id = UUID(uuidString: fields[1]),
                  id.uuidString.lowercased() == fields[1] else { break }
            return Self(destination: .cable(id), port: port, pin: pin, token: token)
        case "LIVEBLE1":
            guard port == bluetoothPort, let id = UUID(uuidString: fields[1]),
                  id.uuidString.lowercased() == fields[1] else { break }
            return Self(destination: .bluetooth(id), port: port, pin: pin, token: token)
        default: break
        }
        throw ProbeFailure("Enter the complete private invitation from the Mac.")
    }
}

struct ChallengeDiagnostics: Encodable, Equatable {
    enum Stage: String, Encodable {
        case beforeTLS, waitingForLocalPermission, derivingExporter, exchangingProofs, complete
    }
    enum Failure: String, Encodable {
        case path, localPermission, tls, certificate, exporter, send, incompleteRecord, badProof, timeout, canceled
    }
    var stage = Stage.beforeTLS
    var failure: Failure?
    var networkState = "setup"
    var pathStatus = "unobserved"
    var unsatisfiedReason = "unobserved"
    var usesWiFi: Bool?
    var usesEthernet: Bool?
    var sawLocalNetworkDenied = false
    var pinCheck = "notReached"
    var record = "none"
    var errorDomain: String?
    var errorCode: Int?

    mutating func observe(_ path: NWPath?) {
        guard let path else { return }
        switch path.status {
        case .satisfied: pathStatus = "satisfied"
        case .unsatisfied: pathStatus = "unsatisfied"
        case .requiresConnection: pathStatus = "requiresConnection"
        @unknown default: pathStatus = "unknown"
        }
        usesWiFi = path.usesInterfaceType(.wifi)
        usesEthernet = path.usesInterfaceType(.wiredEthernet)
        if path.status == .satisfied { unsatisfiedReason = "none"; return }
        switch path.unsatisfiedReason {
        case .localNetworkDenied: unsatisfiedReason = "localNetworkDenied"; sawLocalNetworkDenied = true
        case .wifiDenied: unsatisfiedReason = "wifiDenied"
        case .cellularDenied: unsatisfiedReason = "cellularDenied"
        case .vpnInactive: unsatisfiedReason = "vpnInactive"
        case .notAvailable: unsatisfiedReason = "notAvailable"
        @unknown default: unsatisfiedReason = "unknown"
        }
    }

    mutating func observe(_ error: NWError) {
        switch error {
        case .posix(let code): errorDomain = "POSIX"; errorCode = Int(code.rawValue)
        case .tls(let code): errorDomain = "TLS"; errorCode = Int(code)
        case .dns(let code): errorDomain = "DNS"; errorCode = Int(code)
        default: errorDomain = "other"; errorCode = nil
        }
    }

    var summary: String {
        let reason = failure?.rawValue ?? "none"
        let code = errorCode.map(String.init) ?? "none"
        return "stage=\(stage.rawValue) state=\(networkState) path=\(pathStatus) reason=\(unsatisfiedReason) " +
            "wifi=\(usesWiFi.map(String.init) ?? "unknown") ethernet=\(usesEthernet.map(String.init) ?? "unknown") " +
            "pin=\(pinCheck) record=\(record) failure=\(reason) error=\(errorDomain ?? "none")/\(code)"
    }
}

/// All records are exactly 32 bytes. Only the fresh nonce is sent before the tablet proves its token.
@MainActor
final class ChallengePeer {
    @MainActor private final class PinObservation {
        var status = "notReached"
        var changed: (() -> Void)?
        func update(_ value: String) { status = value; changed?() }
    }
    enum Role { case mac, iPad }
    private enum Record: String { case challenge, iPadProof, macProof, iPadAccepted, macAccepted }

    private let role: Role
    private let connection: NWConnection
    private let key: SymmetricKey
    private var report: ((Result<Void, ProbeFailure>) -> Void)?
    /// When set, the caller takes ownership of this same, proven TLS connection.
    var onAuthenticatedConnection: ((NWConnection, Role) -> Void)?
    private var completed = false
    private var binding = Data()
    private var nonce = Data()
    private var pinCheck: PinObservation?
    private var mayWaitForPermission = false
    var handshakeSeconds = 5
    private var observation = ChallengeDiagnostics()
    var onObservation: ((ChallengeDiagnostics) -> Void)?
    private var lastReported: ChallengeDiagnostics?
    var diagnostics: ChallengeDiagnostics {
        var copy = observation
        copy.pinCheck = pinCheck?.status ?? "serverIdentity"
        return copy
    }
    var pinnedLeafVerified: Bool { pinCheck?.status == PinCheck.accepted.rawValue }
    var tls13ExporterVerified: Bool { binding.count == 32 }

    init(role: Role, connection: NWConnection, token: Data, report: @escaping (Result<Void, ProbeFailure>) -> Void) {
        self.role = role
        self.connection = connection
        self.key = SymmetricKey(data: token)
        self.report = report
    }

    static func tablet(_ invitation: ProbeInvitation, interface: NWInterface.InterfaceType?,
                       report: @escaping (Result<Void, ProbeFailure>) -> Void) -> ChallengePeer {
        let check = PinObservation()
        let connection = FixtureTLS.client(to: invitation.endpoint, pin: invitation.pin, interface: interface,
                                           peerToPeer: invitation.usesBonjour, verifying: {
            MainActor.assumeIsolated { check.update("evaluating") }
        }) { verdict in
            MainActor.assumeIsolated { check.update(verdict.rawValue) }
        }
        let peer = ChallengePeer(role: .iPad, connection: connection, token: invitation.token, report: report)
        peer.pinCheck = check
        peer.mayWaitForPermission = interface == .wifi || invitation.usesBonjour
        if invitation.usesBluetooth { peer.handshakeSeconds = 18 }
        check.changed = { [weak peer] in peer?.publish() }
        return peer
    }

    private func publish() {
        let event = diagnostics
        guard lastReported != event else { return }
        lastReported = event
        onObservation?(event)
    }

    func start() {
        guard !completed else { return }
        connection.pathUpdateHandler = { [self] path in
            MainActor.assumeIsolated {
                guard !completed else { return }
                observation.observe(path)
                publish()
            }
        }
        connection.stateUpdateHandler = { [self] state in
            MainActor.assumeIsolated {
                guard !completed else { return }
                observation.observe(connection.currentPath)
                switch state {
                case .ready:
                    observation.networkState = "ready"
                    observation.stage = .derivingExporter
                    do {
                        binding = try FixtureTLS.binding(connection).bytes
                        if role == .iPad && !pinnedLeafVerified {
                            reject(.certificate, "Missing pinned certificate verification."); return
                        }
                        observation.stage = .exchangingProofs
                        if mayWaitForPermission { deadline(seconds: 5) }
                        if role == .mac {
                            nonce = ProbeInvitation.randomBytes()
                            send(nonce, then: .iPadProof)
                        } else { receive(.challenge) }
                    } catch { reject(.exporter, String(describing: error)) }
                case .waiting(let error):
                    observation.networkState = "waiting"
                    observation.observe(error)
                    if mayWaitForPermission, binding.isEmpty,
                       connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        observation.stage = .waitingForLocalPermission
                    } else { failedConnection(error) }
                case .failed(let error):
                    observation.networkState = "failed"; observation.observe(error); failedConnection(error)
                case .cancelled:
                    reject(.canceled, "Connection canceled.")
                case .preparing: observation.networkState = "preparing"; observation.stage = .beforeTLS
                case .setup: observation.networkState = "setup"
                default: break
                }
                if !completed { publish() }
            }
        }
        connection.start(queue: .main)
        deadline(seconds: mayWaitForPermission ? 60 : handshakeSeconds)
    }

    private func deadline(seconds: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { [weak self] in
            guard let self, !self.completed else { return }
            self.observation.observe(self.connection.currentPath)
            let denied = self.observation.unsatisfiedReason == "localNetworkDenied"
            self.reject(denied ? .localPermission : .timeout, denied ? "Local Network access is pending or denied." : "Connection deadline reached.")
        }
    }

    private func failedConnection(_ error: NWError) {
        let kind: ChallengeDiagnostics.Failure
        if pinCheck?.status == PinCheck.mismatchedPin.rawValue || pinCheck?.status == PinCheck.invalidCertificate.rawValue {
            kind = .certificate
        } else if observation.unsatisfiedReason == "localNetworkDenied" { kind = .localPermission }
        else if case .tls = error { kind = .tls } else { kind = .path }
        reject(kind, "TLS connection failed (\(error)).")
    }

    private func reject(_ kind: ChallengeDiagnostics.Failure, _ text: String) {
        guard !completed else { return }
        observation.failure = kind
        finish(.failure(ProbeFailure(text)))
    }

    func cancel() { reject(.canceled, "Probe canceled.") }

    private func input(for record: Record) -> Data {
        Data("M0-TLS-v1/\(record.rawValue)\0".utf8) + nonce + binding
    }

    private func sendProof(_ record: Record, then next: Record?) {
        observation.record = "send-\(record.rawValue)"
        publish()
        send(Data(HMAC<SHA256>.authenticationCode(for: input(for: record), using: key)), then: next)
    }

    private func send(_ bytes: Data, then next: Record?) {
        connection.send(content: bytes, completion: .contentProcessed { [self] error in
            MainActor.assumeIsolated {
                guard !completed else { return }
                if let error { observation.observe(error); reject(.send, "Send failed (\(error))."); return }
                if let next { receive(next) } else { finish(.success(())) }
            }
        })
    }

    private func receive(_ record: Record) {
        observation.record = "receive-\(record.rawValue)"
        publish()
        connection.receive(minimumIncompleteLength: 32, maximumLength: 32) { [self] data, _, _, error in
            MainActor.assumeIsolated {
                guard !completed else { return }
                guard error == nil, let data, data.count == 32 else {
                    if let error { observation.observe(error) }
                    reject(.incompleteRecord, "Peer closed before the expected record."); return
                }
                if record == .challenge {
                    nonce = data
                    sendProof(.iPadProof, then: .macProof)
                    return
                }
                guard HMAC<SHA256>.isValidAuthenticationCode(data, authenticating: input(for: record), using: key) else {
                    reject(.badProof, "Peer proof did not match."); return
                }
                switch record {
                case .iPadProof: sendProof(.macProof, then: .iPadAccepted)
                case .macProof: sendProof(.iPadAccepted, then: .macAccepted)
                case .iPadAccepted: sendProof(.macAccepted, then: nil)
                case .macAccepted: finish(.success(()))
                case .challenge: break
                }
            }
        }
    }

    private func finish(_ result: Result<Void, ProbeFailure>) {
        guard !completed else { return }
        completed = true
        if case .success = result { observation.stage = .complete }
        publish()
        connection.stateUpdateHandler = nil
        connection.pathUpdateHandler = nil
        onObservation = nil
        let handoff = onAuthenticatedConnection
        onAuthenticatedConnection = nil
        let notify = report
        report = nil
        if case .success = result, let handoff {
            handoff(connection, role)
        } else {
            connection.cancel()
        }
        notify?(result)
    }
}
