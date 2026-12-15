import Foundation
import Network
import Compression

/// A single authenticated TLS stream carries both directions. Each record has a
/// one-byte type, a four-byte big-endian payload length, and exactly that many bytes.
@MainActor
final class LiveLink {
    enum EndControl: UInt8 { case pause = 5, stop = 6 }
    var onMessage: ((UInt8, Data) -> Void)?
    var onClose: ((String) -> Void)?
    var onResumeInvitation: ((ProbeInvitation) -> Void)?
    var onRemoteStop: (() -> Void)?

    private let connection: NWConnection
    private let role: ChallengePeer.Role
    private var releaseTransport: (() -> Void)?
    private var reading = false
    private var closed = false
    var isOpen: Bool { !closed }
    private var sending = false
    private var ending: EndControl?
    private var sentEnd = false
    private var endDeadline: Task<Void, Never>?
    private var endCompletions = [() -> Void]()
    private struct Record {
        let type: UInt8
        let data: Data
        let ordered: Bool
    }
    private var pending: [Record] = []
    private var receiveBuffer = Data()
    private var timer: DispatchSourceTimer?
    private var lastReceived = ContinuousClock.now
    var usesBluetooth = false
    private var usesRelay: Bool { usesBluetooth || releaseTransport != nil }
    // Older peers ignore this optional JSON control and keep the original record format.
    private static let radioCapability = Data(#"{"kind":"transport.bluetoothReceipts.v1"}"#.utf8)
    private var peerSupportsReceipts = false
    private var nextSnapshotID: UInt64 = 1
    private var awaitingReceipt: UInt64?
    private var snapshotSentAt = ContinuousClock.now
    private var latestSnapshot: Data?
    private var pictureDrained: (() -> Void)?
    private(set) var radioReceiptCount = 0
    var onRadioReceipt: ((Int) -> Void)?

    private init(authenticated connection: NWConnection, role: ChallengePeer.Role) {
        self.connection = connection
        self.role = role
    }

    deinit { connection.cancel() }

    @discardableResult
    static func connect(invitation: ProbeInvitation, onReady: @escaping (LiveLink) -> Void,
                        onError: @escaping (String) -> Void) -> ChallengePeer {
        let bridged = invitation.usesCable || invitation.usesBluetooth
        let interface: NWInterface.InterfaceType? = bridged ? .loopback : (invitation.usesBonjour ? nil : .wifi)
#if os(iOS)
        let lease = bridged ? UUID() : nil
        let release: () -> Void = {
            guard let lease else { return }
            if invitation.usesBluetooth { LivePadBluetoothTransport.shared.release(lease) }
            else { LivePadCableTransport.shared.release(lease: lease) }
        }
#endif
        let peer = ChallengePeer.tablet(invitation, interface: interface) { result in
            if case .failure(let error) = result {
#if os(iOS)
                release()
#endif
                onError(error.description)
            }
        }
#if os(iOS)
        if let lease {
            let ready: (Result<Void, Error>) -> Void = { [weak peer] result in
                guard let peer else { return }
                switch result {
                case .success:
                    start(peer, releaseTransport: release) { link in
                        link.usesBluetooth = invitation.usesBluetooth
                        onReady(link)
                    }
                case .failure(let error):
                    release()
                    onError(String(describing: error))
                }
            }
            if case .bluetooth(let id) = invitation.destination {
                LivePadBluetoothTransport.shared.prepare(.control, id: id, lease: lease, completion: ready)
            } else if case .cable(let id) = invitation.destination {
                LivePadCableTransport.shared.prepare(sessionID: id, lease: lease, completion: ready)
            }
            return peer
        }
#endif
        return start(peer, onReady: onReady)
    }

    @discardableResult
    static func start(_ peer: ChallengePeer, releaseTransport: (() -> Void)? = nil,
                      onReady: @escaping (LiveLink) -> Void) -> ChallengePeer {
        peer.onAuthenticatedConnection = { connection, role in
            let link = LiveLink(authenticated: connection, role: role)
            link.releaseTransport = releaseTransport
            onReady(link)
        }
        peer.start()
        return peer
    }

    /// Observe a proven candidate until the previous connection has delivered its final drawing and pause.
    func monitorRouteCandidate(onStop: @escaping () -> Void, onWithdrawn: @escaping () -> Void) {
        onClose = { _ in onWithdrawn() }
        onMessage = { type, _ in
            switch EndControl(rawValue: type) {
            case .stop: onStop()
            case .pause: onWithdrawn()
            case nil: break
            }
        }
        startReading()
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
        if usesBluetooth { sendControl(Self.radioCapability) }
        receiveHeader()
    }

    private static func valid(_ count: Int, type: UInt8, sender: ChallengePeer.Role) -> Bool {
        switch type {
        case 1: sender == .mac && (1...(2 * 1024 * 1024 + 16)).contains(count)
        case 2: sender == .iPad && (1...(512 * 1024 + 32)).contains(count)
        case 3: count == 0
        case 4: sender == .mac && (1...200).contains(count)
        case EndControl.pause.rawValue, EndControl.stop.rawValue: sender == .iPad && count == 0
        case 7: (1...1_048_576).contains(count)
        case 8: (9...(sender == .mac ? 2 * 1024 * 1024 + 24 : 512 * 1024 + 44)).contains(count)
        case 9: count == 8
        default: false
        }
    }

    /// Replacements can coalesce until a reliable command establishes an ordering boundary.
    func sendLatest(type: UInt8, data: Data) {
        guard !closed, ending == nil, (1...3).contains(type), Self.valid(data.count, type: type, sender: role) else { return }
        if peerSupportsReceipts && type == (role == .mac ? 1 : 2) {
            latestSnapshot = data
            sendNext()
            return
        }
        enqueue(type: type, data: data, ordered: false)
    }

    /// The capture producer can replace raw frames until the previous picture drains.
    /// Bluetooth waits for its authenticated receipt. Other routes wait for the network write.
    func sendPicture(_ data: Data, whenDrained: @escaping @MainActor () -> Void) {
        guard role == .mac, !closed, ending == nil, Self.valid(data.count, type: 1, sender: role) else { return }
        pictureDrained = whenDrained
        sendLatest(type: 1, data: data)
    }

    func discardWaitingSnapshot() {
        pictureDrained = nil
        latestSnapshot = nil
        let snapshotType: UInt8 = role == .mac ? 1 : 2
        pending.removeAll { !$0.ordered && $0.type == snapshotType }
    }

    /// Selection, document commands and click transitions must arrive once, in order.
    func sendControl(_ data: Data) {
        guard !closed, ending == nil, Self.valid(data.count, type: 7, sender: role) else { return }
        if role == .iPad, peerSupportsReceipts, let preview = latestSnapshot {
            // Keep the pre-command state on its original side of a selection or visibility change.
            latestSnapshot = nil
            enqueue(type: 8, data: radioSnapshot(preview, id: 0), ordered: true)
        }
        enqueue(type: 7, data: data, ordered: true)
    }

    /// Mac cursor motion while drawing can be replaced until the next committed command.
    func sendMacInkPreview(_ data: Data) {
        guard role == .mac, !closed, ending == nil, Self.valid(data.count, type: 7, sender: role) else { return }
        enqueue(type: 7, data: data, ordered: false)
    }

    func sendInkCommit(_ data: Data) {
        guard !closed, ending == nil, Self.valid(data.count, type: 2, sender: role) else { return }
        if peerSupportsReceipts {
            latestSnapshot = nil
            enqueue(type: 8, data: radioSnapshot(data, id: 0), ordered: true)
        }
        else { enqueue(type: 2, data: data, ordered: true) }
    }

    private func enqueue(type: UInt8, data: Data, ordered: Bool) {
        guard sending else {
            send(type: type, data: data)
            return
        }
        let record = Record(type: type, data: data, ordered: ordered)
        if !ordered {
            let boundary = pending.lastIndex { $0.ordered }.map { $0 + 1 } ?? 0
            if let prior = pending[boundary...].firstIndex(where: { $0.type == type }) {
                pending.remove(at: prior)
            }
        }
        guard pending.count < 96, pending.reduce(data.count, { $0 + $1.data.count }) <= 8 * 1024 * 1024 else {
            close("The connection is too slow to deliver drawing commands.")
            return
        }
        pending.append(record)
    }

    /// The server sends the next one-use ticket before handing the link to the capture engine.
    func issue(_ invitation: ProbeInvitation, completion: @escaping @MainActor (Bool) -> Void) {
        let bytes = Data(invitation.text.utf8)
        guard !closed, !sending, Self.valid(bytes.count, type: 4, sender: role) else { completion(false); return }
        send(type: 4, data: bytes, processed: completion)
    }

    private func send(type: UInt8, data: Data, processed: (@MainActor (Bool) -> Void)? = nil) {
        sending = true
        var headerLength = UInt32(data.count).bigEndian
        var record = Data(capacity: 5 + data.count)
        record.append(type)
        withUnsafeBytes(of: &headerLength) { record.append(contentsOf: $0) }
        record.append(data)
        // A relay can still be forwarding the preceding ink when localhost accepts Pause or Stop.
        // Keep both halves open until the Mac reads that record and closes the session.
        let finishOnSend = EndControl(rawValue: type) != nil && !usesRelay
        let context: NWConnection.ContentContext = finishOnSend ? .finalMessage : .defaultMessage
        connection.send(content: record, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { processed?(false); return }
                if error != nil { self.close("The live connection could not send data."); processed?(false); return }
                self.sending = false
                if finishOnSend {
                    self.close("Disconnected.")
                } else {
                    self.sendNext()
                }
                processed?(true)
            }
        })
    }

    private func sendNext() {
        guard !sending, !closed else { return }
        if !pending.isEmpty {
            let next = pending.removeFirst()
            send(type: next.type, data: next.data)
        } else if let ending {
            guard !sentEnd else { return }
            sentEnd = true
            send(type: ending.rawValue, data: Data())
        } else if awaitingReceipt == nil, let latestSnapshot {
            self.latestSnapshot = nil
            let id = nextSnapshotID
            nextSnapshotID = id == .max ? 1 : id + 1
            awaitingReceipt = id
            snapshotSentAt = .now
            send(type: 8, data: radioSnapshot(latestSnapshot, id: id))
        } else if awaitingReceipt == nil, latestSnapshot == nil, let drained = pictureDrained {
            pictureDrained = nil
            drained()
        }
    }

    private func radioSnapshot(_ data: Data, id: UInt64) -> Data {
        var number = id.bigEndian
        var bytes = withUnsafeBytes(of: &number) { Data($0) }
        bytes.append(role == .iPad ? Self.packInk(data) : data)
        return bytes
    }

    // The authenticated stream already carries compressed video. Only compress the ink JSON.
    // The receiver bounds the allocation and verifies the exact decoded length.
    static func packInk(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian
        var result = withUnsafeBytes(of: &length) { Data($0) }
        var compressed = Data(count: data.count)
        let count = compressed.withUnsafeMutableBytes { output in data.withUnsafeBytes { input in
            compression_encode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                                      input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_LZ4)
        }}
        if count > 0 && count < data.count { result.append(compressed.prefix(count)) }
        else { result.append(data) }
        return result
    }

    static func unpackInk(_ bytes: Data) -> Data? {
        guard bytes.count > 4 else { return nil }
        let length = Int(bytes.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
        let body = bytes.dropFirst(4)
        guard (1...(512 * 1024 + 32)).contains(length), body.count <= length else { return nil }
        if body.count == length { return Data(body) }
        var clear = Data(count: length + 1)
        let count = clear.withUnsafeMutableBytes { output in body.withUnsafeBytes { input in
            compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                                      input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_LZ4)
        }}
        guard count == length else { return nil }
        clear.removeLast()
        return clear
    }

    /// Called on the tablet. Drain the final ink snapshot on pause, flush the control,
    /// and release even if iPadOS suspends the app or the peer disappears.
    func end(_ control: EndControl, completion: (() -> Void)? = nil) {
        guard !closed, role == .iPad else { completion?(); return }
        if let completion { endCompletions.append(completion) }
        if let ending {
            if ending == .pause, control == .stop, !sentEnd {
                self.ending = .stop
                pending.removeAll()
                sendNext()
            }
            return
        }
        ending = control
        onMessage = nil
        onResumeInvitation = nil
        if usesRelay, !reading { startReading() }
        timer?.cancel()
        timer = nil
        latestSnapshot = nil
        pending.removeAll { control == .stop || ($0.type != 2 && $0.type != 7 && $0.type != 8) }
        if !sending { sendNext() }
        // The controller releases its reference on backgrounding. Retain the link until the
        // remote close, or a bounded fallback if the physical transport stops responding.
        let timeout: Duration = usesRelay ? .seconds(10) : .seconds(1)
        endDeadline = Task { [self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            close("Disconnected.")
        }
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
            if length == 0 { self.received(type, data: Data()) }
            else { self.read(length) { [weak self] data in self?.received(type, data: data) } }
        }
    }

    private func received(_ type: UInt8, data: Data) {
        lastReceived = .now
        if type == 7, usesBluetooth, data == Self.radioCapability {
            peerSupportsReceipts = true
        } else if type == 8 || type == 9 {
            guard usesBluetooth, peerSupportsReceipts else { close("Unexpected Bluetooth receipt protocol."); return }
            let id = data.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
            if type == 9 {
                if awaitingReceipt == id {
                    awaitingReceipt = nil
                    radioReceiptCount += 1
                    let elapsed = snapshotSentAt.duration(to: .now).components
                    onRadioReceipt?(Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
                    sendNext()
                }
            } else {
                let body = Data(data.dropFirst(8))
                if role == .mac {
                    guard let ink = Self.unpackInk(body) else { close("Invalid Bluetooth ink."); return }
                    onMessage?(2, ink)
                } else {
                    guard id != 0 else { close("Invalid Bluetooth picture."); return }
                    onMessage?(1, body)
                }
                if !closed, ending == nil, id != 0 { enqueue(type: 9, data: Data(data.prefix(8)), ordered: true) }
            }
        } else if type == 4 {
            if let onResumeInvitation {
                guard let text = String(data: data, encoding: .utf8),
                      let invitation = try? ProbeInvitation.parse(text) else {
                    close("The Mac sent an invalid resume invitation.")
                    return
                }
                onResumeInvitation(invitation)
            }
        } else if type != 3 {
            let revoke = type == EndControl.stop.rawValue ? onRemoteStop : nil
            onMessage?(type, data)
            revoke?()
        }
        receiveHeader()
    }

    /// Bound each Network.framework read and assemble one length-checked payload.
    private func read(_ count: Int, done: @escaping @MainActor (Data) -> Void) {
        receiveBuffer = Data(capacity: count)
        readChunk(count, done: done)
    }

    private func readChunk(_ count: Int, done: @escaping @MainActor (Data) -> Void) {
        let remaining = min(count - receiveBuffer.count, usesBluetooth ? 4096 : 64 * 1024)
        connection.receive(minimumIncompleteLength: usesBluetooth ? 1 : remaining, maximumLength: remaining) { [weak self] data, _, eof, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                guard error == nil, let data, !data.isEmpty else {
                    self.close("The other device disconnected.")
                    return
                }
                self.receiveBuffer.append(data)
                if self.usesBluetooth { self.lastReceived = .now }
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
        endDeadline?.cancel()
        endDeadline = nil
        timer?.cancel()
        timer = nil
        pending.removeAll()
        latestSnapshot = nil
        pictureDrained = nil
        receiveBuffer = Data()
        connection.stateUpdateHandler = nil
        connection.cancel()
        releaseTransport?()
        releaseTransport = nil
        onMessage = nil
        onResumeInvitation = nil
        onRemoteStop = nil
        let notify = onClose
        onClose = nil
        notify?(reason)
        let completions = endCompletions
        endCompletions.removeAll()
        for completion in completions { completion() }
    }
}
