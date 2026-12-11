import Foundation
import Network

/// A single authenticated TLS stream carries both directions. Each record has a
/// one-byte type, a four-byte big-endian payload length, and exactly that many bytes.
@MainActor
final class LiveLink {
    var onMessage: ((UInt8, Data) -> Void)?
    var onClose: ((String) -> Void)?

    private let connection: NWConnection
    private let role: ChallengePeer.Role
    private var reading = false
    private var closed = false
    private var sending = false
    private var pending = [UInt8: Data]()
    private var pendingOrder = [UInt8]()
    private var receiveBuffer = Data()
    private var timer: DispatchSourceTimer?
    private var lastReceived = ContinuousClock.now

    private init(authenticated connection: NWConnection, role: ChallengePeer.Role) {
        self.connection = connection
        self.role = role
    }

    deinit { connection.cancel() }

    @discardableResult
    static func connect(invitation: ProbeInvitation, onReady: @escaping (LiveLink) -> Void,
                        onError: @escaping (String) -> Void) -> ChallengePeer {
        let peer = ChallengePeer.tablet(invitation, interface: invitation.usesBonjour ? nil : .wifi) { result in
            if case .failure(let error) = result { onError(error.description) }
        }
        return start(peer, onReady: onReady)
    }

    @discardableResult
    static func start(_ peer: ChallengePeer, onReady: @escaping (LiveLink) -> Void) -> ChallengePeer {
        peer.onAuthenticatedConnection = { onReady(LiveLink(authenticated: $0, role: $1)) }
        peer.start()
        return peer
    }

    func startReading() {
        guard !reading, !closed else { return }
        reading = true
        lastReceived = .now
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .waiting, .failed, .cancelled: self?.close("The live connection ended.")
                default: break
                }
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if self.lastReceived.duration(to: .now) >= .seconds(10) {
                    self.close("The other device stopped responding.")
                } else {
                    self.sendLatest(type: 3, data: Data())
                }
            }
        }
        self.timer = timer
        timer.resume()
        receiveHeader()
    }

    private static func valid(_ count: Int, type: UInt8, sender: ChallengePeer.Role) -> Bool {
        switch type {
        case 1: sender == .mac && (1...(2 * 1024 * 1024)).contains(count)
        case 2: sender == .iPad && (1...(512 * 1024)).contains(count)
        case 3: count == 0
        default: false
        }
    }

    /// Only a complete replacement snapshot can be queued behind the in-flight send.
    func sendLatest(type: UInt8, data: Data) {
        guard !closed, Self.valid(data.count, type: type, sender: role) else { return }
        if sending {
            if pending.updateValue(data, forKey: type) == nil { pendingOrder.append(type) }
        } else {
            send(type: type, data: data)
        }
    }

    private func send(type: UInt8, data: Data) {
        sending = true
        var headerLength = UInt32(data.count).bigEndian
        var record = Data(capacity: 5 + data.count)
        record.append(type)
        withUnsafeBytes(of: &headerLength) { record.append(contentsOf: $0) }
        record.append(data)
        connection.send(content: record, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if error != nil { self.close("The live connection could not send data."); return }
                self.sending = false
                guard !self.pendingOrder.isEmpty else { return }
                let next = self.pendingOrder.removeFirst()
                if let data = self.pending.removeValue(forKey: next) { self.send(type: next, data: data) }
            }
        })
    }

    private func receiveHeader() {
        guard !closed else { return }
        read(5) { [weak self] header in
            guard let self, let type = header.first else { return }
            let length = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
            let sender: ChallengePeer.Role = self.role == .mac ? .iPad : .mac
            guard Self.valid(length, type: type, sender: sender) else {
                self.close("The other device sent an invalid live message.")
                return
            }
            if type == 3 {
                self.lastReceived = .now
                self.receiveHeader()
            } else {
                self.read(length) { [weak self] data in
                    guard let self else { return }
                    self.lastReceived = .now
                    self.onMessage?(type, data)
                    self.receiveHeader()
                }
            }
        }
    }

    /// Bound each Network.framework read and assemble one length-checked payload.
    private func read(_ count: Int, done: @escaping @MainActor (Data) -> Void) {
        receiveBuffer = Data(capacity: count)
        readChunk(count, done: done)
    }

    private func readChunk(_ count: Int, done: @escaping @MainActor (Data) -> Void) {
        let remaining = min(count - receiveBuffer.count, 64 * 1024)
        connection.receive(minimumIncompleteLength: remaining, maximumLength: remaining) { [weak self] data, _, eof, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                guard error == nil, let data, !data.isEmpty else {
                    self.close("The other device disconnected.")
                    return
                }
                self.receiveBuffer.append(data)
                if self.receiveBuffer.count == count {
                    let bytes = self.receiveBuffer
                    self.receiveBuffer = Data()
                    done(bytes)
                } else if !eof {
                    self.readChunk(count, done: done)
                }
                if eof { self.close("The other device disconnected.") }
            }
        }
    }

    func stop() { close("Disconnected.") }

    private func close(_ reason: String) {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        timer = nil
        pending.removeAll()
        pendingOrder.removeAll()
        receiveBuffer = Data()
        connection.stateUpdateHandler = nil
        connection.cancel()
        onMessage = nil
        let notify = onClose
        onClose = nil
        notify?(reason)
    }
}
