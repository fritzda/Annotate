import AppKit
import Network

@MainActor
final class LiveMacPairing: NSObject {
    let instance = UUID()
    let controls = NSStackView()
    var onReveal: (() -> Void)?
    var onForget: (() -> Void)?
    var onRequest: ((LivePairRequest) -> LivePairOffer)?
    private(set) var peer: LivePairRecord?
    private let name = Host.current().localizedName ?? "Mac"
    private let store: LivePairKeychain
    private let makeWirelessListener: (NWParameters) throws -> NWListener
    private let status = NSTextField(wrappingLabelWithString: "Open Annotate on your iPad to pair.")
    private let routeStatus = NSTextField(wrappingLabelWithString: "")
    private let pair = NSButton()
    private let cancel = NSButton()
    private let forget = NSButton()
    private var listener: NWListener?
    private let cable = LiveMacCableTransport()
    private var bluetoothSelected = false
    private var bluetoothLease: UUID?
    private var directListener: NWListener?
    private var directPort: NWEndpoint.Port?
    private var wifiUnavailable = false
    private var bluetoothNotice: String?
    private var sockets = [UUID: NWConnection]()
    private var enrollID: UUID?
    private var approval: CheckedContinuation<Bool, Never>?
    private var attempts = LivePairAttempts()
    private var outbound: Task<Void, Never>?
    private var canUseStore = false

    init(store: LivePairKeychain = LivePairKeychain(),
         makeWirelessListener: @escaping (NWParameters) throws -> NWListener = { try NWListener(using: $0) }) {
        self.store = store
        self.makeWirelessListener = makeWirelessListener
        super.init()
        for (button, title, action) in [(pair, "Pair an iPad", #selector(pairButton)),
            (cancel, "Cancel", #selector(cancelButton)), (forget, "Forget iPad", #selector(forgetButton))] {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        controls.orientation = .vertical
        controls.alignment = .leading
        let buttons = NSStackView(views: [pair, cancel, forget])
        controls.addArrangedSubview(buttons)
        controls.addArrangedSubview(status)
        controls.addArrangedSubview(routeStatus)
        routeStatus.preferredMaxLayoutWidth = 540
        routeStatus.textColor = .secondaryLabelColor
        routeStatus.setAccessibilityIdentifier("pairingRoutes")
        routeStatus.isHidden = true
        status.preferredMaxLayoutWidth = 540
        status.setAccessibilityIdentifier("pairingStatus")
        refresh()
    }

    private static var unlocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session[kCGSessionOnConsoleKey as String] as? Bool == true && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    func start() {
        guard Self.unlocked else { return }
        do {
            peer = try store.read()
        } catch {
            canUseStore = false
            stopDirect()
            status.stringValue = String(describing: error)
            return
        }
        canUseStore = true
        updateDirect()
        guard listener == nil else { refresh(); return }
        do {
            let parameters = NWParameters.tcp
            parameters.acceptLocalOnly = true
            parameters.includePeerToPeer = true
            parameters.prohibitedInterfaceTypes = [.cellular]
            let socket = try makeWirelessListener(parameters)
            listener = socket
            socket.stateUpdateHandler = { [weak self, weak socket] state in
                MainActor.assumeIsolated {
                    guard let self, let socket, self.listener === socket else { return }
                    switch state {
                    case .ready:
                        self.wifiUnavailable = false
                        self.updateRouteStatus()
                    case .failed:
                        self.listener = nil
                        socket.cancel()
                        self.wifiUnavailable = true
                        self.updateRouteStatus()
                    case .waiting:
                        self.wifiUnavailable = true
                        self.updateRouteStatus()
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { if let self { self.accept(connection) } else { connection.cancel() } }
            }
            refresh()
            socket.start(queue: .main)
        } catch {
            wifiUnavailable = true
            updateRouteStatus()
        }
    }

    func useBluetooth(_ enabled: Bool) {
        bluetoothSelected = enabled
        if !enabled { bluetoothNotice = nil }
        updateDirect()
        updateRouteStatus()
    }

    private func updateDirect() {
        guard canUseStore, Self.unlocked, LiveMacCableTransport.isAvailable || bluetoothSelected else { stopDirect(); return }
        if directListener != nil { updateBluetoothOffer(); return }
        do {
            let socket = try LiveCableIO.localListener(.any)
            directListener = socket
            socket.stateUpdateHandler = { [weak self, weak socket] state in MainActor.assumeIsolated {
                guard let self, let socket, self.directListener === socket else { return }
                switch state {
                case .ready:
                    if let port = socket.port {
                        self.directPort = port
                        if LiveMacCableTransport.isAvailable { self.cable.startPairing(sessionID: self.instance, port: port) }
                        self.updateBluetoothOffer()
                        self.updateRouteStatus()
                    }
                case .failed(let error), .waiting(let error):
                    self.stopDirect()
                    self.routeStatus.isHidden = false
                    self.routeStatus.stringValue = "Direct pairing is unavailable: \(error.localizedDescription)"
                default: break
                }
            } }
            socket.newConnectionHandler = { [weak self, weak socket] connection in MainActor.assumeIsolated {
                guard let self, let socket, self.directListener === socket else { connection.cancel(); return }
                self.accept(connection)
            } }
            socket.start(queue: .main)
        } catch {
            routeStatus.isHidden = false
            routeStatus.stringValue = "Direct pairing is unavailable: \(error.localizedDescription)"
        }
    }

    private func updateBluetoothOffer() {
        if bluetoothSelected, let port = directPort, bluetoothLease == nil {
            bluetoothLease = LiveMacBluetoothTransport.shared.offer(.pairing, instance: instance, port: port) { [weak self] message in
                self?.bluetoothNotice = message
                self?.updateRouteStatus()
            }
        } else if !bluetoothSelected, let lease = bluetoothLease {
            LiveMacBluetoothTransport.shared.release(lease)
            bluetoothLease = nil
        }
    }

    /// Discovery status is independent of the numeric code and local confirmation fields.
    private func updateRouteStatus() {
        var details = [String]()
        if wifiUnavailable {
            details.append("Wi-Fi discovery is unavailable. For Wi-Fi, allow Annotate in System Settings → Privacy & Security → Local Network.")
            if directPort != nil, LiveMacCableTransport.isAvailable { details.append("You can pair over a USB data cable.") }
            if !bluetoothSelected { details.append("Choose Bluetooth on the Mac to pair over Bluetooth.") }
        }
        if bluetoothSelected {
            details.append(bluetoothNotice ?? "On iPad, tap Connect and choose Find Macs over Bluetooth.")
        }
        routeStatus.stringValue = details.joined(separator: " ")
        routeStatus.isHidden = details.isEmpty
    }

    private func stopDirect() {
        cable.stop()
        if let lease = bluetoothLease { LiveMacBluetoothTransport.shared.release(lease); bluetoothLease = nil }
        directListener?.cancel(); directListener = nil
        directPort = nil
    }

    private var beacon: LivePairBeacon {
        LivePairBeacon(instance: instance, name: name, request: outbound != nil, record: peer)
    }

    private func refresh() {
        let service = NWListener.Service(name: instance.uuidString.lowercased(), type: LivePairBeacon.service,
                                         domain: "local.", txtRecord: beacon.txt)
        if listener?.service != service { listener?.service = service }
        pair.title = approval != nil ? "Approve iPad" : "Pair an iPad"
        pair.isEnabled = approval != nil || (enrollID == nil && outbound == nil)
        pair.isHidden = peer != nil
        forget.isHidden = peer == nil
        cancel.isHidden = enrollID == nil && outbound == nil
        if let peer { status.stringValue = "Paired with \(peer.name)" }
        else if enrollID == nil { status.stringValue = outbound == nil ? "Open Annotate on your iPad to pair." :
            "Waiting for an iPad. Open Annotate and accept the pairing request." }
    }

    @objc private func pairButton() {
        guard Self.unlocked else { return }
        if approval != nil { completeApproval(true); return }
        if (listener == nil && directListener == nil) || !canUseStore { start() }
        guard listener != nil || directListener != nil, canUseStore, peer == nil, enrollID == nil else { return }
        outbound?.cancel()
        outbound = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            self?.outbound = nil
            self?.refresh()
        }
        refresh()
    }

    @objc private func cancelButton() {
        outbound?.cancel(); outbound = nil
        if let id = enrollID { sockets[id]?.cancel() }
        completeApproval(false)
        enrollID = nil
        refresh()
    }

    @objc private func forgetButton() {
        do {
            try store.forget()
            peer = nil
            for connection in sockets.values { connection.cancel() }
            cancelButton()
            onForget?()
        } catch { status.stringValue = String(describing: error) }
    }

    private func completeApproval(_ allowed: Bool) {
        let pending = approval
        approval = nil
        pending?.resume(returning: allowed)
    }

    func stop() {
        stopDirect()
        listener?.cancel()
        listener = nil
        for connection in sockets.values { connection.cancel() }
        sockets.removeAll()
        peer = nil
        canUseStore = false
        cancelButton()
    }

    private func accept(_ connection: NWConnection) {
        guard Self.unlocked, canUseStore, sockets.count < 8 else { connection.cancel(); return }
        let id = UUID()
        sockets[id] = connection
        LiveCableIO.start(connection)
        Task { [weak self] in
            guard let self else { connection.cancel(); return }
            var timer = timeout(id, seconds: 5)
            defer {
                timer.cancel()
                sockets[id] = nil
                connection.cancel()
                if enrollID == id { cancelButton() }
            }
            do {
                let greeting = LivePairGreeting(beacon: beacon, challenge: ProbeInvitation.randomBytes())
                try await LivePairWire.send(.hello, JSONEncoder().encode(greeting), on: connection)
                let (kind, bytes) = try await LivePairWire.receive(connection)
                guard sockets[id] != nil, Self.unlocked else { return }
                switch kind {
                case .inspect: return
                case .reconnect:
                    guard let peer else { return }
                    try await LivePairProtocol.answer(on: connection, payload: bytes, peer: peer, greeting: greeting) { request in
                        guard self.sockets[id] != nil, self.peer == peer, Self.unlocked else { return .waiting }
                        return self.onRequest?(request) ?? .waiting
                    }
                case .enroll:
                    guard bytes.count == 32, peer == nil, enrollID == nil, attempts.allow() else { return }
                    enrollID = id
                    outbound?.cancel(); outbound = nil
                    timer.cancel()
                    timer = timeout(id, seconds: 90)
                    try await LivePairProtocol.enrollMac(on: connection, name: name, commitment: bytes, showCode: { code, pad in
                        self.refresh()
                        self.status.stringValue = "Enter \(code) in Annotate on \(pad)."
                        self.onReveal?()
                    }, approve: { code, pad in
                        guard self.enrollID == id, Self.unlocked else { return false }
                        return await withCheckedContinuation { continuation in
                            self.approval = continuation
                            self.refresh()
                            self.status.stringValue = "Approve only if \(pad) now shows \(code)."
                        }
                    }, remember: { record in
                        guard self.enrollID == id, self.peer == nil, Self.unlocked else { throw CancellationError() }
                        try self.store.add(record)
                        self.peer = record
                        self.refresh()
                    })
                default: throw LivePairWire.invalid
                }
            } catch {
                if enrollID == id {
                    cancelButton()
                    status.stringValue = peer == nil ? "Pairing ended. \(error)" : "Paired with \(peer!.name)."
                }
            }
        }
    }

    private func timeout(_ id: UUID, seconds: Int) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.sockets[id]?.cancel()
            if self?.enrollID == id { self?.cancelButton() }
        }
    }
}
