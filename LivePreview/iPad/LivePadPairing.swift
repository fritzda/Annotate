import CoreBluetooth
import Network
import UIKit

struct LivePadRouteActivity {
    let run: UUID
    let route: LiveMediaRoute
    let live: Bool
}

private enum PadDiscoveryMode: String, CaseIterable {
    case automatic = "Automatic", cable = "USB only", wifi = "Wi-Fi only", bluetooth = "Bluetooth only"
}

@MainActor
final class LivePadPairing {
    private struct Route {
        let endpoint: NWEndpoint
        let cable: Bool
        let beacon: LivePairBeacon
        var bluetooth = false
        var lane: LiveSetupLane { bluetooth ? .bluetooth : cable ? .cable : .wifi }
        var medium: String { bluetooth ? "Bluetooth" : cable ? "USB" : "Wi-Fi" }
    }
    private enum Operation { case inspect, pair, connect(Bool) }
    private weak var presenter: UIViewController?
    private let idle: () -> Bool
    private let session: () -> LivePadRouteActivity?
    private var automaticRun: UUID?
    private var manualRun: UUID?

    func setAutomatic(_ enabled: Bool, run: UUID) {
        automaticRun = enabled && manualRun != run ? run : nil
        refreshDiscovery()
    }
    private var lastOfferedRun: UUID?
    private var outstandingOffer: (run: UUID, deadline: ContinuousClock.Instant)?
    private var failures = LiveRouteFailures()
    private var setupRetry = [LiveSetupLane: ContinuousClock.Instant]()
    private let discoveryPreference = "AnnotateLive.discoveryMode"
    private var discoveryMode: PadDiscoveryMode {
        UserDefaults.standard.string(forKey: discoveryPreference).flatMap(PadDiscoveryMode.init(rawValue:)) ?? .automatic
    }
    private var scansWiFi: Bool { discoveryMode == .wifi || discoveryMode == .automatic }
    private var scansUSB: Bool { discoveryMode == .cable || discoveryMode == .automatic }
    private var scansBluetooth: Bool {
        if discoveryMode == .bluetooth { return true }
        guard discoveryMode == .automatic else { return false }
        if UserDefaults.standard.object(forKey: bluetoothPreference) != nil {
            return UserDefaults.standard.bool(forKey: bluetoothPreference)
        }
        return CBManager.authorization == .allowedAlways
    }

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
    private let bluetoothPreference = "AnnotateLive.bluetoothDiscovery"
    private var bluetoothIDs = Set<UUID>()
    private var bluetoothInfo = [UUID: (LivePairBeacon, ContinuousClock.Instant)]()
    private var lastBluetoothProbe = ContinuousClock.now.advanced(by: .seconds(-10))
    private var lastPoll = ContinuousClock.now.advanced(by: .seconds(-10))
    private var browser: NWBrowser?
    private var discoveringBluetooth = false
    private var timer: Task<Void, Never>?
    private var attempt: Task<Void, Never>?
    private var operationID: UUID?
    private var connection: NWConnection?
    private var entry: CheckedContinuation<String?, Never>?
    private weak var codeAlert: UIAlertController?
    private weak var picker: LivePairPicker?
    private var attempts = LivePairAttempts()
    private var queued: (UUID, String, Operation)?
    private var canUseStore = false

    init(presenter: UIViewController, idle: @escaping () -> Bool,
         session: @escaping () -> LivePadRouteActivity? = { nil },
         status: @escaping (String) -> Void, revoked: @escaping () -> Void,
         receive: @escaping (UUID, ProbeInvitation) -> Void) {
        self.presenter = presenter
        self.idle = idle
        self.session = session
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
        refreshDiscovery()
        LivePadCableTransport.shared.onCandidate = { [weak self] candidate in
            guard let self, candidate.lane == .pairing else { return }
            self.cableOffers = [candidate.sessionID: candidate]
            self.tick()
        }
    }

    func refreshDiscovery() {
        guard Self.owner === self, canUseStore, UIApplication.shared.isProtectedDataAvailable else { return }
        let active = openAutomaticSession
        let healthy = discoveryMode == .automatic && active?.live == true ? active?.route : nil
        if scansWiFi && LiveSetupLane.wifi.shouldDiscover(whileHealthy: healthy) {
            if browser == nil { discoverWiFi() }
        } else if let browser {
            self.browser = nil
            browser.cancel()
            wireless.removeAll()
        }
        let bluetooth = scansBluetooth && LiveSetupLane.bluetooth.shouldDiscover(whileHealthy: healthy)
        guard bluetooth != discoveringBluetooth else { return }
        discoveringBluetooth = bluetooth
        if bluetooth { discoverBluetooth() }
        else {
            LivePadBluetoothTransport.shared.endDiscovery()
            bluetoothIDs.removeAll()
            bluetoothInfo.removeAll()
        }
    }

    private func discoverWiFi() {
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
    }

    private func discoverBluetooth() {
        let bluetooth = LivePadBluetoothTransport.shared
        bluetooth.onCandidate = { [weak self] candidate in
            guard candidate.lane == .pairing else { return }
            self?.bluetoothIDs.insert(candidate.id); self?.tick()
        }
        bluetooth.onLost = { [weak self] id in
            self?.bluetoothIDs.remove(id); self?.bluetoothInfo[id] = nil; self?.picker?.reload()
        }
        bluetooth.onStatus = { [weak self] message in
            guard let self, session()?.live != true else { return }
            status(message)
        }
        do { try bluetooth.discover() } catch { status(String(describing: error)) }
    }

    func background() {
        timer?.cancel(); timer = nil
        browser?.cancel(); browser = nil
        discoveringBluetooth = false
        if Self.owner === self {
            Self.owner = nil
            LivePadCableTransport.shared.onCandidate = nil
            let bluetooth = LivePadBluetoothTransport.shared
            bluetooth.onCandidate = nil; bluetooth.onLost = nil; bluetooth.onStatus = nil; bluetooth.endDiscovery()
        }
        cancelAttempt()
        picker?.dismiss(animated: false)
        picker = nil
        wireless.removeAll()
        cableOffers.removeAll()
        cableInfo.removeAll()
        bluetoothIDs.removeAll(); bluetoothInfo.removeAll()
        queued = nil
        outstandingOffer = nil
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
        outstandingOffer = nil
        automaticRun = nil
        if let run, UUID(uuidString: run) != nil { UserDefaults.standard.set(run, forKey: stopPreference) }
        queued = nil
        cancelAttempt()
    }

    func finishedOffer(run: String?) {
        if run.flatMap(UUID.init(uuidString:)) == outstandingOffer?.run { outstandingOffer = nil }
    }

    func mediaFailed(_ invitation: ProbeInvitation, run: String?) {
        finishedOffer(run: run)
        guard let run, let id = UUID(uuidString: run) else { return }
        failures.record(LiveMediaRoute(invitation), run: id)
    }

    private var openAutomaticSession: LivePadRouteActivity? {
        guard let current = session(), current.run == automaticRun else { return nil }
        return current
    }

    private func canWork(_ operation: Operation) -> Bool {
        if idle() { return true }
        guard openAutomaticSession != nil else { return false }
        switch operation {
        case .inspect, .connect(false): return true
        default: return false
        }
    }

    private var routes: [Route] {
        let cabled = cableOffers.compactMap { id, candidate -> Route? in
            guard let (beacon, date) = cableInfo[id], date.duration(to: .now) < .seconds(15) else { return nil }
            return Route(endpoint: candidate.endpoint, cable: true, beacon: beacon)
        }
        let bluetooth = bluetoothIDs.compactMap { id -> Route? in
            guard let (beacon, date) = bluetoothInfo[id], date.duration(to: .now) < .seconds(15) else { return nil }
            return Route(endpoint: LiveCableIO.loopback(LiveBluetoothLane.pairing.localPort), cable: false, beacon: beacon, bluetooth: true)
        }
        return (cabled + bluetooth + wireless).sorted {
            if $0.lane.priority != $1.lane.priority { return $0.lane.priority < $1.lane.priority }
            return $0.beacon.name.localizedCaseInsensitiveCompare($1.beacon.name) == .orderedAscending
        }
    }

    private func tick() {
        let active = openAutomaticSession
        guard canUseStore, idle() || active != nil, UIApplication.shared.isProtectedDataAvailable else { return }
        refreshDiscovery()
        if scansUSB { try? LivePadCableTransport.shared.startDiscovery() }
        guard operationID == nil else { return }
        let choices = routes
        if let (id, medium, op) = queued, let route = choices.first(where: { $0.beacon.instance == id && $0.medium == medium }) {
            queued = nil
            work(route, op)
            return
        }
        if let offer = outstandingOffer, offer.deadline <= .now { outstandingOffer = nil }
        let blocked = failures.suppressed(for: active?.run ?? lastOfferedRun)
        if picker == nil, outstandingOffer == nil, let peer = peer ?? pending, lastPoll.duration(to: .now) >= .seconds(3),
           let route = choices.first(where: { route in
               guard route.beacon.tag == peer.discoveryTag(route.beacon.instance),
                     setupRetry[route.lane].map({ $0 <= .now }) ?? true,
                     route.lane.paths.contains(where: { !blocked.contains($0) }) else { return false }
               return active.map { !$0.live || route.lane.priority < $0.route.priority } ?? true
           }) {
            lastPoll = .now
            work(route, .connect(false))
            return
        }
        if scansUSB, active?.live != true || active?.route != .cable,
           lastCableProbe.duration(to: .now) >= .seconds(2), let (id, candidate) = cableOffers.first {
            lastCableProbe = .now
            work(Route(endpoint: candidate.endpoint, cable: true,
                       beacon: LivePairBeacon(instance: id, request: false, record: nil)), .inspect)
            return
        }
        let unknown = ContinuousClock.now.advanced(by: .seconds(-60))
        if scansBluetooth, active?.live != true, lastBluetoothProbe.duration(to: .now) >= .seconds(3),
           let id = bluetoothIDs.min(by: { (bluetoothInfo[$0]?.1 ?? unknown) < (bluetoothInfo[$1]?.1 ?? unknown) }) {
            lastBluetoothProbe = .now
            let beacon = LivePairBeacon(instance: id, request: false, record: nil)
            work(Route(endpoint: LiveCableIO.loopback(LiveBluetoothLane.pairing.localPort), cable: false,
                       beacon: beacon, bluetooth: true), .inspect)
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
            var seen = Set<String>()
            // Retain identified USB Macs in the picker while the host opens its next setup lane.
            var visible = routes
            for (id, entry) in cableInfo where entry.1.duration(to: .now) < .seconds(15) &&
                !visible.contains(where: { $0.beacon.instance == id && $0.cable }) {
                visible.insert(Route(endpoint: LiveCableIO.loopback(LiveCableLane.pairing.localPort),
                                     cable: true, beacon: entry.0), at: 0)
            }
            for route in visible {
                let host = route.beacon
                guard seen.insert(host.instance.uuidString + route.medium).inserted else { continue }
                let remembered = peer ?? pending
                let matches = remembered?.discoveryTag(host.instance) == host.tag
                if !matches && (peer != nil || !host.request) { continue }
                let name = matches ? (remembered?.name ?? LivePairBeacon.publicName) : LivePairBeacon.publicName
                let label = name + " · " + route.medium
                rows.append((label, { [weak self, weak list] in
                    list?.dismiss(animated: true) {
                        guard let self else { return }
                        self.picker = nil
                        let paired = (self.peer ?? self.pending)?.discoveryTag(host.instance) == host.tag
                        self.queued = (host.instance, route.medium, paired ? .connect(true) : .pair)
                        self.tick()
                    }
                }))
            }
            rows.append(("Discovery · " + discoveryMode.rawValue, { [weak self] in self?.chooseDiscovery() }))
            let scanning = scansBluetooth
            if discoveryMode == .automatic {
                rows.append((scanning ? "Stop Bluetooth discovery" : "Find Macs over Bluetooth", { [weak self] in
                    guard let self else { return }
                    UserDefaults.standard.set(!scanning, forKey: self.bluetoothPreference)
                    self.refreshDiscovery()
                    self.picker?.reload()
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

    private func chooseDiscovery() {
        guard let picker else { return }
        let alert = UIAlertController(title: "Connection discovery", message: nil, preferredStyle: .alert)
        for choice in PadDiscoveryMode.allCases {
            alert.addAction(UIAlertAction(title: choice.rawValue, style: .default) { [weak self] _ in
                guard let self, idle() else { return }
                cancelAttempt()
                queued = nil
                UserDefaults.standard.set(choice.rawValue, forKey: discoveryPreference)
                if choice == .automatic || choice == .bluetooth { UserDefaults.standard.set(true, forKey: bluetoothPreference) }
                if !scansUSB { LivePadCableTransport.shared.stop(); cableOffers.removeAll(); cableInfo.removeAll() }
                refreshDiscovery()
                tick()
                self.picker?.reload()
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        picker.present(alert, animated: true)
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
        } else if route.bluetooth { params.requiredInterfaceType = .loopback }
        else { params.includePeerToPeer = true; params.prohibitedInterfaceTypes = [.cellular] }
        let socket = NWConnection(to: route.endpoint, using: params)
        let id = UUID()
        operationID = id
        connection = socket
        attempt = Task { [weak self] in
            guard let self else { socket.cancel(); return }
            let timer = Task { [weak self] in
                let seconds = if case .pair = operation { 95 } else { route.bluetooth ? 48 : 7 }
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self, operationID == id else { return }
                if case .connect = operation { self.setupRetry[route.lane] = .now.advanced(by: .seconds(15)) }
                self.cancelAttempt()
                if case .pair = operation { self.status("Pairing expired. Start again for a new code.") }
            }
            defer {
                timer.cancel()
                socket.cancel()
                if route.cable { LivePadCableTransport.shared.releasePairingCandidate(route.beacon.instance) }
                if route.bluetooth { LivePadBluetoothTransport.shared.release(id) }
                if operationID == id { attempt = nil; operationID = nil; connection = nil }
                picker?.reload()
            }
            do {
                if route.bluetooth {
                    try await LivePadBluetoothTransport.shared.readyForPairing(id: route.beacon.instance, lease: id)
                    try Task.checkCancellation()
                }
                LiveCableIO.start(socket)
                let hello = try await LivePairProtocol.greeting(on: socket)
                guard hello.beacon.instance == route.beacon.instance, operationID == id, canWork(operation) else { return }
                if route.cable { cableInfo[hello.beacon.instance] = (hello.beacon, .now) }
                if route.bluetooth { bluetoothInfo[hello.beacon.instance] = (hello.beacon, .now) }
                switch operation {
                case .inspect: try await LivePairWire.send(.inspect, on: socket)
                case .pair:
                    guard peer == nil, hello.beacon.request else {
                        status("On the Mac, click Pair an iPad to begin.")
                        return
                    }
                    try await LivePairProtocol.enrollPad(on: socket, name: "iPad", enter: { name in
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
                    let active = openAutomaticSession
                    let hint = LivePairRouteHint(lane: route.lane, session: active?.run, failedRun: failures.run,
                                                 failed: manual ? [] : Array(failures.suppressed(for: active?.run ?? lastOfferedRun)))
                    let response = try await LivePairProtocol.request(on: socket, peer: peer, greeting: hello,
                        request: LivePairRequest(askToShare: manual, stoppedRun: manual ? nil : blocked, routeHint: hint))
                    guard operationID == id, (self.peer ?? pending) == peer, canWork(operation) else { return }
                    if self.peer == nil { try finishEnrollment(peer) }
                    if response.unavailableLane == route.lane {
                        setupRetry[route.lane] = .now.advanced(by: .seconds(20))
                        if manual { status("This route is unavailable on the Mac.") }
                        return
                    }
                    if let run = response.runID, let text = response.invitation, manual || run != blocked {
                        let invitation = try ProbeInvitation.parse(text)
                        if !manual, failures.suppressed(for: run).contains(LiveMediaRoute(invitation)) { return }
                        outstandingOffer = (run, .now.advanced(by: .seconds(60)))
                        lastOfferedRun = run
                        manualRun = manual ? run : nil
                        setAutomatic(response.automatic == true, run: run)
                        if manual { UserDefaults.standard.removeObject(forKey: stopPreference) }
                        receive(run, invitation)
                    } else if manual { status("Choose a display and click Share on \(peer.name).") }
                }
            } catch {
                guard operationID == id, canWork(operation) else { return }
                if case .connect = operation { setupRetry[route.lane] = .now.advanced(by: .seconds(15)) }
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
