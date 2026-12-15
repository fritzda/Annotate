import Foundation
import Network
#if os(iOS)
import UIKit
#endif

/// The iPad accepts the host-opened USB connection, then joins it to its own TLS client's local socket.
/// Only a locally selected session can connect a pair of sockets. All three listeners are loopback-only.
@MainActor
final class LivePadCableTransport {
    struct Candidate {
        let sessionID: UUID
        let lane: LiveCableLane
        var endpoint: NWEndpoint { LiveCableIO.loopback(lane.localPort) }
    }

    static let shared = LivePadCableTransport()
    var onCandidate: ((Candidate) -> Void)?
    private var selected: UUID?
    private var releaseAfterPairing: UUID?
    private var listeners = [NWListener]()
    private var ready = Set<UInt16>()
    private var offers = [LiveCableLane: (id: UUID, socket: NWConnection)]()
    private var announced = Set<LiveCableLane>()
    private var clients = [LiveCableLane: NWConnection]()
    private var bridges = [LiveCableLane: Task<Void, Never>]()
    private var reading = [UUID: NWConnection]()
    private var waiting: ((Result<Void, Error>) -> Void)?
    private var timeout: Task<Void, Never>?
    private var generation = UUID()
    private var currentLease: UUID?
#if os(iOS)
    private var background: NSObjectProtocol?
#endif

    /// F10 can start discovery while the connection sheet is visible, then select a candidate before dialing its endpoint.
    func startDiscovery() throws {
        guard listeners.isEmpty else { return }
        do {
            try listen(port: LiveCableLane.devicePort, lane: nil)
            for lane in LiveCableLane.allCases { try listen(port: lane.localPort, lane: lane) }
        } catch { stop(); throw error }
#if os(iOS)
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.applicationDidEnterBackground() } }
#endif
    }

    func selectCandidate(_ id: UUID) {
        releaseAfterPairing = nil
        guard selected != id else { return }
        for task in bridges.values { task.cancel() }
        bridges.removeAll()
        for stream in clients.values { stream.cancel() }
        clients.removeAll()
        selected = id
    }

    func prepare(sessionID: UUID, lease: UUID = UUID(), completion: @escaping (Result<Void, Error>) -> Void) {
        complete(.failure(CancellationError()))
        currentLease = lease
        selectCandidate(sessionID)
        do { try startDiscovery() } catch { completion(.failure(error)); return }
        waiting = completion
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(14)) } catch { return }
            self?.complete(.failure(ProbeFailure("The invited Mac did not connect over USB. Check the data cable and open Annotate on the Mac.")))
        }
        checkReady()
    }

    /// A completed setup probe must release its choice so a different Mac or a restarted Mac can appear.
    func releasePairingCandidate(_ id: UUID) {
        guard currentLease == nil, selected == id else { return }
        if bridges[.pairing] == nil { selected = nil }
        else { releaseAfterPairing = id }
    }

    private func listen(port: NWEndpoint.Port, lane: LiveCableLane?) throws {
        let listener = try LiveCableIO.localListener(port)
        let run = generation
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == run else { return }
                switch state {
                case .ready: self.ready.insert(port.rawValue); self.checkReady()
                case .failed(let error), .waiting(let error): self.stop(reason: error)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.generation == run else { connection.cancel(); return }
                if let lane { self.acceptClient(connection, lane: lane) }
                else { self.acceptOffer(connection) }
            }
        }
        listeners.append(listener)
        listener.start(queue: .main)
    }

    private func acceptOffer(_ connection: NWConnection) {
        guard reading.count < 4 else { connection.cancel(); return }
        let id = UUID(), run = generation
        reading[id] = connection
        LiveCableIO.start(connection)
        Task { [weak self] in
            let deadline = Task { try await Task.sleep(for: .seconds(3)); connection.cancel() }
            defer { deadline.cancel(); self?.reading.removeValue(forKey: id) }
            do {
                let data = try await LiveCableIO.read(connection, count: 21)
                guard let self, generation == run, let offer = LiveCableLane.parseOffer(data),
                      bridges[offer.lane] == nil, selected == nil || selected == offer.session else {
                    connection.cancel(); return
                }
                offers.updateValue((offer.session, connection), forKey: offer.lane)?.socket.cancel()
                announced.remove(offer.lane)
                checkReady()
                match(offer.lane)
            } catch { connection.cancel() }
        }
    }

    private func acceptClient(_ connection: NWConnection, lane: LiveCableLane) {
        guard selected != nil, clients[lane] == nil, bridges[lane] == nil, offers[lane]?.id == selected else {
            connection.cancel(); return
        }
        clients[lane] = connection
        LiveCableIO.start(connection)
        match(lane)
    }

    private func match(_ lane: LiveCableLane) {
        guard let selected, let offer = offers[lane], offer.id == selected, let client = clients[lane] else { return }
        offers[lane] = nil
        clients[lane] = nil
        let run = generation
        bridges[lane] = Task { [weak self] in
            defer {
                offer.socket.cancel(); client.cancel()
                if let self, generation == run, self.selected == selected {
                    bridges[lane] = nil
                    if lane == .pairing, currentLease == nil, releaseAfterPairing == selected {
                        self.selected = nil
                        releaseAfterPairing = nil
                    }
                }
            }
            do {
                try await LiveCableIO.send(Data([1]), to: offer.socket)
                try await LiveCableIO.relay(offer.socket, client)
            } catch { return }
        }
    }

    private func checkReady() {
        guard ready.count == 3 else { return }
        for (lane, offer) in offers where announced.insert(lane).inserted {
            onCandidate?(Candidate(sessionID: offer.id, lane: lane))
        }
        guard let selected, offers[.control]?.id == selected else { return }
        complete(.success(()))
    }

    private func complete(_ result: Result<Void, Error>) {
        timeout?.cancel()
        timeout = nil
        let callback = waiting
        waiting = nil
        callback?(result)
    }

    func applicationDidEnterBackground() { finishControlRelay() }

    func stop() { stop(reason: CancellationError()) }

    func release(lease: UUID) {
        if currentLease == lease { finishControlRelay() }
    }

    private func finishControlRelay() {
        // A completed TLS write can still be in the relay’s local socket. Retire discovery
        // immediately and let just this session’s established stream deliver its final records.
        let control = currentLease == nil ? nil : bridges.removeValue(forKey: .control)
        stop()
        guard let control else { return }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            control.cancel()
        }
        Task {
            await control.value
            timeout.cancel()
        }
    }

    private func stop(reason: Error) {
        generation = UUID()
        selected = nil
        releaseAfterPairing = nil
        currentLease = nil
        for listener in listeners { listener.cancel() }
        for stream in reading.values { stream.cancel() }
        for offer in offers.values { offer.socket.cancel() }
        for stream in clients.values { stream.cancel() }
        for task in bridges.values { task.cancel() }
        listeners.removeAll()
        reading.removeAll()
        offers.removeAll()
        announced.removeAll()
        clients.removeAll()
        bridges.removeAll()
        ready.removeAll()
#if os(iOS)
        if let background { NotificationCenter.default.removeObserver(background) }
        background = nil
#endif
        complete(.failure(reason))
    }
}
