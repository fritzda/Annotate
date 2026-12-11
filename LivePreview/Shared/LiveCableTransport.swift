import Foundation
import Network

/// The cable service has two fixed application lanes. A peer never supplies a dial-out address or port.
enum LiveCableLane: UInt8, CaseIterable, Sendable {
    case control = 1, pairing = 2
    static let devicePort: NWEndpoint.Port = 52569
    var localPort: NWEndpoint.Port { self == .control ? ProbeInvitation.cablePort : 52571 }

    func offer(session: UUID) -> Data {
        var bytes = session.uuid
        return Data([0x41, 0x4E, 0x43, 1, rawValue]) + withUnsafeBytes(of: &bytes) { Data($0) }
    }

    static func parseOffer(_ data: Data) -> (lane: Self, session: UUID)? {
        guard data.count == 21, data.prefix(4) == Data([0x41, 0x4E, 0x43, 1]),
              let lane = Self(rawValue: data[data.startIndex + 4]) else { return nil }
        let uuid = data.suffix(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return (lane, UUID(uuid: uuid))
    }
}

enum LiveCableIO {
    static func loopback(_ port: NWEndpoint.Port) -> NWEndpoint {
        .hostPort(host: .ipv4(.loopback), port: port)
    }

    static func localListener(_ port: NWEndpoint.Port) throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = loopback(port)
        parameters.acceptLocalOnly = true
        return try NWListener(using: parameters)
    }

    static func localConnection(_ port: NWEndpoint.Port) -> NWConnection {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        return NWConnection(to: loopback(port), using: parameters)
    }

    static func start(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak connection] state in
            if case .waiting = state { connection?.cancel() }
        }
        connection.start(queue: .main)
    }

    static func read(_ connection: NWConnection, count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, data.count == count { continuation.resume(returning: data) }
                else { continuation.resume(throwing: ProbeFailure("The cable disconnected before completing a record.")) }
            }
        }
    }

    static func send(_ data: Data?, to connection: NWConnection, final: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: true,
                            completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// At most one 64 KiB write per direction is outstanding. Propagate half-closes independently.
    static func relay(_ first: NWConnection, _ second: NWConnection) async throws {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await pump(first, to: second) }
                group.addTask { try await pump(second, to: first) }
                do { try await group.waitForAll() }
                catch { first.cancel(); second.cancel(); throw error }
            }
        } onCancel: { first.cancel(); second.cancel() }
    }

    private static func pump(_ source: NWConnection, to destination: NWConnection) async throws {
        do {
            while !Task.isCancelled {
                let (chunk, eof): (Data?, Bool) = try await withCheckedThrowingContinuation { continuation in
                    source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, eof, error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume(returning: (data, eof)) }
                    }
                }
                if let chunk, !chunk.isEmpty { try await send(chunk, to: destination) }
                if eof { try await send(nil, to: destination, final: true); return }
            }
            throw CancellationError()
        } catch {
            source.cancel()
            destination.cancel()
            throw error
        }
    }
}
