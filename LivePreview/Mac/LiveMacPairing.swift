import AppKit
import Network

@MainActor
final class LiveMacPairing: NSObject {
    private(set) var instance = UUID()
    let controls = NSStackView()
    var onReveal: (() -> Void)?
    var onForget: (() -> Void)?
    var onRequest: ((LivePairRequest) -> LivePairOffer)?
    var onControlChange: ((PairedControl) -> Void)?
    private(set) var peer: LivePairRecord? {
        didSet {
            if peer != oldValue { controlSettings = peer.map { PairedControlSettings(peer: $0, defaults: controlDefaults) } }
        }
    }
    private let store: any LivePairStoring
    private let controlDefaults: UserDefaults
    private var controlSettings: PairedControlSettings?
    private let makeWirelessListener: (NWParameters) throws -> NWListener
    private let status = NSTextField(wrappingLabelWithString: "Choose Pair an iPad to allow pairing for 90 seconds.")
    private let routeStatus = NSTextField(wrappingLabelWithString: "")
    private let pair = NSButton()
    private let cancel = NSButton()
    private let forget = NSButton()
    private let allowCursor = NSButton(checkboxWithTitle: "Allow cursor", target: nil, action: nil)
    private let allowSlides = NSButton(checkboxWithTitle: "Allow slide control", target: nil, action: nil)
    private weak var forgetSheet: NSWindow?
    private var listener: NWListener?
    private let cable = LiveMacCableTransport()
    private var wifiSelected = true
    private var cableSelected = LiveMacCableTransport.isAvailable
    private var cableOffered = false
    private var bluetoothSelected = false
    private var bluetoothLease: UUID?
    private var directListeners = [LiveSetupLane: NWListener]()
    private var wifiUnavailable = false
    private var bluetoothNotice: String?
    private var sockets = [UUID: (connection: NWConnection, lane: LiveSetupLane)]()
    private var enrollID: UUID?
    private var approval: CheckedContinuation<Bool, Never>?
    private var attempts = LivePairAttempts()
    private var enrollment = LiveEnrollmentWindow()
    private var outbound: Task<Void, Never>?
    private var canUseStore = false

    init(store: any LivePairStoring = LivePairKeychain(), controlDefaults: UserDefaults = .standard,
         makeWirelessListener: @escaping (NWParameters) throws -> NWListener = { try NWListener(using: $0) }) {
        self.store = store
        self.controlDefaults = controlDefaults
        self.makeWirelessListener = makeWirelessListener
        super.init()
        for (button, title, action) in [(pair, "Pair an iPad", #selector(pairButton)),
            (cancel, String(localized: "Cancel"), #selector(cancelButton)),
            (forget, String(localized: "Forget iPad"), #selector(forgetButton))] {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        pair.bezelColor = StudioChrome.mint
        forget.controlSize = .small
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.distribution = .fill
        controls.spacing = 8
        for (button, id, help) in [(allowCursor, "pairing.allowCursor", "Let the paired iPad control the pointer on the shared display."),
                                   (allowSlides, "pairing.allowSlides", "Let the paired iPad control the frontmost slideshow on the shared display.")] {
            button.target = self
            button.action = #selector(changeControl(_:))
            button.contentTintColor = StudioChrome.mint
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.setAccessibilityIdentifier(id)
            button.setAccessibilityHelp(help)
            button.toolTip = help
        }
        let buttons = NSStackView(views: [pair, cancel, allowCursor, allowSlides, forget])
        controls.addArrangedSubview(status)
        controls.addArrangedSubview(buttons)
        controls.addArrangedSubview(routeStatus)
        routeStatus.textColor = .secondaryLabelColor
        routeStatus.setAccessibilityIdentifier("pairingRoutes")
        routeStatus.isHidden = true
        status.setAccessibilityIdentifier("pairingStatus")
        for field in [status, routeStatus] {
            field.setContentCompressionResistancePriority(.required, for: .vertical)
            field.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true
        }
        refresh()
    }

    func allows(_ control: PairedControl, for share: LiveSharePeer?) -> Bool? {
        guard canUseStore, let share, share.isRemembered, share.permits(peer) else { return nil }
        return controlSettings?[control]
    }

    @objc private func changeControl(_ sender: NSButton) {
        guard canUseStore, Self.unlocked, let peer, (try? store.read()) == peer else { start(); return }
        let control: PairedControl = sender === allowCursor ? .cursor : .slides
        let enabled = sender.state == .on
        guard controlSettings?[control] != enabled else { return }
        controlSettings?[control] = enabled
        onControlChange?(control)
    }

    private static var unlocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session[kCGSessionOnConsoleKey as String] as? Bool == true && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    func start() {
        guard Self.unlocked else { stop(); return }
        let previous = peer
        do {
            peer = try store.read()
        } catch {
            stop()
            if previous != nil { onForget?() }
            status.stringValue = String(describing: error)
            return
        }
        if previous != nil, previous != peer {
            dismissForgetSheet()
            cancelEnrollment()
            closeConnections()
            stopWireless()
            stopDirect()
            instance = UUID()
            onForget?()
        }
        canUseStore = true
        updateListeners()
    }

    func useRoutes(wifi: Bool, cable: Bool, bluetooth: Bool) {
        guard wifiSelected != wifi || cableSelected != cable || bluetoothSelected != bluetooth else { return }
        wifiSelected = wifi
        cableSelected = cable
        bluetoothSelected = bluetooth
        if !bluetooth { bluetoothNotice = nil }
        let kept = LiveSetupLane.allCases.filter { lane in
            switch lane {
            case .wifi: wifi
            case .cable: cable
            case .bluetooth: bluetooth
            }
        }
        closeConnections(keeping: Set(kept))
        updateListeners()
    }

    func useBluetooth(_ enabled: Bool) {
        useRoutes(wifi: wifiSelected, cable: cableSelected, bluetooth: enabled)
    }

    private func updateListeners() {
        guard canUseStore, Self.unlocked, peer != nil || enrollment.isOpen() else {
            stopWireless()
            stopDirect()
            refresh()
            updateRouteStatus()
            return
        }
        updateDirect()
        if wifiSelected { startWireless() } else { stopWireless() }
        refresh()
        updateRouteStatus()
    }

    private func stopWireless() {
        let previous = listener
        listener = nil
        previous?.cancel()
        wifiUnavailable = false
    }

    private func startWireless() {
        guard listener == nil else { return }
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
            socket.newConnectionHandler = { [weak self, weak socket] connection in MainActor.assumeIsolated {
                guard let self, let socket, self.listener === socket else { connection.cancel(); return }
                self.accept(connection, on: .wifi)
            } }
            refresh()
            socket.start(queue: .main)
        } catch {
            wifiUnavailable = true
            updateRouteStatus()
        }
    }

    private func updateDirect() {
        updateDirect(.cable, enabled: cableSelected && LiveMacCableTransport.isAvailable)
        updateDirect(.bluetooth, enabled: bluetoothSelected)
    }

    /// Each relay has its own loopback destination so the incoming setup route survives older wire formats.
    private func updateDirect(_ lane: LiveSetupLane, enabled: Bool) {
        guard enabled else { stopDirect(lane); return }
        guard directListeners[lane] == nil else { return }
        do {
            let socket = try LiveCableIO.localListener(.any)
            directListeners[lane] = socket
            socket.stateUpdateHandler = { [weak self, weak socket] state in MainActor.assumeIsolated {
                guard let self, let socket, self.directListeners[lane] === socket else { return }
                switch state {
                case .ready:
                    guard let port = socket.port else { return }
                    if lane == .cable {
                        self.cableOffered = true
                        self.cable.startPairing(sessionID: self.instance, port: port)
                    } else {
                        self.bluetoothLease = LiveMacBluetoothTransport.shared.offer(.pairing, instance: self.instance, port: port) {
                            [weak self] message in self?.bluetoothNotice = message; self?.updateRouteStatus()
                        }
                    }
                    self.updateRouteStatus()
                case .failed(let error), .waiting(let error):
                    self.stopDirect(lane)
                    self.routeStatus.isHidden = false
                    self.routeStatus.stringValue = "Direct pairing is unavailable: \(error.localizedDescription)"
                default: break
                }
            } }
            socket.newConnectionHandler = { [weak self, weak socket] connection in MainActor.assumeIsolated {
                guard let self, let socket, self.directListeners[lane] === socket else { connection.cancel(); return }
                self.accept(connection, on: lane)
            } }
            socket.start(queue: .main)
        } catch {
            routeStatus.isHidden = false
            routeStatus.stringValue = "Direct pairing is unavailable: \(error.localizedDescription)"
        }
    }

    /// Discovery status is independent of the numeric code and local confirmation fields.
    private func updateRouteStatus() {
        var details = [String]()
        if wifiUnavailable {
            details.append("Wi-Fi discovery is unavailable. For Wi-Fi, allow Annotate in System Settings → Privacy & Security → Local Network.")
            if cableOffered { details.append("You can pair over a USB data cable.") }
            if !bluetoothSelected { details.append("Choose Bluetooth on the Mac to pair over Bluetooth.") }
        }
        if bluetoothSelected {
            details.append(bluetoothNotice ?? "On iPad, tap Connect and choose Find Macs over Bluetooth.")
        }
        routeStatus.stringValue = details.joined(separator: " ")
        routeStatus.isHidden = details.isEmpty
    }

    private func stopDirect() {
        stopDirect(.cable)
        stopDirect(.bluetooth)
    }

    private func stopDirect(_ lane: LiveSetupLane) {
        directListeners.removeValue(forKey: lane)?.cancel()
        if lane == .cable, cableOffered {
            cable.stop()
            cableOffered = false
        } else if lane == .bluetooth, let lease = bluetoothLease {
            LiveMacBluetoothTransport.shared.release(lease)
            bluetoothLease = nil
        }
    }

    private var beacon: LivePairBeacon {
        LivePairBeacon(instance: instance, request: peer == nil && enrollID == nil && enrollment.isOpen(), record: peer)
    }

    private func refresh() {
        let service = NWListener.Service(name: instance.uuidString.lowercased(), type: LivePairBeacon.service,
                                         domain: "local.", txtRecord: beacon.txt)
        if listener?.service != service { listener?.service = service }
        pair.title = approval != nil ? "Approve iPad" : "Pair an iPad"
        pair.isEnabled = approval != nil || (enrollID == nil && !enrollment.isOpen())
        pair.isHidden = peer != nil
        forget.isHidden = peer == nil
        allowCursor.isHidden = peer == nil
        allowSlides.isHidden = peer == nil
        allowCursor.state = controlSettings?[.cursor] == true ? .on : .off
        allowSlides.state = controlSettings?[.slides] == true ? .on : .off
        cancel.isHidden = enrollID == nil && outbound == nil
        if let peer { status.stringValue = String(localized: "Paired with \(peer.name)") }
        else if enrollID == nil { status.stringValue = outbound == nil ? "Choose Pair an iPad to allow pairing for 90 seconds." :
            "On your iPad, tap Connect and choose Annotate Mac." }
    }

    @objc private func pairButton() {
        guard Self.unlocked else { return }
        if approval != nil {
            guard enrollment.isOpen() else { cancelButton(); return }
            completeApproval(true)
            return
        }
        if !canUseStore { start() }
        guard canUseStore, peer == nil, enrollID == nil, !enrollment.isOpen() else { return }
        instance = UUID()
        enrollment.open()
        guard let deadline = enrollment.deadline else { return }
        outbound?.cancel()
        outbound = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, enrollment.deadline == deadline else { return }
            cancelButton()
        }
        updateListeners()
    }

    func closeEnrollmentWindow() {
        dismissForgetSheet()
        if enrollment.deadline != nil || enrollID != nil { cancelButton() }
    }

    @objc private func cancelButton() {
        cancelEnrollment()
        closeConnections()
        updateListeners()
    }

    private func cancelEnrollment() {
        outbound?.cancel()
        outbound = nil
        enrollment.close()
    }

    private func closeConnections(keeping allowed: Set<LiveSetupLane> = []) {
        for (id, socket) in sockets where !allowed.contains(socket.lane) {
            if enrollID == id {
                enrollID = nil
                completeApproval(false)
            }
            sockets[id] = nil
            socket.connection.cancel()
        }
    }

    @objc private func forgetButton() {
        guard canUseStore, Self.unlocked, let expectedPeer = peer, let window = controls.window, window.isVisible,
              window.attachedSheet == nil, forgetSheet == nil else { return }
        let expectedInstance = instance
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Forget this iPad?")
        alert.informativeText = String(localized: "Sharing with \(expectedPeer.name) will stop. Pair again to connect to this Mac.",
                                       comment: "The name belongs to the currently paired iPad.")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        let confirm = alert.addButton(withTitle: String(localized: "Forget iPad"))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        let sheet = alert.window
        forgetSheet = sheet
        // AppKit assigns only one key equivalent per button. Keep Escape local to this sheet.
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak sheet, weak cancel] event in
            guard let sheet, event.window === sheet, event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty else { return event }
            cancel?.performClick(nil)
            return nil
        }
        alert.beginSheetModal(for: window) { [weak self, weak window] response in
            if let escape { NSEvent.removeMonitor(escape) }
            guard let self, self.forgetSheet === sheet else { return }
            self.forgetSheet = nil
            guard response == .alertSecondButtonReturn, let window, window.isVisible, self.controls.window === window,
                  self.instance == expectedInstance, self.peer == expectedPeer, self.canUseStore, Self.unlocked else { return }
            guard (try? self.store.read()) == expectedPeer else { self.start(); return }
            self.forgetPeer()
        }
        cancel.keyEquivalent = "\r"
    }

    private func dismissForgetSheet() {
        guard let sheet = forgetSheet else { return }
        forgetSheet = nil
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }

    private func forgetPeer() {
        // End the display grant even if the Keychain cannot remove the persistent record.
        onForget?()
        do {
            try store.forget()
            controlSettings?.forget()
            peer = nil
            cancelButton()
            instance = UUID()
        } catch {
            stop()
            status.stringValue = "Sharing stopped. Couldn’t forget the iPad: \(error)"
        }
    }

    private func completeApproval(_ allowed: Bool) {
        let pending = approval
        approval = nil
        pending?.resume(returning: allowed)
    }

    func stop() {
        dismissForgetSheet()
        canUseStore = false
        peer = nil
        cancelEnrollment()
        closeConnections()
        stopWireless()
        stopDirect()
        instance = UUID()
        refresh()
    }

    private func accept(_ connection: NWConnection, on lane: LiveSetupLane) {
        guard Self.unlocked, canUseStore, peer != nil || enrollment.isOpen(), sockets.count < 8 else {
            connection.cancel(); return
        }
        let id = UUID()
        sockets[id] = (connection, lane)
        LiveCableIO.start(connection)
        Task { [weak self] in
            guard let self else { connection.cancel(); return }
            let timer = timeout(id, seconds: 5)
            defer {
                timer.cancel()
                sockets[id] = nil
                connection.cancel()
                if enrollID == id {
                    enrollID = nil
                    completeApproval(false)
                    if peer != nil { cancelEnrollment() }
                    updateListeners()
                }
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
                        return self.onRequest?(request.received(on: lane)) ?? .waiting
                    }
                case .enroll:
                    guard bytes.count == 32, peer == nil, enrollID == nil, enrollment.isOpen(), attempts.allow() else { return }
                    enrollID = id
                    timer.cancel()
                    try await LivePairProtocol.enrollMac(on: connection, name: "Mac", commitment: bytes, showCode: { code, pad in
                        guard self.enrollID == id, self.enrollment.isOpen() else { return }
                        self.refresh()
                        self.status.stringValue = "Enter \(code) in Annotate on \(pad)."
                        self.onReveal?()
                    }, approve: { code, pad in
                        guard self.enrollID == id, self.enrollment.isOpen(), Self.unlocked else { return false }
                        return await withCheckedContinuation { continuation in
                            self.approval = continuation
                            self.refresh()
                            self.status.stringValue = "Approve if \(pad) shows \(code). This iPad can then start cursor and slide control on the display you share."
                        }
                    }, remember: { record in
                        guard self.enrollID == id, self.enrollment.isOpen(), self.peer == nil, Self.unlocked else { throw CancellationError() }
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
            self?.sockets[id]?.connection.cancel()
            if self?.enrollID == id { self?.cancelButton() }
        }
    }
}
