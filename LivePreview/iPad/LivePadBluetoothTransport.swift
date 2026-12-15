import Foundation
import Network
@preconcurrency import CoreBluetooth
#if os(iOS)
import UIKit
#endif

@MainActor
final class LivePadBluetoothTransport: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    struct Candidate { let id: UUID; let lane: LiveBluetoothLane }
    private struct Request {
        let id: UUID
        let lease: UUID
        var complete: ((Result<Void, Error>) -> Void)?
        var channel: CBL2CAPChannel?
        var bridge: LiveBluetoothStreamBridge?
        var timer: Task<Void, Never>?
    }
    static let shared = LivePadBluetoothTransport()
    var onCandidate: ((Candidate) -> Void)?
    var onLost: ((UUID) -> Void)?
    var onStatus: ((String) -> Void)?
    var onProgress: ((String) -> Void)?
    private var central: CBCentralManager?
    private var devices = [UUID: CBPeripheral]()
    private var peers = [UUID: (CBPeripheral, LiveBluetoothAdvertisement)]()
    private var requests = [LiveBluetoothLane: Request]()
    private var opening = [UUID: (LiveBluetoothLane, UUID)]()
    private var listeners = [LiveBluetoothLane: NWListener]()
    private var ready = Set<LiveBluetoothLane>()
    private var foregroundDiscovery = false
    private var generation = UUID()
    private var previous = LiveBluetoothTraffic()
#if os(iOS)
    private var background: NSObjectProtocol?
#endif

    var traffic: LiveBluetoothTraffic {
        let current = requests[.control]?.bridge?.traffic ?? LiveBluetoothTraffic()
        return LiveBluetoothTraffic(fromRadio: previous.fromRadio + current.fromRadio, toRadio: previous.toRadio + current.toRadio)
    }

    func discover() throws {
        foregroundDiscovery = true
        try start()
        updateScan()
    }

    func endDiscovery() {
        foregroundDiscovery = false
        if requests.isEmpty { stop() } else { updateScan() }
    }

    private func start() throws {
        guard central == nil else { return }
        let run = generation
        do {
            for lane in LiveBluetoothLane.allCases {
                let socket = try LiveCableIO.localListener(lane.localPort)
                listeners[lane] = socket
                socket.stateUpdateHandler = { [weak self] state in MainActor.assumeIsolated {
                    guard let self, self.generation == run else { return }
                    switch state {
                    case .ready: self.ready.insert(lane); self.openRequested()
                    case .failed(let error), .waiting(let error): self.stop(error)
                    default: break
                    }
                } }
                socket.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated {
                    guard let self, self.generation == run else { connection.cancel(); return }
                    self.accept(connection, lane: lane)
                } }
                socket.start(queue: .main)
            }
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
#if os(iOS)
            background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pauseForBackground() } }
#endif
        } catch { stop(error); throw error }
    }

    private func pauseForBackground() {
        foregroundDiscovery = false
        guard let request = requests[.control], request.bridge != nil else { stop(); return }
        if central?.state == .poweredOn { central?.stopScan() }
        if let pairing = requests[.pairing] { release(pairing.lease) }

        // The canvas sends its last committed ink and pause over this lease after the scene hides.
        let lease = request.lease
        request.timer?.cancel()
        requests[.control]?.timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.release(lease)
        }
    }

    private func updateScan() {
        guard let central, central.state == .poweredOn else { return }
        guard foregroundDiscovery || requests.values.contains(where: { $0.complete != nil }) else {
            if central.isScanning { central.stopScan() }
            return
        }
        guard !central.isScanning else { return }
        onProgress?("Scanning for the Mac")
        central.scanForPeripherals(withServices: [LiveBluetoothAdvertisement.service])
    }

    func prepare(_ lane: LiveBluetoothLane, id: UUID, lease: UUID, completion: @escaping (Result<Void, Error>) -> Void) {
        if let old = requests[lane] { release(old.lease) }
        if lane == .control {
            previous = LiveBluetoothTraffic()
            onProgress?("Looking for the Mac")
        }
        do { try start() } catch { completion(.failure(error)); return }
        if let state = central?.state, [.unauthorized, .unsupported, .poweredOff].contains(state) {
            completion(.failure(ProbeFailure("Bluetooth is unavailable. Check Bluetooth power and Annotate’s permission in Settings."))); return
        }
        requests[lane] = Request(id: id, lease: lease, complete: completion)
        requests[lane]?.timer = Task { [weak self] in
            let deadline = lane == .control ? 20 : 40
            do { try await Task.sleep(for: .seconds(deadline)) } catch { return }
            let message = "Bluetooth timed out. Tap Connect to retry, or choose USB or Wi-Fi on the Mac."
            if lane == .control { self?.onProgress?(message) }
            self?.fail(lane, lease: lease, ProbeFailure(message))
        }
        updateScan()
        openRequested()
    }

    func readyForPairing(id: UUID, lease: UUID) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                prepare(.pairing, id: id, lease: lease) { continuation.resume(with: $0) }
            }
        } onCancel: { Task { @MainActor in self.release(lease) } }
    }

    func release(_ lease: UUID) {
        guard let (lane, request) = requests.first(where: { $0.value.lease == lease }) else { return }
        requests[lane] = nil
        request.timer?.cancel()
        request.bridge?.stop()
        if let channel = request.channel { channel.inputStream.close(); channel.outputStream.close() }
        request.complete?(.failure(CancellationError()))
        if !foregroundDiscovery, requests.isEmpty { stop() } else { updateScan(); openRequested() }
    }

    private func fail(_ lane: LiveBluetoothLane, lease: UUID, _ error: Error) {
        guard requests[lane]?.lease == lease else { return }
        let completion = requests[lane]?.complete
        requests[lane]?.complete = nil
        release(lease)
        completion?(.failure(error))
    }

    private func openRequested() {
        guard central?.state == .poweredOn else { return }
        for lane in LiveBluetoothLane.allCases {
            guard ready.contains(lane), let request = requests[lane], request.complete != nil,
                  let (peer, info) = peers[request.id], info.psm(lane) != 0, peer.state == .connected,
                  opening[peer.identifier] == nil else { continue }
            opening[peer.identifier] = (lane, request.lease)
            onProgress?("Opening the Bluetooth channel")
            peer.openL2CAPChannel(info.psm(lane))
        }
    }

    private func accept(_ socket: NWConnection, lane: LiveBluetoothLane) {
        guard var request = requests[lane], let channel = request.channel, request.bridge == nil else { socket.cancel(); return }
        let lease = request.lease
        request.channel = nil
        request.timer?.cancel(); request.timer = nil
        let bridge = LiveBluetoothStreamBridge(channel: channel, network: socket) { [weak self] traffic in
            guard let self else { return }
            if lane == .control { self.previous.fromRadio += traffic.fromRadio; self.previous.toRadio += traffic.toRadio }
            if self.requests[lane]?.lease == lease {
                self.requests[lane]?.bridge = nil; self.release(lease)
            }
        }
        if lane == .control { onProgress?("Authenticating over Bluetooth") }
        request.bridge = bridge
        requests[lane] = request
        bridge.start()
    }

    func stop(_ error: Error = CancellationError()) {
        generation = UUID()
        let old = requests
        requests.removeAll()
        for r in old.values {
            r.timer?.cancel(); r.bridge?.stop()
            if let channel = r.channel { channel.inputStream.close(); channel.outputStream.close() }
        }
        if let central {
            if central.state == .poweredOn {
                central.stopScan()
                for peer in devices.values { peer.delegate = nil; central.cancelPeripheralConnection(peer) }
            }
            central.delegate = nil
        }
        central = nil
        for socket in listeners.values { socket.cancel() }
        listeners.removeAll(); ready.removeAll(); devices.removeAll(); peers.removeAll(); opening.removeAll()
        foregroundDiscovery = false
#if os(iOS)
        if let background { NotificationCenter.default.removeObserver(background) }; background = nil
#endif
        for r in old.values { r.complete?(.failure(error)) }
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central else { return }
        switch manager.state {
        case .poweredOn:
            updateScan()
        case .unauthorized, .poweredOff, .unsupported:
            let message = manager.state == .unauthorized ? "Allow Bluetooth for Annotate in Settings." :
                (manager.state == .poweredOff ? "Bluetooth is off on the iPad." : "Bluetooth LE is unavailable on this iPad.")
            onProgress?(message)
            onStatus?(message)
            for (lane, value) in Array(requests) { fail(lane, lease: value.lease, ProbeFailure(message)) }
            peers.removeAll(); devices.removeAll(); opening.removeAll()
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, central.isScanning, devices[peripheral.identifier] == nil, devices.count < 6 else { return }
        onProgress?("Found the Mac radio")
        devices[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central else { return }
        onProgress?("Reading the Mac’s Bluetooth service")
        peripheral.discoverServices([LiveBluetoothAdvertisement.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        disconnected(central, peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        disconnected(central, peripheral)
    }

    private func disconnected(_ manager: CBCentralManager, _ peripheral: CBPeripheral) {
        guard central === manager else { return }
        let ids = peers.filter { $0.value.0 === peripheral }.map(\.key)
        opening[peripheral.identifier] = nil
        for id in ids {
            peers[id] = nil
            onLost?(id)
            for (lane, request) in Array(requests) where request.id == id {
                fail(lane, lease: request.lease, ProbeFailure("The Bluetooth Mac disconnected."))
            }
        }
        devices[peripheral.identifier] = nil
        if central === manager, manager.state == .poweredOn {
            manager.stopScan()
            updateScan()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == LiveBluetoothAdvertisement.service }) else {
            onProgress?("Bluetooth service unavailable")
            return
        }
        onProgress?("Finding the Bluetooth channel")
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard devices[peripheral.identifier] === peripheral,
              invalidatedServices.contains(where: { $0.uuid == LiveBluetoothAdvertisement.service }) else { return }
        for (id, entry) in Array(peers) where entry.0 === peripheral { peers[id] = nil; onLost?(id) }
        peripheral.discoverServices([LiveBluetoothAdvertisement.service])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard devices[peripheral.identifier] === peripheral, service.uuid == LiveBluetoothAdvertisement.service,
              error == nil, let characteristics = service.characteristics else { return }
        if let list = LiveBluetoothAdvertisement(discovering: characteristics.map(\.uuid)) {
            discovered(list, on: peripheral)
            return
        }
        guard let info = characteristics.first(where: { $0.uuid == LiveBluetoothAdvertisement.characteristic }) else { return }
        onProgress?("Reading the Bluetooth channel")
        if info.properties.contains(.notify) { peripheral.setNotifyValue(true, for: info) }
        peripheral.readValue(for: info)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard devices[peripheral.identifier] === peripheral,
              characteristic.uuid == LiveBluetoothAdvertisement.characteristic else { return }
        if let error {
            onProgress?("Could not read the Mac’s Bluetooth channels (\((error as NSError).code))")
            return
        }
        guard let data = characteristic.value, let info = LiveBluetoothAdvertisement(data) else {
            onProgress?("The Mac sent an unreadable Bluetooth channel list (\(characteristic.value?.count ?? 0) bytes)")
            return
        }
        discovered(info, on: peripheral)
    }

    private func discovered(_ info: LiveBluetoothAdvertisement, on peripheral: CBPeripheral) {
        peers = peers.filter { $0.key == info.instance || $0.value.0 !== peripheral }
        peers[info.instance] = (peripheral, info)
        onProgress?(info.control == 0 ? "Mac pairing is available" : "Mac display channel found")
        for lane in LiveBluetoothLane.allCases where info.psm(lane) != 0 { onCandidate?(Candidate(id: info.instance, lane: lane)) }
        openRequested()
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let (lane, lease) = opening.removeValue(forKey: peripheral.identifier),
              requests[lane]?.lease == lease else {
            channel?.inputStream.close(); channel?.outputStream.close(); openRequested(); return
        }
        guard error == nil, let channel, let request = requests[lane],
              let (_, info) = peers[request.id], info.psm(lane) == channel.psm else {
            channel?.inputStream.close(); channel?.outputStream.close()
            onProgress?("Bluetooth channel declined" + (error.map { " (\(($0 as NSError).code))" } ?? ""))
            fail(lane, lease: lease, error ?? ProbeFailure("The Mac returned an unexpected Bluetooth channel.")); openRequested(); return
        }
        onProgress?("Bluetooth channel open")
        let callback = request.complete
        requests[lane]?.complete = nil
        requests[lane]?.channel = channel
        updateScan()
        requests[lane]?.timer?.cancel()
        requests[lane]?.timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.release(lease)
        }
        callback?(.success(()))
        openRequested()
    }
}
