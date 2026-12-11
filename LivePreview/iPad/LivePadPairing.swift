import Network
import UIKit

@MainActor
final class LivePadPairing {
    private struct Route {
        let endpoint: NWEndpoint
        let cable: Bool
        let beacon: LivePairBeacon
    }
    private enum Operation { case inspect, pair, connect(Bool) }
    private weak var presenter: UIViewController?
    private let idle: () -> Bool
    private let receive: (UUID, ProbeInvitation) -> Void
    private let status: (String) -> Void
    private let revoked: () -> Void
    private let store = LivePairKeychain()
    private let staging = LivePairKeychain(account: "pairing-in-progress")
    private static weak var owner: LivePadPairing?
    private let stopPreference = "AnnotateLive.lastExplicitlyStoppedRun"
    private var peer: LivePairRecord?
    private var pending: LivePairRecord?
    private var wireless = [Route]()
    private var cableOffers = [UUID: LivePadCableTransport.Candidate]()
    private var cableInfo = [UUID: (LivePairBeacon, ContinuousClock.Instant)]()
    private var lastCableProbe = ContinuousClock.now.advanced(by: .seconds(-10))
    private var lastPoll = ContinuousClock.now.advanced(by: .seconds(-10))
    private var prompted = Set<UUID>()
    private var browser: NWBrowser?
    private var timer: Task<Void, Never>?
    private var attempt: Task<Void, Never>?
    private var operationID: UUID?
    private var connection: NWConnection?
    private var entry: CheckedContinuation<String?, Never>?
    private weak var codeAlert: UIAlertController?
    private weak var picker: LivePairPicker?
    private var attempts = LivePairAttempts()
    private var queued: (UUID, Operation)?
    private var canUseStore = false

    init(presenter: UIViewController, idle: @escaping () -> Bool,
         status: @escaping (String) -> Void, revoked: @escaping () -> Void,
         receive: @escaping (UUID, ProbeInvitation) -> Void) {
        self.presenter = presenter
        self.idle = idle
        self.status = status
        self.receive = receive
        self.revoked = revoked
    }

    func foreground(userSelected: Bool = false) {
        guard timer == nil, UIApplication.shared.isProtectedDataAvailable else { return }
        if let other = Self.owner, other !== self {
            guard userSelected && other.idle() && other.operationID == nil else { return }
            other.background()
        }
        Self.owner = self
        do { peer = try store.read(); pending = try staging.read(); canUseStore = true }
        catch { canUseStore = false; status(String(describing: error)); return }
        discover()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func discover() {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        parameters.prohibitedInterfaceTypes = [.cellular]
        let next = NWBrowser(for: .bonjourWithTXTRecord(type: LivePairBeacon.service, domain: "local."), using: parameters)
        browser = next
        next.browseResultsChangedHandler = { [weak self, weak next] results, _ in
            MainActor.assumeIsolated {
                guard let self, let next, self.browser === next else { return }
                self.wireless = results.compactMap { result in
                    LivePairBeacon(result: result).map { Route(endpoint: result.endpoint, cable: false, beacon: $0) }
                }
                self.picker?.reload()
                self.tick()
            }
        }
        next.stateUpdateHandler = { [weak self, weak next] state in
            MainActor.assumeIsolated {
                guard let self, let next, self.browser === next, case .failed = state else { return }
                next.cancel()
                self.browser = nil
                self.wireless.removeAll()
            }
        }
        next.start(queue: .main)
        LivePadCableTransport.shared.onCandidate = { [weak self] candidate in
            guard let self, candidate.lane == .pairing else { return }
            self.cableOffers = [candidate.sessionID: candidate]
            self.tick()
        }
    }

    func background() {
        timer?.cancel(); timer = nil
        browser?.cancel(); browser = nil
        if Self.owner === self {
            Self.owner = nil
            LivePadCableTransport.shared.onCandidate = nil
        }
        cancelAttempt()
        picker?.dismiss(animated: false)
        picker = nil
        wireless.removeAll()
        cableOffers.removeAll()
        cableInfo.removeAll()
        queued = nil
        peer = nil
        pending = nil
        canUseStore = false
    }

    private func cancelAttempt() {
        operationID = nil
        attempt?.cancel(); attempt = nil
        connection?.cancel(); connection = nil
        endEntry(nil)
        codeAlert?.dismiss(animated: false)
        codeAlert = nil
    }

    func stopped(run: String?) {
        if let run, UUID(uuidString: run) != nil { UserDefaults.standard.set(run, forKey: stopPreference) }
        queued = nil
        cancelAttempt()
    }

    private var routes: [Route] {
        let cabled = cableOffers.compactMap { id, candidate -> Route? in
            guard let (beacon, date) = cableInfo[id], date.duration(to: .now) < .seconds(15) else { return nil }
            return Route(endpoint: candidate.endpoint, cable: true, beacon: beacon)
        }
        return (cabled + wireless).sorted {
            if $0.cable != $1.cable { return $0.cable }
            return $0.beacon.name.localizedCaseInsensitiveCompare($1.beacon.name) == .orderedAscending
        }
    }

    private func tick() {
        guard canUseStore, idle(), UIApplication.shared.isProtectedDataAvailable else { return }
        if browser == nil { discover() }
        try? LivePadCableTransport.shared.startDiscovery()
        guard operationID == nil else { return }
        let choices = routes
        if let (id, op) = queued, let route = choices.first(where: { $0.beacon.instance == id }) {
            queued = nil
            work(route, op)
            return
        }
        if picker == nil, let peer = peer ?? pending, lastPoll.duration(to: .now) >= .seconds(3),
           let route = choices.first(where: { $0.beacon.tag == peer.discoveryTag($0.beacon.instance) }) {
            lastPoll = .now
            work(route, .connect(false))
            return
        }
        if peer == nil, picker == nil, presenter?.presentedViewController == nil,
           let route = choices.first(where: { $0.beacon.request && !prompted.contains($0.beacon.instance) }) {
            prompted.insert(route.beacon.instance)
            work(route, .pair)
            return
        }
        if lastCableProbe.duration(to: .now) >= .seconds(2), let (id, candidate) = cableOffers.first {
            lastCableProbe = .now
            work(Route(endpoint: candidate.endpoint, cable: true,
                       beacon: LivePairBeacon(instance: id, name: "USB Mac", request: false, record: nil)), .inspect)
        }
    }

    func choose() {
        foreground(userSelected: true)
        guard Self.owner === self else { status("Another Annotate window is connecting to the Mac."); return }
        guard canUseStore, let presenter, presenter.presentedViewController == nil else { return }
        let list = LivePairPicker()
        list.rows = { [weak self, weak list] in
            guard let self else { return [] }
            var rows = [(String, () -> Void)]()
            var seen = Set<UUID>()
            // Retain identified USB Macs in the picker while the host opens its next setup lane.
            var visible = routes
            for (id, entry) in cableInfo where entry.1.duration(to: .now) < .seconds(15) &&
                !visible.contains(where: { $0.beacon.instance == id && $0.cable }) {
                visible.insert(Route(endpoint: LiveCableIO.loopback(LiveCableLane.pairing.localPort),
                                     cable: true, beacon: entry.0), at: 0)
            }
            for route in visible {
                let host = route.beacon
                guard seen.insert(host.instance).inserted else { continue }
                if let peer, host.tag != peer.discoveryTag(host.instance) { continue }
                let label = host.name + (route.cable ? " · USB" : " · Wi-Fi")
                rows.append((label, { [weak self, weak list] in
                    list?.dismiss(animated: true) {
                        guard let self else { return }
                        self.picker = nil
                        let paired = (self.peer ?? self.pending)?.discoveryTag(host.instance) == host.tag
                        self.queued = (host.instance, paired ? .connect(true) : .pair)
                        self.tick()
                    }
                }))
            }
            if let peer = peer ?? pending {
                rows.append(("Forget " + peer.name, { [weak self, weak list] in
                    list?.dismiss(animated: true) { self?.forget() }
                }))
            }
            return rows
        }
        picker = list
        presenter.present(UINavigationController(rootViewController: list), animated: true)
    }

    private func forget() {
        guard let presenter else { return }
        let alert = UIAlertController(title: "Forget this Mac?", message: "Pair again to share with this Mac.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Forget Mac", style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try staging.forget()
                try store.forget()
                peer = nil
                pending = nil
                queued = nil
                cancelAttempt()
                revoked()
                status("Mac forgotten")
            } catch { status(String(describing: error)) }
        })
        presenter.present(alert, animated: true)
    }

    private func work(_ route: Route, _ operation: Operation) {
        if case .pair = operation, !attempts.allow() { status("Wait a minute before pairing again."); return }
        let params = NWParameters.tcp
        if route.cable {
            params.requiredInterfaceType = .loopback
            cableOffers.removeValue(forKey: route.beacon.instance)
            LivePadCableTransport.shared.selectCandidate(route.beacon.instance)
        } else { params.includePeerToPeer = true; params.prohibitedInterfaceTypes = [.cellular] }
        let socket = NWConnection(to: route.endpoint, using: params)
        let id = UUID()
        operationID = id
        connection = socket
        LiveCableIO.start(socket)
        attempt = Task { [weak self] in
            guard let self else { socket.cancel(); return }
            let timer = Task { [weak self] in
                let seconds = if case .pair = operation { 95 } else { 7 }
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self, operationID == id else { return }
                self.cancelAttempt()
                if case .pair = operation { self.status("Pairing expired. Start again for a new code.") }
            }
            defer {
                timer.cancel()
                socket.cancel()
                if route.cable { LivePadCableTransport.shared.releasePairingCandidate(route.beacon.instance) }
                if operationID == id { attempt = nil; operationID = nil; connection = nil }
                picker?.reload()
            }
            do {
                let hello = try await LivePairProtocol.greeting(on: socket)
                guard hello.beacon.instance == route.beacon.instance, operationID == id, idle() else { return }
                if route.cable { cableInfo[hello.beacon.instance] = (hello.beacon, .now) }
                if !hello.beacon.request { prompted.remove(hello.beacon.instance) }
                switch operation {
                case .inspect: try await LivePairWire.send(.inspect, on: socket)
                case .pair:
                    guard peer == nil else { return }
                    try await LivePairProtocol.enrollPad(on: socket, name: UIDevice.current.name, enter: { name in
                        guard self.operationID == id else { return nil }
                        return await self.enterCode(for: name)
                    }, matched: { code in self.status("Confirm \(code) on your Mac.") },
                    stage: { record in
                        guard self.operationID == id, self.idle(), self.peer == nil else { throw CancellationError() }
                        try self.staging.forget()
                        try self.staging.add(record)
                        self.pending = record
                    }, remember: { record in
                        guard self.operationID == id, self.idle() else { throw CancellationError() }
                        try self.finishEnrollment(record)
                        self.status("Paired with \(record.name). Choose a display to share on your Mac.")
                    })
                case .connect(let manual):
                    guard let peer = peer ?? pending else { return }
                    let blocked = UserDefaults.standard.string(forKey: stopPreference).flatMap(UUID.init(uuidString:))
                    let response = try await LivePairProtocol.request(on: socket, peer: peer, greeting: hello,
                        request: LivePairRequest(askToShare: manual, stoppedRun: manual ? nil : blocked))
                    guard operationID == id, (self.peer ?? pending) == peer, idle() else { return }
                    if self.peer == nil { try finishEnrollment(peer) }
                    if let run = response.runID, let text = response.invitation, manual || run != blocked {
                        let invitation = try ProbeInvitation.parse(text)
                        if manual { UserDefaults.standard.removeObject(forKey: stopPreference) }
                        receive(run, invitation)
                    } else if manual { status("Choose a display and click Share on \(peer.name).") }
                }
            } catch {
                guard operationID == id, idle() else { return }
                switch operation {
                case .pair: status((error as? ProbeFailure)?.description ?? "Pairing ended. Choose Connect to try again.")
                case .connect(true): status("Couldn’t reach the paired Mac.")
                default: break
                }
            }
        }
    }

    /// A lost final acknowledgement is recoverable: only a Mac that saved the same
    /// staged key can authenticate the next response. An abandoned staging item can be replaced.
    private func finishEnrollment(_ record: LivePairRecord) throws {
        guard pending == record, peer == nil else { throw LivePairWire.invalid }
        try store.add(record)
        peer = record
        pending = nil
        try? staging.forget()
    }

    private func enterCode(for name: String) async -> String? {
        guard let presenter, presenter.presentedViewController == nil else { return nil }
        let alert = UIAlertController(title: "Pair with \(name)", message: "Enter the six digits shown in Annotate on your Mac.", preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.placeholder = "Six-digit code"
            field.accessibilityLabel = "Mac pairing code"
            field.textContentType = .oneTimeCode
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.endEntry(nil) })
        alert.addAction(UIAlertAction(title: "Pair", style: .default) { [weak self, weak alert] _ in
            self?.endEntry(alert?.textFields?.first?.text)
        })
        return await withCheckedContinuation { continuation in
            entry = continuation
            codeAlert = alert
            presenter.present(alert, animated: true)
        }
    }

    private func endEntry(_ digits: String?) {
        let pending = entry
        entry = nil
        pending?.resume(returning: digits)
    }
}

@MainActor
private final class LivePairPicker: UITableViewController {
    var rows: () -> [(String, () -> Void)] = { [] }
    private var items = [(String, () -> Void)]()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Connect to a Mac"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        reload()
    }
    func reload() {
        guard isViewLoaded else { return }
        items = rows()
        tableView.reloadData()
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "Open Annotate on your Mac. Join the same Wi-Fi network, use Nearby Wi-Fi, or connect a USB data cable to a cable-capable host."
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = items[indexPath.row].0
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard items.indices.contains(indexPath.row) else { return }
        items[indexPath.row].1()
    }
}
