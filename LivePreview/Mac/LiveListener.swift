import Foundation
import Network
import Security

@MainActor
final class LiveListener {
    var onDiagnostic: ((String) -> Void)?
    private enum Phase { case idle, starting, offered, authenticating, connected, stopped }
    private let listener: NWListener
    private let destination: ProbeInvitation.Destination
    private let pin: Data
    private var phase = Phase.idle
    private var listenerReady = false
    private var registered = false
    private var token: Data?
    private var challenge: ChallengePeer?
    private weak var link: LiveLink?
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

    convenience init(listener: NWListener, address: IPv4Address, pin: Data) throws {
        try self.init(listener: listener, destination: .address(address), pin: pin)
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
                guard let self, self.phase == .starting || self.phase == .offered else { return }
                switch state {
                case .ready where self.phase == .starting:
                    self.listenerReady = true
                    self.onDiagnostic?("Listener ready")
                    self.offerIfReady()
                case .waiting(let error):
                    if case .bonjour = self.destination {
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
            guard let self, self.phase == .starting || self.phase == .offered else { return }
            self.fail("The private invitation expired.")
        }
    }

    private func offerIfReady() {
        guard phase == .starting, listenerReady else { return }
        if case .bonjour = destination, !registered { return }
        guard let port = listener.port else { fail("The listener has no bound port."); return }
        let token = ProbeInvitation.randomBytes()
        self.token = token
        phase = .offered
        let deliver = onInvitation
        onInvitation = nil
        deliver?(ProbeInvitation(destination: destination, port: port, pin: pin, token: token))
    }

    private func accept(_ connection: NWConnection) {
        guard phase == .offered, let token else { connection.cancel(); return }
        phase = .authenticating
        self.token = nil
        listener.cancel()
        onDiagnostic?("Received a connection; checking TLS")
        let peer = ChallengePeer(role: .mac, connection: connection, token: token) { [weak self] result in
            if case .failure(let error) = result { self?.fail(error.description) }
        }
        challenge = peer
        peer.onObservation = { [weak self] event in self?.onDiagnostic?(event.summary) }
        LiveLink.start(peer) { [weak self] link in
            guard let self, self.phase == .authenticating else { link.stop(); return }
            self.link = link
            self.phase = .connected
            self.challenge = nil
            let deliver = self.onReady
            self.onReady = nil
            self.onError = nil
            deliver?(link)
        }
    }

    func stop() {
        guard phase != .stopped else { return }
        phase = .stopped
        token = nil
        onInvitation = nil
        onReady = nil
        onError = nil
        onDiagnostic = nil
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
