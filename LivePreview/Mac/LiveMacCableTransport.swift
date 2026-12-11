import Foundation
import Network
import Security

/// Narrow client of the Mac's local USB multiplexer. It only finds USB devices and opens our own iPad port.
enum LiveMacUSBMux {
    private static let daemon = NWEndpoint.unix(path: "/var/run/usbmuxd")
    private static let tag: UInt32 = 1

    static func usbHandles(_ reply: [String: Any]) throws -> [UInt32] {
        guard let entries = reply["DeviceList"] as? [[String: Any]], entries.count <= 1024 else {
            throw ProbeFailure("The Mac returned an invalid USB device list.")
        }
        return entries.compactMap { entry in
            guard let info = entry["Properties"] as? [String: Any], info["ConnectionType"] as? String == "USB",
                  let number = entry["DeviceID"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let id = UInt32(exactly: number.int64Value), id != 0 else { return nil }
            return id
        }
    }

    static func list() async throws -> [UInt32] {
        let stream = NWConnection(to: daemon, using: .tcp)
        defer { stream.cancel() }
        return try await withTaskCancellationHandler {
            LiveCableIO.start(stream)
            return try usbHandles(await request(["MessageType": "ListDevices"], on: stream))
        } onCancel: { stream.cancel() }
    }

    static func connect(_ handle: UInt32) async throws -> NWConnection {
        let stream = NWConnection(to: daemon, using: .tcp)
        return try await withTaskCancellationHandler {
            do {
                LiveCableIO.start(stream)
                let reply = try await request(["MessageType": "Connect", "DeviceID": handle,
                                               "PortNumber": Int(LiveCableLane.devicePort.rawValue.bigEndian)], on: stream)
                guard reply["MessageType"] as? String == "Result", reply["Number"] as? Int == 0 else {
                    throw ProbeFailure("Open Annotate on the USB-connected iPad.")
                }
                return stream
            } catch { stream.cancel(); throw error }
        } onCancel: { stream.cancel() }
    }

    private static func request(_ fields: [String: Any], on stream: NWConnection) async throws -> [String: Any] {
        let timeout = Task {
            try await Task.sleep(for: .seconds(4))
            stream.cancel()
        }
        defer { timeout.cancel() }
        var request = fields
        request["ProgName"] = "Annotate"
        request["ClientVersionString"] = "Annotate/1"
        request["kLibUSBMuxVersion"] = 3
        let payload = try PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0)
        let header = [UInt32(16 + payload.count), 1, 8, tag].map(\.littleEndian)
        try await LiveCableIO.send(header.withUnsafeBytes { Data($0) } + payload, to: stream)
        let replyHeader = try await LiveCableIO.read(stream, count: 16)
        let words = replyHeader.withUnsafeBytes { bytes in
            (0..<4).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self)) }
        }
        guard words[0] > 16, words[0] <= 262144, words[1] == 1, words[2] == 8, words[3] == tag else {
            throw ProbeFailure("The Mac USB service returned an invalid header.")
        }
        let reply = try await LiveCableIO.read(stream, count: Int(words[0]) - 16)
        guard let plist = try PropertyListSerialization.propertyList(from: reply, format: nil) as? [String: Any] else {
            throw ProbeFailure("The Mac USB service returned an invalid property list.")
        }
        return plist
    }
}

@MainActor
final class LiveMacCableTransport {
    static var isAvailable: Bool {
#if LIVE_DIRECT_CABLE_HOST
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool != true
#else
        return false
#endif
    }

    private var tasks = [Task<Void, Never>]()
    var onStatus: ((String) -> Void)?

    func start(sessionID: UUID, controlPort: NWEndpoint.Port, pairingPort: NWEndpoint.Port? = nil) {
        stop()
        serve(.control, sessionID: sessionID, target: controlPort)
        if let pairingPort { serve(.pairing, sessionID: sessionID, target: pairingPort) }
    }

    /// Used before a display share exists. The setup service owns enrollment and its expiry.
    func startPairing(sessionID: UUID, port: NWEndpoint.Port) {
        stop()
        serve(.pairing, sessionID: sessionID, target: port)
    }

    private func serve(_ lane: LiveCableLane, sessionID: UUID, target: NWEndpoint.Port) {
        guard Self.isAvailable else {
            onStatus?("USB sharing requires the directly distributed cable-capable Mac host.")
            return
        }
        tasks.append(Task { [weak self] in
            var lastStatus = ""
            while !Task.isCancelled {
                do {
                    let devices = try await LiveMacUSBMux.list()
                    guard devices.count == 1, let device = devices.first else {
                        throw ProbeFailure(devices.isEmpty ? "Waiting for a USB data cable." :
                            "Connect one iPad by USB to choose the cable route.")
                    }
                    let stream = try await LiveMacUSBMux.connect(device)
                    defer { stream.cancel() }
                    try await Self.forward(stream, lane: lane, sessionID: sessionID, target: target) {
                        self?.onStatus?("USB transport connected; checking the paired iPad.")
                    }
                    lastStatus = ""
                } catch {
                    if Task.isCancelled { return }
                    let detail = (error as? ProbeFailure)?.description ?? "The Mac USB service is unavailable (\(error))."
                    if detail != lastStatus { self?.onStatus?(detail); lastStatus = detail }
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        })
    }

    static func forward(_ stream: NWConnection, lane: LiveCableLane, sessionID: UUID,
                        target: NWEndpoint.Port, onOpening: () -> Void) async throws {
        try await withTaskCancellationHandler {
            try await LiveCableIO.send(lane.offer(session: sessionID), to: stream)
            guard try await LiveCableIO.read(stream, count: 1) == Data([1]) else {
                throw ProbeFailure("The iPad declined this cable connection.")
            }
            try Task.checkCancellation()
            let local = LiveCableIO.localConnection(target)
            defer { local.cancel() }
            LiveCableIO.start(local)
            onOpening()
            try await LiveCableIO.relay(stream, local)
        } onCancel: { stream.cancel() }
    }

    func stop() {
        for task in tasks { task.cancel() }
        tasks.removeAll()
    }

    deinit { for task in tasks { task.cancel() } }
}
