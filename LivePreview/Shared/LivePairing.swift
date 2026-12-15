import CryptoKit
import Foundation
import Network

/// One remembered device per app. Only this high-entropy key is used on later visits.
struct LivePairRecord: Codable, Equatable {
    let name: String
    let secret: Data

    func discoveryTag(_ instance: UUID) -> String {
        let bytes = Data(("Annotate discovery 1 " + instance.uuidString).utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: bytes, using: SymmetricKey(data: secret)).prefix(16))
            .base64EncodedString()
    }
}

enum LiveDevelopmentInvitations {
    static var enabled: Bool {
#if ANNOTATE_DEVELOPMENT_INVITATIONS
        CommandLine.arguments.contains("--development-invitations")
#else
        false
#endif
    }
}

/// The chosen peer is captured with the display grant. Replacing or forgetting it retires the grant.
struct LiveSharePeer {
    private let record: LivePairRecord?

    init?(_ record: LivePairRecord?, allowDevelopmentFiles: Bool = LiveDevelopmentInvitations.enabled) {
        if let record {
            guard record.secret.count == 32 else { return nil }
        } else {
#if ANNOTATE_DEVELOPMENT_INVITATIONS
            guard allowDevelopmentFiles else { return nil }
#else
            return nil
#endif
        }
        self.record = record
    }

    var isRemembered: Bool { record != nil }
    func permits(_ current: LivePairRecord?) -> Bool { record == current }
}

struct LiveEnrollmentWindow {
    private(set) var deadline: ContinuousClock.Instant?

    mutating func open(at now: ContinuousClock.Instant = .now) {
        deadline = now.advanced(by: .seconds(90))
    }

    mutating func close() { deadline = nil }

    func isOpen(at now: ContinuousClock.Instant = .now) -> Bool {
        deadline.map { now < $0 } ?? false
    }
}

struct LivePairBeacon: Codable {
    static let service = "_annotatepair._tcp"
    static let publicName = "Annotate Mac"
    let instance: UUID
    let name: String
    let request: Bool
    let tag: String

    static func displayName(_ value: String) -> String {
        let printable = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) &&
            !CharacterSet.illegalCharacters.contains($0) && $0.properties.generalCategory != .format }
        let clean = String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(clean.prefix(32).unicodeScalars.prefix(40))
    }

    var txt: NWTXTRecord { NWTXTRecord(["name": name, "request": request ? "1" : "0", "tag": tag]) }

    init(instance: UUID, request: Bool, record: LivePairRecord?) {
        self.instance = instance
        self.name = Self.publicName
        self.request = request
        tag = record?.discoveryTag(instance) ?? ""
    }

    init?(result: NWBrowser.Result) {
        guard case .service(let id, _, _, _) = result.endpoint, let instance = UUID(uuidString: id),
              case .bonjour(let txt) = result.metadata else { return nil }
        self.instance = instance
        self.name = Self.publicName
        request = txt["request"] == "1"
        tag = txt["tag"] ?? ""
    }
}

struct LivePairGreeting: Codable {
    let beacon: LivePairBeacon
    let challenge: Data
}

struct LivePairOffer: Codable {
    let runID: UUID?
    let invitation: String?
    var automatic: Bool? = nil
    var unavailableLane: LiveSetupLane? = nil
    static let waiting = Self(runID: nil, invitation: nil)
}

struct LivePairRequest: Codable {
    let askToShare: Bool
    let stoppedRun: UUID?
    var routeHint: LivePairRouteHint? = nil

    /// The Mac knows which listener carried the authenticated request, including requests from older clients.
    func received(on lane: LiveSetupLane) -> Self {
        Self(askToShare: askToShare, stoppedRun: stoppedRun,
             routeHint: LivePairRouteHint(lane: lane, session: routeHint?.session,
                                          failedRun: routeHint?.failedRun, failed: routeHint?.failed ?? []))
    }
}

/// Both peers send a binding, hiding commitment before either opens its public key and random nonce.
/// The six digits authenticate this exchange through the two physical screens.
struct LivePairExchange {
    enum Role: UInt8 { case mac = 1, pad = 2 }
    private static let domain = Data("Annotate numeric comparison v1".utf8)
    private let role: Role
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let nonce = ProbeInvitation.randomBytes()
    private let name: String

    init(_ role: Role, name: String) {
        self.role = role
        self.name = LivePairBeacon.displayName(name)
    }

    var opening: Data { privateKey.publicKey.rawRepresentation + nonce + Data(name.utf8) }
    var commitment: Data { Self.commit(role, opening) }

    private static func commit(_ role: Role, _ opening: Data) -> Data {
        Data(SHA256.hash(data: domain + Data([role.rawValue]) + opening))
    }

    func verify(commitment otherCommitment: Data, opening other: Data) throws -> LivePairSession {
        let opposite: Role = role == .mac ? .pad : .mac
        guard (64...224).contains(other.count), otherCommitment.count == 32,
              otherCommitment == Self.commit(opposite, other),
              let peerName = String(data: other.dropFirst(64), encoding: .utf8),
              peerName == LivePairBeacon.displayName(peerName) else { throw LivePairWire.invalid }
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: other.prefix(32))
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: key)
        let transcript = role == .mac ? commitment + otherCommitment : otherCommitment + commitment
        let session = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
            sharedInfo: Self.domain, outputByteCount: 32)
        return LivePairSession(key: session, peerName: peerName, transcript: transcript)
    }
}

struct LivePairSession {
    let key: SymmetricKey
    let peerName: String
    let transcript: Data

    var digits: String {
        let bytes = HMAC<SHA256>.authenticationCode(for: Data("comparison".utf8), using: key)
        let value = bytes.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return String(format: "%06llu", value % 1_000_000)
    }

    func accepts(_ userInput: String) -> Bool { userInput == digits }

    func seal(_ data: Data, label: String) throws -> Data {
        try ChaChaPoly.seal(data, using: key, authenticating: transcript + Data(label.utf8)).combined
    }

    func open(_ data: Data, label: String) throws -> Data {
        try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: key,
                            authenticating: transcript + Data(label.utf8))
    }

    static func returning(_ peer: LivePairRecord, greeting: LivePairGreeting, nonce: Data) throws -> Self {
        guard peer.secret.count == 32, greeting.challenge.count == 32, nonce.count == 32,
              peer.discoveryTag(greeting.beacon.instance) == greeting.beacon.tag else { throw LivePairWire.invalid }
        let binding = Data(greeting.beacon.instance.uuidString.utf8) + greeting.challenge + nonce
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: peer.secret), salt: binding,
            info: Data("Annotate remembered reconnect v1".utf8), outputByteCount: 32)
        return Self(key: key, peerName: peer.name, transcript: binding)
    }
}

enum LivePairWire {
    enum Kind: UInt8 {
        case hello = 1, inspect, enroll, commitment, opening, confirmed, prepared, stored, approved, reconnect, offer
    }

    static var invalid: ProbeFailure { ProbeFailure("Device pairing could not be verified.") }

    static func send(_ kind: Kind, _ payload: Data = Data(), on connection: NWConnection) async throws {
        guard payload.count < 4096 else { throw invalid }
        let count = payload.count + 1
        try await LiveCableIO.send(Data([UInt8(count >> 8), UInt8(count & 255), kind.rawValue]) + payload, to: connection)
    }

    static func receive(_ connection: NWConnection) async throws -> (Kind, Data) {
        let header = try await LiveCableIO.read(connection, count: 2)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...4096).contains(length) else { throw invalid }
        let message = try await LiveCableIO.read(connection, count: length)
        guard let first = message.first, let kind = Kind(rawValue: first) else { throw invalid }
        return (kind, Data(message.dropFirst()))
    }

    static func expect(_ kind: Kind, on connection: NWConnection) async throws -> Data {
        let (received, data) = try await receive(connection)
        guard received == kind else { throw invalid }
        return data
    }
}

struct LivePairAttempts {
    private var recent = [ContinuousClock.Instant]()
    mutating func allow(at now: ContinuousClock.Instant = .now) -> Bool {
        recent.removeAll { $0.duration(to: now) >= .seconds(60) }
        guard recent.count < 3 else { return false }
        recent.append(now)
        return true
    }
}

/// The Mac binds the setup lane to its listener after authenticating the iPad.
enum LiveSetupLane: String, Codable, CaseIterable {
    case cable, wifi, bluetooth

    var paths: [LiveMediaRoute] {
        switch self {
        case .cable: [.cable]
        case .wifi: [.local, .nearby]
        case .bluetooth: [.bluetooth]
        }
    }

    var priority: Int { paths[0].priority }

    /// Keep the established lane and potential upgrades. A lost link restores every user-allowed lane.
    func shouldDiscover(whileHealthy route: LiveMediaRoute?) -> Bool {
        route.map { priority <= $0.priority } ?? true
    }
}

enum LiveMediaRoute: String, Codable, CaseIterable {
    case cable, local, nearby, bluetooth

    var priority: Int {
        switch self {
        case .cable: 0
        case .local, .nearby: 1
        case .bluetooth: 2
        }
    }

    init(_ invitation: ProbeInvitation) {
        switch invitation.destination {
        case .address: self = .local
        case .bonjour: self = .nearby
        case .cable: self = .cable
        case .bluetooth: self = .bluetooth
        }
    }
}

struct LivePairRouteHint: Codable {
    let lane: LiveSetupLane
    let session: UUID?
    let failedRun: UUID?
    let failed: [LiveMediaRoute]

    func choices(for run: UUID, suppressed: Set<LiveMediaRoute>, cableAvailable: Bool) -> [LiveMediaRoute] {
        let unavailable = suppressed.union(run == failedRun ? Set(failed) : [])
        return lane.paths.filter { !unavailable.contains($0) && ($0 != .cable || cableAvailable) }
    }
}

/// Protect a single initial proof from overlapping authenticated setup requests.
struct LivePendingRouteOffer {
    enum Decision { case proceed, wait, reuse }
    let run: UUID
    let path: LiveMediaRoute
    let issued: Bool
    let deadline: ContinuousClock.Instant

    init(run: UUID, path: LiveMediaRoute, issued: Bool, now: ContinuousClock.Instant = .now) {
        self.run = run
        self.path = path
        self.issued = issued
        deadline = now.advanced(by: .seconds(issued ? 30 : 12))
    }

    func decision(for preferred: LiveMediaRoute, in id: UUID, now: ContinuousClock.Instant = .now) -> Decision {
        guard run == id, now < deadline else { return .proceed }
        if preferred == path { return issued ? .reuse : .proceed }
        return !issued && preferred.priority < path.priority ? .proceed : .wait
    }

    func reportedFailed(by hint: LivePairRouteHint) -> Bool {
        hint.failedRun == run && hint.failed.contains(path)
    }
}

/// A broken route may recover; suppress repeated failed dials only for this share.
struct LiveRouteFailures {
    private(set) var run: UUID?
    private var retry = [LiveMediaRoute: ContinuousClock.Instant]()

    mutating func record(_ path: LiveMediaRoute, run: UUID, now: ContinuousClock.Instant = .now) {
        if self.run != run { retry.removeAll(); self.run = run }
        retry[path] = now.advanced(by: .seconds(path == .bluetooth ? 60 : 20))
    }

    func suppressed(for id: UUID?, now: ContinuousClock.Instant = .now) -> Set<LiveMediaRoute> {
        guard run == id else { return [] }
        return Set(retry.compactMap { path, deadline in deadline > now ? path : nil })
    }
}
