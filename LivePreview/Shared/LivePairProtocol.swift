import Foundation
import Network

@MainActor
enum LivePairProtocol {
    static func greeting(on connection: NWConnection) async throws -> LivePairGreeting {
        let data = try await LivePairWire.expect(.hello, on: connection)
        let hello = try JSONDecoder().decode(LivePairGreeting.self, from: data)
        guard hello.challenge.count == 32 else { throw LivePairWire.invalid }
        return hello
    }

    static func enrollPad(on connection: NWConnection, name: String,
                          enter: (String) async -> String?, matched: (String) -> Void,
                          stage: (LivePairRecord) throws -> Void, remember: (LivePairRecord) throws -> Void) async throws {
        let exchange = LivePairExchange(.pad, name: name)
        try await LivePairWire.send(.enroll, exchange.commitment, on: connection)
        let commitment = try await LivePairWire.expect(.commitment, on: connection)
        guard commitment.count == 32 else { throw LivePairWire.invalid }
        try await LivePairWire.send(.opening, exchange.opening, on: connection)
        let session = try exchange.verify(commitment: commitment, opening: await LivePairWire.expect(.opening, on: connection))
        guard let input = await enter(session.peerName) else { throw CancellationError() }
        guard session.accepts(input) else { throw ProbeFailure("That code did not match. Start pairing again for a new code.") }
        try Task.checkCancellation()
        matched(session.digits)
        try await LivePairWire.send(.confirmed, session.seal(Data(), label: "iPad compared"), on: connection)
        let secret = try session.open(await LivePairWire.expect(.prepared, on: connection), label: "Mac prepared")
        guard secret.count == 32 else { throw LivePairWire.invalid }
        try Task.checkCancellation()
        let record = LivePairRecord(name: session.peerName, secret: secret)
        try stage(record)
        try await LivePairWire.send(.stored, session.seal(Data(), label: "iPad stored"), on: connection)
        guard try session.open(await LivePairWire.expect(.approved, on: connection), label: "Mac approved").isEmpty else {
            throw LivePairWire.invalid
        }
        try Task.checkCancellation()
        try remember(record)
    }

    static func enrollMac(on connection: NWConnection, name: String, commitment: Data,
                          showCode: (String, String) -> Void, approve: (String, String) async -> Bool,
                          remember: (LivePairRecord) throws -> Void) async throws {
        guard commitment.count == 32 else { throw LivePairWire.invalid }
        let exchange = LivePairExchange(.mac, name: name)
        try await LivePairWire.send(.commitment, exchange.commitment, on: connection)
        let opening = try await LivePairWire.expect(.opening, on: connection)
        let session = try exchange.verify(commitment: commitment, opening: opening)
        try await LivePairWire.send(.opening, exchange.opening, on: connection)
        showCode(session.digits, session.peerName)
        guard try session.open(await LivePairWire.expect(.confirmed, on: connection), label: "iPad compared").isEmpty else {
            throw LivePairWire.invalid
        }
        guard await approve(session.digits, session.peerName) else { throw CancellationError() }
        try Task.checkCancellation()
        let record = LivePairRecord(name: session.peerName, secret: ProbeInvitation.randomBytes())
        try await LivePairWire.send(.prepared, session.seal(record.secret, label: "Mac prepared"), on: connection)
        guard try session.open(await LivePairWire.expect(.stored, on: connection), label: "iPad stored").isEmpty else {
            throw LivePairWire.invalid
        }
        try Task.checkCancellation()
        try remember(record)
        try await LivePairWire.send(.approved, session.seal(Data(), label: "Mac approved"), on: connection)
    }

    static func request(on connection: NWConnection, peer: LivePairRecord, greeting: LivePairGreeting,
                        request: LivePairRequest) async throws -> LivePairOffer {
        let nonce = ProbeInvitation.randomBytes()
        let session = try LivePairSession.returning(peer, greeting: greeting, nonce: nonce)
        let bytes = try session.seal(JSONEncoder().encode(request), label: "iPad request")
        try await LivePairWire.send(.reconnect, nonce + bytes, on: connection)
        let answer = try session.open(await LivePairWire.expect(.offer, on: connection), label: "Mac invitation")
        return try JSONDecoder().decode(LivePairOffer.self, from: answer)
    }

    static func answer(on connection: NWConnection, payload: Data, peer: LivePairRecord, greeting: LivePairGreeting,
                       offer: (LivePairRequest) -> LivePairOffer) async throws {
        guard payload.count > 32 else { throw LivePairWire.invalid }
        let session = try LivePairSession.returning(peer, greeting: greeting, nonce: Data(payload.prefix(32)))
        let clear = try session.open(Data(payload.dropFirst(32)), label: "iPad request")
        let request = try JSONDecoder().decode(LivePairRequest.self, from: clear)
        // Display permission is sampled only after the challenge-bound request authenticates.
        let result = try session.seal(JSONEncoder().encode(offer(request)), label: "Mac invitation")
        try await LivePairWire.send(.offer, result, on: connection)
    }
}
