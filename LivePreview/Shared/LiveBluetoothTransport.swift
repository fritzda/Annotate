import Foundation
import Network
@preconcurrency import CoreBluetooth

enum LiveBluetoothLane: CaseIterable, Hashable { case control, pairing
    var localPort: NWEndpoint.Port { self == .control ? ProbeInvitation.bluetoothPort : 52573 }
}

/// The service UUID identifies the protocol version. Its compact value fits one 20-byte ATT notification.
struct LiveBluetoothAdvertisement: Equatable {
    static let service = CBUUID(string: "DA145BBA-E17D-46D6-9BF3-C8948BB45DE1")
    static let characteristic = CBUUID(string: "5976D774-22FC-41A7-8B9D-A4B5C027FB2A")
    private static let discoveryPrefix = Data([0x59, 0x76, 0xd7, 0x74, 0xba])
    let instance: UUID
    let control: UInt16
    let pairing: UInt16

    init(instance: UUID, control: UInt16, pairing: UInt16) {
        self.instance = instance; self.control = control; self.pairing = pairing
    }

    init?(_ data: Data) {
        guard data.count == 20 else { return nil }
        instance = UUID(uuid: data.prefix(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
        control = data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 16, as: UInt16.self)) }
        pairing = data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 18, as: UInt16.self)) }
        guard (control == 0 || control != pairing), (control != 0 || pairing != 0) else { return nil }
    }

    var data: Data {
        var id = instance.uuid
        var result = withUnsafeBytes(of: &id) { Data($0) }
        for number in [control, pairing] {
            var little = number.littleEndian
            withUnsafeBytes(of: &little) { result.append(contentsOf: $0) }
        }
        return result
    }

    // The two vendor-specific characteristic types expose the public route during service discovery.
    // Some bonded hosts discover characteristics reliably but time out on a subsequent ATT value read.
    var discoveryUUIDs: [CBUUID] {
        let payload = data
        return [0, 1].map { part in
            var uuid = Self.discoveryPrefix
            uuid.append(UInt8(part))
            uuid.append(payload.subdata(in: (part * 10)..<((part + 1) * 10)))
            return CBUUID(data: uuid)
        }
    }

    init?(discovering uuids: [CBUUID]) {
        var halves = [UInt8: Data]()
        for uuid in uuids {
            let bytes = uuid.data
            guard bytes.count == 16, bytes.starts(with: Self.discoveryPrefix) else { continue }
            let part = bytes[5]
            guard part <= 1, halves[part] == nil else { return nil }
            halves[part] = Data(bytes.suffix(10))
        }
        guard let first = halves[0], let second = halves[1] else { return nil }
        self.init(first + second)
    }

    func psm(_ lane: LiveBluetoothLane) -> UInt16 { lane == .control ? control : pairing }
}

struct LiveBluetoothTraffic: Codable, Sendable {
    var fromRadio = 0
    var toRadio = 0
}

/// Foundation's credit-based radio streams deliver partial reads and writes; hold one bounded block each way.
@MainActor
final class LiveBluetoothStreamBridge: NSObject, @preconcurrency StreamDelegate {
    private let input: InputStream
    private let output: OutputStream
    private let connection: NWConnection
    private let channel: CBL2CAPChannel?
    private let finished: (LiveBluetoothTraffic) -> Void
    private var active = false
    private var writingNetwork = false
    private var readingNetwork = false
    private var networkEOF = false
    private var radioEOF = false
    private var pending = Data()
    private var offset = 0
    private(set) var traffic = LiveBluetoothTraffic()

    init(input: InputStream, output: OutputStream, network: NWConnection, channel: CBL2CAPChannel? = nil,
         finished: @escaping (LiveBluetoothTraffic) -> Void) {
        self.input = input; self.output = output; self.connection = network
        self.channel = channel; self.finished = finished
    }

    convenience init(channel: CBL2CAPChannel, network: NWConnection, finished: @escaping (LiveBluetoothTraffic) -> Void) {
        self.init(input: channel.inputStream, output: channel.outputStream, network: network, channel: channel, finished: finished)
    }

    func start() {
        guard !active else { return }
        active = true
        for stream: Stream in [input, output] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
        LiveCableIO.start(connection)
        readNetwork()
    }

    func stream(_ stream: Stream, handle event: Stream.Event) {
        guard active else { return }
        if event.contains(.errorOccurred) { stop(); return }
        if stream === input {
            if event.contains(.endEncountered) { radioEOF = true }
            if event.contains(.hasBytesAvailable) || radioEOF { readRadio() }
        } else if stream === output {
            if event.contains(.endEncountered) { stop(); return }
            if event.contains(.hasSpaceAvailable) || event.contains(.openCompleted) { writeRadio() }
        }
    }

    private func readRadio() {
        guard active, !writingNetwork else { return }
        guard input.hasBytesAvailable else {
            if radioEOF { stop() }
            return
        }
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        let count = input.read(&bytes, maxLength: bytes.count)
        guard count > 0 else { if count < 0 || radioEOF { stop() }; return }
        traffic.fromRadio += count
        writingNetwork = true
        connection.send(content: Data(bytes.prefix(count)), completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.writingNetwork = false
                if error == nil { self.readRadio() } else { self.stop() }
            }
        })
    }

    private func readNetwork() {
        guard active, !readingNetwork, pending.isEmpty, !networkEOF else { return }
        readingNetwork = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, eof, error in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.readingNetwork = false
                guard error == nil else { self.stop(); return }
                self.networkEOF = eof
                self.pending = data ?? Data()
                self.offset = 0
                self.writeRadio()
            }
        }
    }

    private func writeRadio() {
        guard active else { return }
        while offset < pending.count, output.hasSpaceAvailable {
            let remaining = min(1024, pending.count - offset)
            let count = pending.withUnsafeBytes { raw in
                output.write(raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: offset), maxLength: remaining)
            }
            guard count > 0 else { if count < 0 { stop() }; return }
            offset += count
            traffic.toRadio += count
        }
        if offset == pending.count {
            pending = Data()
            offset = 0
            if networkEOF { stop() } else { readNetwork() }
        }
    }

    func stop() {
        guard active else { return }
        active = false
        connection.cancel()
        for stream: Stream in [input, output] {
            stream.delegate = nil
            stream.remove(from: .main, forMode: .common)
            stream.close()
        }
        finished(traffic)
    }
}
