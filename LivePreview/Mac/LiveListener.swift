import Foundation
import Network
import Security

@MainActor
final class LiveListener {
    var onDiagnostic: ((String) -> Void)?
    private enum Phase { case idle, starting, offered, initialHandshake, connected, paused, resumeHandshake, remembered, stopped }
    /// A normal share starts without an outstanding bearer ticket. A verified setup request issues the first one.
    var requiresRememberedRequest = false
    var allowsRememberedReturn: (() -> Bool)?
    var resumeDuration: Duration = .seconds(60)
    private let listener: NWListener
    private let destination: ProbeInvitation.Destination
    private let pin: Data
    private var cable: LiveMacCableTransport?
    private var bluetoothLease: UUID?
    private var phase = Phase.idle
    var hasStopped: Bool { phase == .stopped }
    var isPreparingOffer: Bool { phase == .starting }
    var hasResumeTicket: Bool { phase == .paused || phase == .resumeHandshake }
    private var listenerReady = false
    private var registered = false
    private var credential: ProbeInvitation?
    private var challenge: ChallengePeer?
    private var attempt: UUID?
    private var link: LiveLink?
    private var resumeDeadline: ContinuousClock.Instant?
    private var offerDeadline: ContinuousClock.Instant?
    private var expiryTask: Task<Void, Never>?
    private var onInvitation: ((ProbeInvitation) -> Void)?
    private var onReady: ((LiveLink) -> Void)?
    private var onError: ((String) -> Void)?

    convenience init(address: IPv4Address, identity: sec_identity_t, pin: Data) throws {
        guard ProbeInvitation.isPrivateLAN(address) else {
            throw ProbeFailure("Select a private IPv4 address on the Mac’s Wi-Fi interface.")
        }
        let listener = try FixtureTLS.listener(identity: identity, address: address, interface: .wifi)
        try self.init(listener: listener, address: address, pin: pin)
    }

    convenience init(peerToPeerIdentity identity: sec_identity_t, pin: Data) throws {
        let instance = UUID()
        let listener = try FixtureTLS.peerToPeerListener(identity: identity, instance: instance)
        try self.init(listener: listener, destination: .bonjour(instance), pin: pin)
    }

    convenience init(cableID: UUID, identity: sec_identity_t, pin: Data) throws {
        guard LiveMacCableTransport.isAvailable else {
            throw ProbeFailure("USB sharing requires the directly distributed cable-capable Mac host.")
        }
        let socket = try FixtureTLS.listener(identity: identity)
        try self.init(listener: socket, destination: .cable(cableID), pin: pin)
        cable = LiveMacCableTransport()
    }

    convenience init(listener: NWListener, address: IPv4Address, pin: Data) throws {
        try self.init(listener: listener, destination: .address(address), pin: pin)
    }

    convenience init(bluetoothID: UUID, identity: sec_identity_t, pin: Data) throws {
        try self.init(listener: FixtureTLS.listener(identity: identity), destination: .bluetooth(bluetoothID), pin: pin)
    }

    init(listener: NWListener, destination: ProbeInvitation.Destination, pin: Data) throws {
        guard pin.count == 32 else { throw ProbeFailure("The certificate pin is invalid.") }
        self.listener = listener
        self.destination = destination
        self.pin = pin
    }

    deinit { listener.cancel() }

    func start(onInvitation: @escaping (ProbeInvitation) -> Void, onReady: @escaping (LiveLink) -> Void,
               onError: @escaping (String) -> Void) {
        guard phase == .idle else { return }
        self.onInvitation = onInvitation
        self.onReady = onReady
        self.onError = onError
        phase = .starting
        if case .bonjour(let instance) = destination {
            listener.serviceRegistrationUpdateHandler = { [weak self] update in
                MainActor.assumeIsolated {
                    guard let self, self.phase == .starting,
                          case .add(.service(let name, _, _, _)) = update,
                          name == instance.uuidString.lowercased() else { return }
                    self.registered = true
                    self.onDiagnostic?("Bonjour service registered")
                    self.offerIfReady()
                }
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.phase != .stopped else { return }
                switch state {
                case .ready where self.phase == .starting:
                    self.listenerReady = true
                    self.onDiagnostic?("Listener ready")
                    self.offerIfReady()
                case .waiting(let error):
                    if self.phase != .starting && self.phase != .offered {
                        self.onDiagnostic?("Waiting for the local network (\(error)).")
                    } else if case .bonjour = self.destination {
                        self.onDiagnostic?("Waiting to register the local Bonjour service (\(error)).")
                    } else { self.fail("The Mac could not listen on the selected interface (\(error)).") }
                case .failed(let error): self.fail("The local listener failed (\(error)).")
                case .cancelled: self.fail("The local listener was canceled.")
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        listener.start(queue: .main)
        armOfferExpiry(after: .seconds(180))
    }

    private func offerIfReady() {
        guard phase == .starting, listenerReady else { return }
        if case .bonjour = destination, !registered { return }
        guard let port = listener.port else { fail("The listener has no bound port."); return }
        if case .cable(let sessionID) = destination {
            cable?.onStatus = { [weak self] message in self?.onDiagnostic?(message) }
            cable?.start(sessionID: sessionID, controlPort: port)
        }
        if case .bluetooth(let instance) = destination {
            bluetoothLease = LiveMacBluetoothTransport.shared.offer(.control, instance: instance, port: port,
                failure: { [weak self] reason in self?.fail(reason) }) {
                [weak self] message in self?.onDiagnostic?(message)
            }
        }
        if requiresRememberedRequest {
            phase = .remembered
            expiryTask?.cancel()
            expiryTask = nil
            offerDeadline = nil
            onInvitation = nil
            onDiagnostic?("Waiting for the paired iPad")
            return
        }
        let invitation = nextInvitation(port: clientPort(port))
        credential = invitation
        phase = .offered
        let deliver = onInvitation
        onInvitation = nil
        deliver?(invitation)
    }

    private func nextInvitation(port: NWEndpoint.Port) -> ProbeInvitation {
        ProbeInvitation(destination: destination, port: port, pin: pin, token: ProbeInvitation.randomBytes())
    }

    private func clientPort(_ actual: NWEndpoint.Port) -> NWEndpoint.Port {
        switch destination {
        case .bluetooth: ProbeInvitation.bluetoothPort
        case .cable: ProbeInvitation.cablePort
        default: actual
        }
    }

    /// A duplicate authenticated setup request may recover a lost setup reply without rotating its bearer ticket.
    func reusableOfferForRememberedPeer() -> ProbeInvitation? {
        guard allowsRememberedReturn?() == true, phase == .offered, offerIsOpen() else { return nil }
        return credential
    }

    /// Called only after the dedicated pairing channel authenticated the remembered iPad.
    func invitationForRememberedPeer() -> ProbeInvitation? {
        if requiresRememberedRequest, let existing = reusableOfferForRememberedPeer() { return existing }
        guard allowsRememberedReturn?() == true, phase == .offered || phase == .paused || phase == .remembered,
              let port = listener.port else { return nil }
        let fresh = nextInvitation(port: clientPort(port))
        credential = fresh
        phase = .offered
        resumeDeadline = nil
        armOfferExpiry(after: .seconds(30))
        return fresh
    }

    private func armOfferExpiry(after delay: Duration) {
        expiryTask?.cancel()
        let deadline = ContinuousClock.now.advanced(by: delay)
        offerDeadline = deadline
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, offerDeadline == deadline else { return }
            if phase == .starting { fail("The local listener did not start.") }
            else if phase == .offered || phase == .initialHandshake { expireTicket("The private invitation expired.") }
        }
    }

    private func expireTicket(_ message: String) {
        guard allowsRememberedReturn?() == true else { fail(message); return }
        // Destroy the old bearer ticket while retaining only the Mac's locally approved grant.
        phase = .remembered
        offerDeadline = nil
        attempt = nil
        credential = nil
        resumeDeadline = nil
        challenge?.cancel()
        challenge = nil
        onDiagnostic?("Waiting for the remembered iPad to authenticate again")
    }

    /// Only the owner of the active, locally authorized sharing session opens this window.
    @discardableResult
    func beginResumeWindow() -> Bool {
        if phase == .paused || phase == .resumeHandshake { return windowIsOpen() }
        guard phase == .connected, credential != nil else { return false }
        phase = .paused
        let deadline = ContinuousClock.now.advanced(by: resumeDuration)
        resumeDeadline = deadline
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, self.resumeDeadline == deadline else { return }
            self.expireTicket("The iPad did not return within 60 seconds. Sharing stopped.")
        }
        let previous = link
        link = nil
        previous?.onClose = nil
        previous?.onMessage = nil
        previous?.stop()
        return true
    }

    private func windowIsOpen() -> Bool {
        guard let resumeDeadline else { return false }
        guard ContinuousClock.now < resumeDeadline else {
            expireTicket("The iPad did not return within 60 seconds. Sharing stopped.")
            return false
        }
        return true
    }

    private func offerIsOpen() -> Bool {
        guard let offerDeadline else { return false }
        if ContinuousClock.now < offerDeadline { return true }
        expireTicket("The private invitation expired.")
        return false
    }

    private func accept(_ connection: NWConnection) {
        let resuming = phase == .paused
        guard (phase == .offered && offerIsOpen()) || (resuming && windowIsOpen()), let credential else {
            connection.cancel()
            return
        }
        phase = resuming ? .resumeHandshake : .initialHandshake
        // Only proof consumes a paired offer. An unrelated connection cannot invalidate its original deadline.
        let pairedOffer = !resuming && allowsRememberedReturn?() == true
        if !resuming && !pairedOffer { self.credential = nil }
        let id = UUID()
        attempt = id
        let peer = ChallengePeer(role: .mac, connection: connection, token: credential.token) { [weak self] result in
            guard let self, self.attempt == id, case .failure(let error) = result else { return }
            self.attempt = nil
            self.challenge = nil
            if resuming {
                guard self.windowIsOpen() else { return }
                self.phase = .paused
                self.onDiagnostic?("Resume candidate did not authenticate")
            } else if pairedOffer, self.allowsRememberedReturn?() == true {
                guard self.offerIsOpen() else { return }
                self.phase = .offered
                self.onDiagnostic?("Waiting for the paired iPad to authenticate")
            } else { self.expireTicket(error.description) }
        }
        challenge = peer
        if credential.usesBluetooth { peer.handshakeSeconds = 18 }
        onDiagnostic?("Received a connection; checking TLS")
        guard attempt == id else { return }
        peer.onObservation = { [weak self] event in
            guard let self, self.attempt == id else { return }
            self.onDiagnostic?(event.summary)
        }
        LiveLink.start(peer) { [weak self] link in
            guard let self, self.attempt == id, resuming ? self.windowIsOpen() : self.offerIsOpen(),
                  !pairedOffer || self.allowsRememberedReturn?() == true else { link.stop(); return }
            self.offerDeadline = nil
            self.attempt = nil
            self.challenge = nil
            self.expiryTask?.cancel()
            self.expiryTask = nil
            self.resumeDeadline = nil
            self.connected(link, port: credential.port)
        }
    }

    private func connected(_ link: LiveLink, port: NWEndpoint.Port) {
        if case .bluetooth = destination { link.usesBluetooth = true }
        self.link = link
        phase = .connected
        let next = nextInvitation(port: port)
        credential = next
        link.onRemoteStop = { [weak self] in
            guard let self, self.credential?.token == next.token else { return }
            self.stop()
        }
        link.issue(next) { [weak self, weak link] sent in
            guard let self, let link, self.link === link, self.phase == .connected else { return }
            if sent { self.onReady?(link) } else { self.fail("The iPad could not receive its resume invitation.") }
        }
    }

    func stop() {
        guard phase != .stopped else { return }
        phase = .stopped
        offerDeadline = nil
        credential = nil
        attempt = nil
        resumeDeadline = nil
        expiryTask?.cancel()
        expiryTask = nil
        onInvitation = nil
        onReady = nil
        onError = nil
        onDiagnostic = nil
        allowsRememberedReturn = nil
        cable?.stop()
        cable = nil
        if let bluetoothLease { LiveMacBluetoothTransport.shared.release(bluetoothLease) }
        bluetoothLease = nil
        listener.cancel()
        challenge?.cancel()
        challenge = nil
        link?.stop()
        link = nil
    }

    private func fail(_ reason: String) {
        let report = onError
        stop()
        report?(reason)
    }
}
