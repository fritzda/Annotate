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
    private let store = LivePairKeychain()
    private let status = NSTextField(wrappingLabelWithString: "Open Annotate on your iPad to pair.")
    private let pair = NSButton()
    private let cancel = NSButton()
    private let forget = NSButton()
    private var listener: NWListener?
    private let cable = LiveMacCableTransport()
    private var sockets = [UUID: NWConnection]()
    private var enrollID: UUID?
    private var approval: CheckedContinuation<Bool, Never>?
    private var attempts = LivePairAttempts()
    private var outbound: Task<Void, Never>?
    private var canUseStore = false

    override init() {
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
            canUseStore = true
            guard listener == nil else { refresh(); return }
            let parameters = NWParameters.tcp
            parameters.acceptLocalOnly = true
            parameters.includePeerToPeer = true
            parameters.prohibitedInterfaceTypes = [.cellular]
            let socket = try NWListener(using: parameters)
            listener = socket
            socket.stateUpdateHandler = { [weak self, weak socket] state in
                MainActor.assumeIsolated {
                    guard let self, let socket, self.listener === socket else { return }
                    switch state {
                    case .ready:
                        if LiveMacCableTransport.isAvailable, let port = socket.port {
                            self.cable.startPairing(sessionID: self.instance, port: port)
                        }
                    case .failed(let error):
                        self.stop()
                        self.status.stringValue = "Device discovery failed (\(error)). Choose Pair to retry."
                    case .waiting(let error): self.status.stringValue = "Waiting for the local network (\(error))."
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { if let self { self.accept(connection) } else { connection.cancel() } }
            }
            refresh()
            socket.start(queue: .main)
        } catch { canUseStore = false; status.stringValue = String(describing: error) }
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
        if listener == nil || !canUseStore { start() }
        guard listener != nil, canUseStore, peer == nil, enrollID == nil else { return }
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
        listener?.cancel()
        listener = nil
        cable.stop()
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
