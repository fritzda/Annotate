import Foundation
import Network
@preconcurrency import CoreBluetooth

/// The two independent encrypted L2CAP services forward solely to the corresponding local app listener.
@MainActor
final class LiveMacBluetoothTransport: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    static let shared = LiveMacBluetoothTransport()
    private struct Target {
        let lease: UUID
        let instance: UUID
        let local: NWEndpoint.Port
        let status: (String) -> Void
        let failure: (String) -> Void
        var psm: CBL2CAPPSM?
    }
    private var targets = [LiveBluetoothLane: Target]()
    private var publishing: (LiveBluetoothLane, UUID)?
    private var bridges = [UUID: (LiveBluetoothLane, LiveBluetoothStreamBridge)]()
    private var radio: CBPeripheralManager?
    private var service: CBMutableService?
    private var publishedBeacon: LiveBluetoothAdvertisement?
    private var serviceReady = false
    private var advertisingRequested = false
    private(set) var delivered = LiveBluetoothTraffic()

    var channelSummary: String? {
        guard let beacon else { return nil }
        return "display \(beacon.control), pairing \(beacon.pairing)"
    }

    func offer(_ lane: LiveBluetoothLane, instance: UUID, port: NWEndpoint.Port,
               failure: @escaping (String) -> Void = { _ in },
               status: @escaping (String) -> Void) -> UUID {
        if let previous = targets[lane] { release(previous.lease) }
        let lease = UUID()
        if lane == .control { delivered = LiveBluetoothTraffic() }
        targets[lane] = Target(lease: lease, instance: instance, local: port, status: status, failure: failure)
        if radio == nil {
            radio = CBPeripheralManager(delegate: self, queue: .main, options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
        }
        configure()
        if let radio, let reason = Self.unavailable(radio.state) { reportFailure(reason) }
        return lease
    }

    func release(_ lease: UUID) {
        guard let (lane, target) = targets.first(where: { $0.value.lease == lease }) else { return }
        targets[lane] = nil
        if let psm = target.psm, radio?.state == .poweredOn { radio?.unpublishL2CAPChannel(psm) }
        for (_, entry) in Array(bridges) where entry.0 == lane { entry.1.stop() }
        if targets.isEmpty {
            if radio?.state == .poweredOn { radio?.stopAdvertising(); radio?.removeAllServices() }
            radio?.delegate = nil
            radio = nil
            publishing = nil; service = nil; publishedBeacon = nil; serviceReady = false; advertisingRequested = false
        } else { configure() }
    }

    private var beacon: LiveBluetoothAdvertisement? {
        guard let instance = targets[.control]?.instance ?? targets[.pairing]?.instance else { return nil }
        let control = targets[.control]?.psm ?? 0
        let pairing = targets[.pairing]?.instance == instance ? targets[.pairing]?.psm ?? 0 : 0
        guard control != 0 || pairing != 0 else { return nil }
        return LiveBluetoothAdvertisement(instance: instance, control: control, pairing: pairing)
    }

    private func report(_ message: String) { for target in targets.values { target.status(message) } }

    private static func unavailable(_ state: CBManagerState) -> String? {
        switch state {
        case .unauthorized: "Allow Bluetooth for Annotate in Privacy & Security."
        case .poweredOff: "Bluetooth is off on the Mac."
        case .unsupported: "This Mac does not support Bluetooth peripheral mode."
        default: nil
        }
    }

    private func reportFailure(_ message: String) {
        let leases = targets.values.map(\.lease)
        Task { [weak self] in
            guard let self else { return }
            for target in Array(self.targets.values) where leases.contains(target.lease) {
                target.status(message)
                target.failure(message)
            }
        }
    }

    private func configure() {
        guard let radio, radio.state == .poweredOn else { return }
        if publishing == nil, let lane = LiveBluetoothLane.allCases.first(where: { targets[$0] != nil && targets[$0]?.psm == nil }),
           let target = targets[lane] {
            publishing = (lane, target.lease)
            // iPadOS can discover this Mac without establishing a system Bluetooth bond.
            // The setup lane authenticates at app level; the display lane always uses pinned TLS.
            radio.publishL2CAPChannel(withEncryption: false)
        }
        // The channel list is constant for the lifetime of this GATT service. Let CoreBluetooth
        // answer the read even when the Mac app is in the background. A new list gets a new service.
        guard publishing == nil, let beacon, service == nil || serviceReady else { return }
        if publishedBeacon != beacon {
            if advertisingRequested { radio.stopAdvertising(); advertisingRequested = false }
            if let service { radio.remove(service) }
            let replacement = CBMutableService(type: LiveBluetoothAdvertisement.service, primary: true)
            let types = [LiveBluetoothAdvertisement.characteristic] + beacon.discoveryUUIDs
            replacement.characteristics = types.map {
                CBMutableCharacteristic(type: $0, properties: [.read], value: beacon.data, permissions: [.readable])
            }
            publishedBeacon = beacon
            service = replacement
            serviceReady = false
            radio.add(replacement)
        } else if !advertisingRequested {
            advertisingRequested = true
            radio.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [LiveBluetoothAdvertisement.service]])
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard radio === peripheral else { return }
        if peripheral.state == .poweredOn { configure(); return }
        for bridge in Array(bridges.values) { bridge.1.stop() }
        for lane in Array(targets.keys) { targets[lane]?.psm = nil }
        publishing = nil; service = nil; publishedBeacon = nil; serviceReady = false; advertisingRequested = false
        if let reason = Self.unavailable(peripheral.state) { reportFailure(reason) }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard radio === peripheral, service.uuid == LiveBluetoothAdvertisement.service else { return }
        if let error { reportFailure("The Mac could not publish its Bluetooth service: \(error.localizedDescription)"); return }
        serviceReady = true; configure()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard radio === peripheral else { return }
        if let error { reportFailure("Bluetooth advertising failed: \(error.localizedDescription)") }
        else { report("Mac available over Bluetooth L2CAP.") }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel psm: CBL2CAPPSM, error: Error?) {
        guard radio === peripheral, let (lane, lease) = publishing else { return }
        publishing = nil
        guard targets[lane]?.lease == lease else {
            if error == nil { peripheral.unpublishL2CAPChannel(psm) }; configure(); return
        }
        guard error == nil, psm != 0 else {
            reportFailure("Bluetooth L2CAP could not start: \(error?.localizedDescription ?? "no channel")")
            return
        }
        targets[lane]?.psm = psm
        configure()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard radio === peripheral, error == nil, let channel else {
            if let error { report("Bluetooth channel opening failed: \(error.localizedDescription)") }; return
        }
        guard bridges.count < 4, let (lane, target) = targets.first(where: { $0.value.psm == channel.psm }) else {
            channel.inputStream.close(); channel.outputStream.close(); return
        }
        if lane == .control, let tablet = channel.peer as? CBCentral {
            peripheral.setDesiredConnectionLatency(.low, for: tablet)
        }
        let id = UUID()
        let bridge = LiveBluetoothStreamBridge(channel: channel, network: LiveCableIO.localConnection(target.local)) { [weak self] traffic in
            guard let self else { return }
            self.bridges[id] = nil
            if lane == .control {
                self.delivered.fromRadio += traffic.fromRadio
                self.delivered.toRadio += traffic.toRadio
            }
        }
        bridges[id] = (lane, bridge)
        target.status("Bluetooth L2CAP channel opened.")
        bridge.start()
    }

    var traffic: LiveBluetoothTraffic {
        bridges.values.filter { $0.0 == .control }.reduce(delivered) { total, entry in
            LiveBluetoothTraffic(fromRadio: total.fromRadio + entry.1.traffic.fromRadio,
                                 toRadio: total.toRadio + entry.1.traffic.toRadio)
        }
    }
}
