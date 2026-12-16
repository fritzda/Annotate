import AppKit
import ApplicationServices
import Network

private struct HostReport: Codable {
    let runID: String
    let state: String
    let framesOffered: Int
    let inkUpdates: Int
    let strokeCount: Int
    let resumeCount: Int
    let message: String
    let connection: String
    let mediaRoute: String?
    let capturePhase: String
    let bluetoothControl: LiveBluetoothTraffic?
    let bluetoothFrameReceipts: Int?
    let bluetoothLastFrameRoundTripMs: Int?
    let bluetoothChannels: String?
}

#if ANNOTATE_DEVELOPMENT_INVITATIONS
private struct TabletInvitation: Encodable {
    let runID: String
    let invitation: String
}

#endif

private enum HostConnectionRoute: Int, CaseIterable {
    case local, nearby, cable, bluetooth, automatic

    init(_ media: LiveMediaRoute) {
        switch media {
        case .local: self = .local
        case .nearby: self = .nearby
        case .cable: self = .cable
        case .bluetooth: self = .bluetooth
        }
    }

    var media: LiveMediaRoute? {
        switch self {
        case .cable: .cable
        case .local: .local
        case .nearby: .nearby
        case .bluetooth: .bluetooth
        case .automatic: nil
        }
    }

    var title: String {
        switch self {
        case .local: "Local Wi-Fi"
        case .nearby: "Nearby Wi-Fi"
        case .cable: "USB-C Cable"
        case .bluetooth: "Bluetooth"
        case .automatic: "Automatic"
        }
    }
}

@main @MainActor
private enum LiveMacApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = HostWindow()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class HostWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 286),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    private let displays = NSPopUpButton(frame: .zero, pullsDown: false)
    private let route = NSPopUpButton(frame: .zero, pullsDown: false)
    private let allowSwitching = NSButton(checkboxWithTitle: "Allow iPad to switch among these displays", target: nil, action: nil)
    private let text = NSTextField(wrappingLabelWithString: "Choose the Mac display to share with your iPad.")
    private let action = NSButton(title: "Share with iPad", target: nil, action: nil)
    private let pairing = LiveMacPairing()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var screens = [HostDisplayGrant]()
    private var current: UUID?
    private var sharePeer: LiveSharePeer?
    private var accessibilityPromptRun: UUID?
    private var lastRun: UUID?
    private var documents = HostDisplaySession()
    private var macAdditions = MacInkAdditions()
    private var heldSlideSteps = Set<SlideInkSettlement>()
    var slideInkHeld: Bool { !heldSlideSteps.isEmpty }
    private var overlays = [UUID: LiveMacInk]()
    var annotationsVisible = true {
        didSet {
            guard oldValue != annotationsVisible else { return }
            for overlay in overlays.values { overlay.setVisible(annotationsVisible) }
        }
    }
    private var identity: FixtureIdentity?
    private var activeRoute: HostConnectionRoute?
    private var frameRoundTripMs: Int?
    private var routeCandidate: LiveListener?
    private var candidateRoute: HostConnectionRoute?
    private var proposal: UUID?
    private var failedRoutes = LiveRouteFailures()
    private var pendingOffer: LivePendingRouteOffer?
    private var automatic: Bool { route.indexOfSelectedItem == HostConnectionRoute.automatic.rawValue }
    private var routeAfterDrain: (() -> Bool)?
    private var candidateTimeout: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var listeningAddress: IPv4Address?
    private var studio: LiveStudioMac?
    var onStudioControl: ((Data, LiveLink) -> Bool)?
    var onStudioDisplayChange: ((UUID?, LiveLink?) -> Void)?
    var authorizedDisplays: [LiveDisplayDescriptor] { documents.catalog }
    var activeDisplayHandle: UUID? { documents.selection }
    var activeDisplayEpoch: UUID? { state == "live" ? documents.epoch : nil }
    var acceptsPeerDrawing: Bool { documents.acceptsInk(epoch: documents.epoch) }
    var activeScreen: NSScreen? { documents.active?.grant.authorizedScreen() }
    var cursorDisplayEpoch: UUID? { !documents.videoFrozen && offeredFirstPicture ? activeDisplayEpoch : nil }
    var cursorPeerName: String? { sharePeer?.isRemembered == true ? pairing.peer?.name : nil }
    var pairedControlShareID: UUID? {
        guard let sharePeer, sharePeer.isRemembered, sharePeer.permits(pairing.peer) else { return nil }
        return current
    }
    var pairedCursorAllowed: Bool? { link == nil ? nil : pairing.allows(.cursor, for: sharePeer) }
    var pairedSlidesAllowed: Bool? { link == nil ? nil : pairing.allows(.slides, for: sharePeer) }

    func requestControlAccessibility() {
        guard let current, link != nil, cursorDisplayEpoch != nil, accessibilityPromptRun != current, !AXIsProcessTrusted() else { return }
        accessibilityPromptRun = current
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    var activeDrawing: LiveInk? { documents.active?.drawing }
    var activeHistory: LiveInkHistory? { documents.active?.history }
    var activeOverlay: LiveMacInk? { documents.selection.flatMap { overlays[$0] } }
    private var listener: LiveListener?
    private var link: LiveLink?
    private var peerGeneration: UUID?
    private var capture: LiveDisplayCapture?
    private var captureStart: Task<Void, Never>?
    private var offeredFirstPicture = false
    private var frozenGrantWatch: Task<Void, Never>?
    private var pausedDisplayWatch: Task<Void, Never>?
    private var state = "idle"
    private var connectionPhase = "idle"
    private var capturePhase = "idle"
    private var frames = 0
    private var updates = 0
    private var strokes = 0
    private var resumeCount = 0
    private var lastWrite = Date.distantPast
    private var wifiAddress: IPv4Address?
    private var lease: Int32 = -1
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AnnotateLive", isDirectory: true)
    private var invitationURL: URL { directory.appendingPathComponent("invitation.json") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        studio = LiveStudioMac(host: self)
        window.title = "Annotate Live"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = StudioChrome.graphite
        action.bezelColor = StudioChrome.mint
        allowSwitching.contentTintColor = StudioChrome.mint
        window.delegate = self
        window.isReleasedWhenClosed = false
        displays.target = self
        displays.action = #selector(macSelectedDisplay)
        displays.setAccessibilityLabel("Mac display")
        route.addItems(withTitles: HostConnectionRoute.allCases.map(\.title))
#if ANNOTATE_DEVELOPMENT_INVITATIONS
        let args = CommandLine.arguments.dropFirst().filter { $0 != "--development-invitations" }
        let initialRoute: HostConnectionRoute = if args.first != "--share" || args.count != 4 || args[2] == "automatic" { .automatic }
            else if args[2] == "nearby" { .nearby }
            else if args[2] == "usb" { .cable }
            else if args[2] == "bluetooth" { .bluetooth }
            else { .local }
#else
        let initialRoute = HostConnectionRoute.automatic
#endif
        route.selectItem(at: initialRoute.rawValue)
        scopePairing(to: initialRoute)
        route.menu?.autoenablesItems = false
        route.item(at: HostConnectionRoute.cable.rawValue)?.isEnabled = LiveMacCableTransport.isAvailable
        route.target = self
        route.action = #selector(macSelectedRoute)
        allowSwitching.target = self
        allowSwitching.action = #selector(changeDisplayAccess)
        route.setAccessibilityLabel("Connection")
        HostSharingLayout.install(in: window, displays: displays, route: route, action: action,
                                  allowSwitching: allowSwitching, cursorControl: studio?.cursorControl,
                                  slideControl: studio?.slideControl, text: text, pairing: pairing)
        window.center()
        action.target = self
        action.action = #selector(toggle)
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Annotate Live", action: #selector(reveal), keyEquivalent: "").target = self
        studio?.menuItems.forEach { menu.addItem($0) }
        menu.addItem(withTitle: "Stop Sharing", action: #selector(stopButton), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Annotate Live", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        item.button?.image = NSImage(systemSymbolName: "ipad.and.arrow.forward", accessibilityDescription: "Annotate Live")
        if item.button?.image == nil { item.button?.title = "iPad" }
        let main = NSMenu(), app = NSMenuItem()
        main.addItem(app)
        app.submenu = menu.copy() as? NSMenu
        NSApp.mainMenu = main
        listDisplays()
        pairing.onReveal = { [weak self] in self?.reveal() }
        pairing.onForget = { [weak self] in self?.finish("iPad forgotten. Sharing stopped.") }
        pairing.onControlChange = { [weak self] control in self?.studio?.pairedAccessChanged(control) }
        pairing.onRequest = { [weak self] request in self?.rememberedOffer(request) ?? .waiting }
        pairing.start()
        reveal()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(systemStopping), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemStopping),
            name: .init("com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(pairingAvailable),
            name: .init("com.apple.screenIsUnlocked"), object: nil)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(pairingAvailable), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

#if ANNOTATE_DEVELOPMENT_INVITATIONS
        if args.first == "--share" {
            guard args.count == 4, let selected = UInt32(args[1]), let index = screens.firstIndex(where: { $0.id == selected }),
                  let id = UUID(uuidString: args[3]) else {
                text.stringValue = "The selected display or Wi-Fi address is unavailable. Choose a display to start again."
                return
            }
            if initialRoute == .local {
                guard let address = IPv4Address(args[2]), ProbeInvitation.isPrivateLAN(address) else {
                    text.stringValue = "Choose a local Wi-Fi connection to start sharing."
                    return
                }
                wifiAddress = address
            }
            displays.selectItem(at: index)
            start(id)
        }
#endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // AppKit counts a minimized sharing window as visible on a Dock or Finder reopen.
        reveal()
        return false
    }

    @objc func reveal() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKey()
    }
    @objc private func stopButton() { finish("Sharing stopped on the Mac.") }
    @objc private func systemStopping(_ notification: Notification) {
        pairing.stop()
        finish("Sharing stopped while the Mac was inactive.")
    }
    @objc private func pairingAvailable(_ notification: Notification) { pairing.start() }
    func applicationWillTerminate(_ notification: Notification) { pairing.stop(); finish("Annotate Live quit.") }
    func windowWillClose(_ notification: Notification) {
        pairing.closeEnrollmentWindow()
        finish("Sharing stopped on the Mac.")
    }

    private func listDisplays() {
        let previous = selectedMacDisplay
        screens = NSScreen.screens.compactMap(HostDisplayGrant.current)
        let menu = NSMenu()
        for (index, screen) in screens.enumerated() {
            let sameName = screens.filter { $0.name == screen.name }.count > 1
            let name = sameName ? "\(screen.name) (\(index + 1))" : screen.name
            let item = NSMenuItem(title: "\(name)  (\(Int(screen.frame.width)) × \(Int(screen.frame.height)))",
                                  action: nil, keyEquivalent: "")
            item.representedObject = NSNumber(value: screen.id)
            menu.addItem(item)
        }
        displays.menu = menu
        if let selected = documents.active?.grant ?? previous, let index = screens.firstIndex(of: selected) {
            displays.selectItem(at: index)
        } else if current != nil {
            displays.select(nil)
        } else if !screens.isEmpty {
            displays.selectItem(at: 0)
        }
    }

    @objc private func displayChanged(_ notification: Notification) {
        let previous = documents.selection
        listDisplays()
        guard current != nil else { return }
        guard HostDisplayGrant.canShare else { finish("Screen sharing permission or the Mac session changed."); return }
        let invalid = documents.reconcile(attached: screens)
        for handle in invalid { overlays.removeValue(forKey: handle)?.close() }
        if let previous, invalid.contains(previous) {
            stopMedia()
            if state == "paused" { finish("The shared display changed while the iPad was away."); return }
            publishDisplay(.suspended)
            setState("suspended", "The shared display changed. Choose a display to continue.")
        }
        if !invalid.isEmpty { publishDisplay(.catalog(documents.catalog)) }
    }

    private var selectedMacDisplay: HostDisplayGrant? {
        guard let id = displays.selectedItem?.representedObject as? NSNumber else { return nil }
        return screens.first { $0.id == id.uint32Value }
    }

    @objc private func macSelectedDisplay() {
        guard current != nil, let chosen = selectedMacDisplay, chosen.authorizedScreen() != nil else { return }
        let handle = documents.authorize(chosen)
        selectAuthorizedDisplay(handle, limitToSelection: allowSwitching.state != .on)
    }

    @objc private func changeDisplayAccess() {
        guard current != nil, HostDisplayGrant.canShare else { return }
        if allowSwitching.state == .on {
            approveAttachedDisplays()
        } else {
            documents.restrict(to: documents.selection)
        }
        publishDisplay(.catalog(documents.catalog))
    }

    /// Only an explicit Mac action can extend this list. Attaching another monitor cannot.
    private func approveAttachedDisplays() {
        for screen in screens where documents.catalog.count < 32 {
            if screen.authorizedScreen() != nil { _ = documents.authorize(screen) }
        }
    }

    func selectAuthorizedDisplay(_ handle: UUID, limitToSelection: Bool = false) {
        guard current != nil, documents.catalog.contains(where: { $0.id == handle }) else { return }
        stopMedia()
        guard documents.select(handle), let grant = documents.active?.grant, grant.authorizedScreen() != nil else {
            displayChanged(Notification(name: NSApplication.didChangeScreenParametersNotification))
            return
        }
        if limitToSelection { documents.restrict(to: handle) }
        if let index = screens.firstIndex(of: grant) { displays.selectItem(at: index) }
        strokes = documents.active?.drawing.strokes.count ?? 0
        if link != nil { announceDisplay() }
        else { writeReport(force: true) }
    }

    func replaceActiveDrawing(_ drawing: LiveInk) {
        guard drawing.isValid, activeScreen != nil else { return }
        documents.replaceActiveDrawing(drawing)
        reannounceDrawing(drawing)
    }

    /// Older iPads obtain their new editable baseline through the original display handshake.
    func reannounceDrawing(_ drawing: LiveInk) {
        stopMedia()
        activeOverlay?.show(drawing)
        strokes = drawing.strokes.count
        documents.rotateEpoch()
        if link != nil { announceDisplay() }
    }

    func clearInkForSlideChange(epoch: UUID) {
        guard link != nil, activeDisplayEpoch == epoch, activeScreen != nil,
              let control = documents.beginSlide(epoch: epoch) else { return }
        macAdditions = MacInkAdditions()
        activeOverlay?.clearForSlideChange()
        strokes = 0
        if case .activate = control {
            stopMedia()
            announceDisplay()
        } else {
            publishDisplay(control)
            studio?.history.slideChanged()
            writeReport(force: true)
        }
    }

    func setSlideInkHeld(_ held: Bool, epoch: UUID, grant: UUID, sequence: UInt64, choiceID: UUID? = nil) {
        guard activeDisplayEpoch == epoch, let link else { return }
        let key = SlideInkSettlement(grant: grant, sequence: sequence, choiceID: choiceID)
        if held {
            if heldSlideSteps.isEmpty { activeOverlay?.setSlideInkHeld(true) }
            heldSlideSteps.insert(key)
        } else {
            heldSlideSteps.remove(key)
            if heldSlideSteps.isEmpty { activeOverlay?.setSlideInkHeld(false) }
            // The iPad holds even an arrow or Clear choice that the Mac subsequently rejects.
            let receipt = LiveStudioCommand(kind: "studio.slideInkSettled", epoch: epoch, payload: try? JSONEncoder().encode(key))
            if let bytes = try? JSONEncoder().encode(receipt) { link.sendControl(bytes) }
        }
    }

    func addMacStroke(_ stroke: LiveInkStroke, epoch: UUID) -> Bool {
        guard activeDisplayEpoch == epoch, !slideInkHeld, let drawing = activeDrawing, activeScreen != nil,
              let next = macAdditions.add(stroke, to: drawing, epoch: epoch) else { return false }
        storeMacDrawing(next)
        return true
    }

    func rejectMacStroke(_ id: UUID, epoch: UUID) {
        guard macAdditions.reject(id, epoch: epoch), let history = activeHistory else { return }
        history.discardMacStroke(id)
        showCommittedDrawing(history.drawing)
    }

    private func storeMacDrawing(_ drawing: LiveInk) {
        documents.replaceActiveDrawing(drawing)
        showCommittedDrawing(drawing)
    }

    private func showCommittedDrawing(_ drawing: LiveInk) {
        activeOverlay?.show(drawing)
        strokes = drawing.strokes.count
        studio?.history.drawingChanged()
        writeReport(force: true)
    }

    /// Replay while the picture stream keeps running. The guest fences its edit stream until it installs this result.
    func performHistory(_ action: LiveHistoryAction) -> LiveInk? {
        guard activeDisplayEpoch != nil, activeScreen != nil, let history = activeHistory else { return nil }
        switch action {
        case .undo, .redo: _ = history.move(action)
        case .clear: history.record(LiveInk(strokes: []))
        case .clearAll:
            documents.clearAuthorizedDrawings()
            for descriptor in documents.catalog { overlays[descriptor.id]?.show(LiveInk(strokes: [])) }
        }
        macAdditions = MacInkAdditions()
        activeOverlay?.showDraft(nil)
        showCommittedDrawing(history.drawing)
        return history.drawing
    }

    func clearAuthorizedDrawings(all: Bool) {
        if all {
            documents.clearAuthorizedDrawings()
            for descriptor in documents.catalog { overlays[descriptor.id]?.show(LiveInk(strokes: [])) }
        }
        replaceActiveDrawing(LiveInk(strokes: []))
    }

    @objc private func toggle() {
        if current != nil { stopButton(); return }
        guard LiveSharePeer(pairing.peer) != nil else {
            text.stringValue = "Pair an iPad before sharing a display."
            return
        }
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            text.stringValue = "Allow Screen Recording for Annotate Live, then reopen this window."
            return
        }
        start(UUID())
    }

    private func start(_ id: UUID) {
        guard current == nil else { return }
        guard let grant = LiveSharePeer(pairing.peer) else {
            text.stringValue = "Pair an iPad before sharing a display."
            return
        }
        sharePeer = grant
        current = id
        lastRun = id
        frames = 0; updates = 0; strokes = 0
        resumeCount = 0
        connectionPhase = "starting"
        capturePhase = "idle"
        lastWrite = .distantPast
        do {
            guard CGPreflightScreenCaptureAccess() else { throw ProbeFailure("Screen Recording access is required.") }
            guard let selection = selectedMacDisplay, selection.authorizedScreen() != nil
            else { throw ProbeFailure("Choose an active, independently addressable display.") }
            try LiveHostCache.prepare(directory)
            let lock = open(directory.appendingPathComponent("session.lock").path, O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_RDWR, 0o600)
            guard lock >= 0 else { throw ProbeFailure("The local session could not be created.") }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                close(lock)
                throw ProbeFailure("Another Annotate Live window is already sharing. Stop that session first.")
            }
            lease = lock
            guard fchmod(lock, 0o600) == 0 else { throw ProbeFailure("The local session could not be protected.") }
            try? FileManager.default.removeItem(at: invitationURL)
            var resource = URLResourceValues()
            resource.isExcludedFromBackup = true
            var dir = directory
            try dir.setResourceValues(resource)
            guard let config = Bundle.main.path(forResource: "fixture", ofType: "cnf") else { throw ProbeFailure("Missing TLS configuration.") }
            identity = try FixtureIdentity(config: config)
            let handle = documents.authorize(selection)
            documents.select(handle)
            if allowSwitching.state == .on { approveAttachedDisplays() }
            action.title = "Stop Sharing"
            setState("waiting", "Waiting for your paired iPad.")
            guard let choice = HostConnectionRoute(rawValue: route.indexOfSelectedItem) else {
                throw ProbeFailure("Choose a connection.")
            }
            if choice != .automatic { try openRoute(choice, address: wifiAddress, replacing: false, id: id) }
            watchWiFi(id: id)
        } catch { finish(String(describing: error), failed: true) }
    }

    private func scopePairing(to choice: HostConnectionRoute) {
        let healthy = choice == .automatic && link?.isOpen == true ? activeRoute?.media : nil
        let wifi = choice == .local || choice == .nearby || (choice == .automatic && LiveSetupLane.wifi.shouldDiscover(whileHealthy: healthy))
        let bluetooth = choice == .bluetooth || (choice == .automatic && LiveSetupLane.bluetooth.shouldDiscover(whileHealthy: healthy))
        pairing.useRoutes(wifi: wifi, cable: (choice == .automatic || choice == .cable) && LiveMacCableTransport.isAvailable,
                          bluetooth: bluetooth)
    }

    private func sendRoutePolicy() {
        guard let current, let bytes = try? LiveRouteHandoff.policy(for: current, automatic: automatic) else { return }
        link?.sendControl(bytes)
    }

    @objc private func macSelectedRoute() {
        guard let choice = HostConnectionRoute(rawValue: route.indexOfSelectedItem) else { return }
        scopePairing(to: choice)
        guard let id = current else { return }
        sendRoutePolicy()
        pendingOffer = nil
        if routeCandidate != nil { cancelRouteCandidate() }
        if choice == .automatic || (activeRoute == choice && state != "paused") { return }
        do { try openRoute(choice, address: nil, replacing: link != nil || state == "paused", id: id) }
        catch { routeFailed(String(describing: error)) }
    }

    private func watchWiFi(id: UUID) {
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, self.current == id, self.activeRoute == .local, self.routeCandidate == nil,
                      let previous = self.listeningAddress, let now = try? HostInterface.localWiFi().address,
                      previous != now else { return }
                if self.state == "paused", self.pairing.peer == nil {
                    self.text.stringValue = "The Wi-Fi address changed. Choose a connection to issue a fresh invitation."
                    return
                }
                do { try self.openRoute(.local, address: now, replacing: self.link != nil, id: id) }
                catch { self.routeFailed(String(describing: error)) }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func openRoute(_ choice: HostConnectionRoute, address: IPv4Address?, replacing: Bool, id: UUID) throws {
        guard let identity else { throw ProbeFailure("The sharing session has ended.") }
        let server: LiveListener
        let boundAddress: IPv4Address?
        switch choice {
        case .automatic: throw ProbeFailure("Waiting for an authenticated iPad route.")
        case .local:
            let local = try address ?? HostInterface.localWiFi().address
            server = try LiveListener(address: local, identity: identity.identity, pin: identity.pin)
            boundAddress = local
        case .nearby:
            server = try LiveListener(peerToPeerIdentity: identity.identity, pin: identity.pin)
            boundAddress = nil
        case .cable:
            server = try LiveListener(cableID: pairing.instance, identity: identity.identity, pin: identity.pin)
            boundAddress = nil
        case .bluetooth:
            server = try LiveListener(bluetoothID: pairing.instance, identity: identity.identity, pin: identity.pin)
            boundAddress = nil
        }
        if replacing {
            routeCandidate = server
            candidateRoute = choice
            proposal = UUID()
            route.isEnabled = true
            displays.isEnabled = true
            text.stringValue = "Preparing \(choice.title)…"
            candidateTimeout = Task { [weak self, weak server] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, let server, self.routeCandidate === server else { return }
                self.routeFailed("The iPad did not connect over \(choice.title) in time.")
            }
        } else {
            let old = listener
            listener = server
            old?.stop()
            try? FileManager.default.removeItem(at: invitationURL)
            activeRoute = choice
            pendingOffer = automatic ? choice.media.map { LivePendingRouteOffer(run: id, path: $0, issued: false) } : nil
            listeningAddress = boundAddress
        }
        server.requiresRememberedRequest = sharePeer?.isRemembered == true && !(replacing && link != nil)
        server.allowsRememberedReturn = { [weak self, weak server] in
            guard let self, let server, current == id, listener === server || routeCandidate === server else { return false }
            return sharePeer?.isRemembered == true && sharePeer?.permits(pairing.peer) == true && activeScreen != nil
        }
        server.onDiagnostic = { [weak self, weak server] event in
            guard let self, let server, current == id, listener === server || routeCandidate === server else { return }
            connectionPhase = event
            writeReport(force: true)
        }
        server.start(onInvitation: { [weak self, weak server] invitation in
            guard let self, let server, current == id, sharePeer?.permits(pairing.peer) == true,
                  listener === server || routeCandidate === server else { return }
            do {
                if routeCandidate === server, let link {
                    let bytes = try LiveRouteHandoff.encode(invitation, proposal: self.proposal)
                    text.stringValue = "Checking \(choice.title) while sharing continues…"
                    link.sendControl(bytes)
                } else {
#if ANNOTATE_DEVELOPMENT_INVITATIONS
                    if LiveDevelopmentInvitations.enabled, sharePeer?.isRemembered == false {
                        let bytes = try JSONEncoder().encode(TabletInvitation(runID: id.uuidString, invitation: invitation.text))
                        try LiveHostCache.write(bytes, to: invitationURL)
                    }
#endif
                    text.stringValue = "Waiting for the iPad on \(choice.title)."
                }
            } catch {
                if routeCandidate === server { routeFailed("A fresh route invitation could not be created.") }
                else { finish("The private iPad invitation could not be created.", failed: true) }
            }
        }, onReady: { [weak self, weak server] peer in
            guard let self, let server, current == id, listener === server || routeCandidate === server else {
                peer.stop()
                return
            }
            let adopt = { [weak self, weak server] in
                guard let self, let server, peer.isOpen, current == id, listener === server || routeCandidate === server else {
                    peer.stop()
                    return false
                }
                if routeCandidate === server {
                    let old = listener
                    routeCandidate = nil
                    candidateRoute = nil
                    proposal = nil
                    candidateTimeout?.cancel()
                    candidateTimeout = nil
                    listener = server
                    detachPeer()?.stop()
                    old?.stop()
                } else if routeCandidate != nil {
                    cancelRouteCandidate()
                }
                activeRoute = choice
                listeningAddress = boundAddress
                if !automatic { route.selectItem(at: choice.rawValue) }
                route.isEnabled = true
                displays.isEnabled = true
                try? FileManager.default.removeItem(at: invitationURL)
                connected(peer, id: id)
                return true
            }
            // TCP ordering only covers one connection. Let the old link deliver its
            // last committed drawing and pause before installing a newly proven peer.
            if routeCandidate === server, link != nil {
                route.isEnabled = false
                routeAfterDrain = adopt
                peer.monitorRouteCandidate(onStop: { [weak self, weak server] in
                    guard let self, let server, current == id, routeCandidate === server else { return }
                    finish("Sharing stopped on the iPad.")
                }, onWithdrawn: { [weak self, weak server] in
                    guard let self, let server, current == id, routeCandidate === server else { return }
                    routeFailed("The new route closed. Sharing continues on the current connection.")
                })
            } else { _ = adopt() }
        }, onError: { [weak self, weak server] reason in
            guard let self, let server, current == id else { return }
            if routeCandidate === server { routeFailed(reason) }
            else if listener === server, routeCandidate == nil {
                pendingOffer = nil
                if automatic, let media = choice.media, activeScreen != nil {
                    failedRoutes.record(media, run: id)
                    if link == nil { setState("paused", "Looking for another route to your paired iPad…") }
                } else if choice == .local, sharePeer?.permits(pairing.peer) == true, link == nil, activeScreen != nil {
                    setState("paused", "Waiting for local Wi-Fi to reconnect.")
                } else { finish(reason, failed: true) }
            }
        })
    }

    private func rememberedOffer(_ request: LivePairRequest) -> LivePairOffer {
        guard let id = current else {
            if request.askToShare {
                text.stringValue = "Your paired iPad requested a display. Choose one and click Share with iPad."
                reveal()
            }
            return .waiting
        }
        guard sharePeer?.isRemembered == true, sharePeer?.permits(pairing.peer) == true,
              request.stoppedRun != id, activeScreen != nil,
              request.routeHint?.session.map({ $0 == id }) ?? true else { return .waiting }
        if automatic {
            guard let hint = request.routeHint else { return .waiting }
            if link == nil, let pendingOffer, pendingOffer.run == id,
               pendingOffer.reportedFailed(by: hint) || (listener?.isPreparingOffer == true && pendingOffer.deadline <= .now) {
                failedRoutes.record(pendingOffer.path, run: id)
                listener?.stop()
                self.pendingOffer = nil
            }
            let unavailable = LivePairOffer(runID: id, invitation: nil, automatic: true, unavailableLane: hint.lane)
            let suppressed = request.askToShare ? [] : failedRoutes.suppressed(for: id)
            let routes = hint.choices(for: id, suppressed: suppressed, cableAvailable: LiveMacCableTransport.isAvailable)
            guard let preferred = routes.first else { return unavailable }
            if link != nil {
                guard !documents.videoFrozen, hint.session == id, routeCandidate == nil, let current = activeRoute?.media,
                      preferred.priority < current.priority else { return .waiting }
                do { try openRoute(HostConnectionRoute(preferred), address: nil, replacing: true, id: id) }
                catch { failedRoutes.record(preferred, run: id) }
                return .waiting
            }
            if routeCandidate == nil {
                if let pendingOffer {
                    switch pendingOffer.decision(for: preferred, in: id) {
                    case .wait: return .waiting
                    case .reuse:
                        guard let offer = listener?.reusableOfferForRememberedPeer() else { return .waiting }
                        return LivePairOffer(runID: id, invitation: offer.text, automatic: true)
                    case .proceed: break
                    }
                }
                for media in routes {
                    let choice = HostConnectionRoute(media)
                    if activeRoute == choice, let listener, !listener.hasStopped {
                        if hint.session == id, listener.hasResumeTicket { return .waiting }
                        break
                    }
                    do {
                        try openRoute(choice, address: nil, replacing: false, id: id)
                        break
                    } catch { failedRoutes.record(media, run: id) }
                }
                guard let activeRoute, let media = activeRoute.media, routes.contains(media),
                      listener?.hasStopped == false else { return unavailable }
            }
        }
        guard link == nil else { return .waiting }
        if let offer = (routeCandidate ?? listener)?.invitationForRememberedPeer() {
            if automatic, routeCandidate == nil {
                pendingOffer = LivePendingRouteOffer(run: id, path: LiveMediaRoute(offer), issued: true)
            }
            return LivePairOffer(runID: id, invitation: offer.text, automatic: automatic)
        }
        if state == "paused", routeCandidate == nil, activeRoute == .local, listener?.hasStopped == true {
            do { try openRoute(.local, address: nil, replacing: false, id: id) }
            catch { connectionPhase = "Waiting for local Wi-Fi" }
        }
        return .waiting
    }

    private func cancelRouteCandidate() {
        let candidate = routeCandidate
        routeCandidate = nil
        candidateRoute = nil
        proposal = nil
        routeAfterDrain = nil
        candidateTimeout?.cancel()
        candidateTimeout = nil
        candidate?.stop()
    }

    private func routeFailed(_ reason: String) {
        if automatic, let current, let failed = candidateRoute?.media { failedRoutes.record(failed, run: current) }
        cancelRouteCandidate()
        if !automatic, let activeRoute {
            route.selectItem(at: activeRoute.rawValue)
            scopePairing(to: activeRoute)
        }
        route.isEnabled = true
        displays.isEnabled = true
        text.stringValue = reason
    }

    private func connected(_ peer: LiveLink, id: UUID) {
        guard current == id, link == nil, sharePeer?.permits(pairing.peer) == true else { peer.stop(); return }
        guard HostDisplayGrant.canShare else {
            peer.stop()
            finish("Screen sharing permission or the Mac session changed.")
            return
        }
        pausedDisplayWatch?.cancel()
        pausedDisplayWatch = nil
        if state == "paused" { resumeCount += 1 }
        let generation = UUID()
        peerGeneration = generation
        link = peer
        if automatic { scopePairing(to: .automatic) }
        frameRoundTripMs = nil
        pendingOffer = nil
        if peer.usesBluetooth {
            peer.onRadioReceipt = { [weak self] duration in
                guard let self, peerGeneration == generation else { return }
                frameRoundTripMs = duration
                writeReport()
            }
        }
        documents.rotateEpoch()
        peer.onClose = { [weak self] _ in
            guard let self, current == id, peerGeneration == generation else { return }
            pauseForReturn(id: id)
        }
        peer.onMessage = { [weak self] type, data in
            guard let self, current == id, peerGeneration == generation else { return }
            if type == 5 { pauseForReturn(id: id); return }
            if type == 6 { finish("Sharing stopped on the iPad."); return }
            if type == 7 {
                do {
                    if let declined = LiveRouteHandoff.declinedProposal(data), self.proposal == declined {
                        routeFailed("The iPad could not use the new route. Sharing continues on the current connection.")
                    } else if let message = try LiveDisplayControl.decode(data) { try receiveDisplay(message) }
                    else if let control = LiveVideoControl.read(data, epoch: activeDisplayEpoch), control.kind == .request {
                        setVideoMode(control.mode, epoch: control.epoch)
                    } else { _ = onStudioControl?(data, peer) }
                } catch { finish("The iPad sent an invalid control.", failed: true) }
                return
            }
            guard type == 2, let packet = LiveDisplayPacket.unwrap(data) else {
                finish("The iPad sent an invalid drawing update.", failed: true); return
            }
            guard state == "live" || state == "changingRoute", documents.acceptsInk(epoch: packet.epoch),
                  studio?.history.waitingForReplay != true else { return }
            guard activeScreen != nil else {
                displayChanged(Notification(name: NSApplication.didChangeScreenParametersNotification))
                return
            }
            guard let update = LiveDisplayInkUpdate.read(packet.payload) else {
                finish("The iPad sent an invalid drawing update.", failed: true); return
            }
            let drawing = macAdditions.merge(update.ink, epoch: packet.epoch, preview: update.isPreview)
            activeOverlay?.show(drawing)
            updates += 1
            if !update.isPreview {
                let changedCount = strokes != drawing.strokes.count
                if documents.replaceActiveDrawing(drawing) { studio?.history.drawingChanged() }
                strokes = drawing.strokes.count
                writeReport(force: changedCount)
            }
        }
        peer.startReading()
        sendRoutePolicy()
        announceDisplay()
    }

    private func publishDisplay(_ message: LiveDisplayControl) {
        guard let link else { return }
        do { link.sendControl(try message.encode()) }
        catch { finish("The display update could not be sent.", failed: true) }
    }

    private func announceDisplay() {
        guard link != nil else { return }
        guard HostDisplayGrant.canShare else { finish("Screen sharing permission or the Mac session changed."); return }
        let invalid = documents.reconcile(attached: NSScreen.screens.compactMap(HostDisplayGrant.current))
        for handle in invalid { overlays.removeValue(forKey: handle)?.close() }
        publishDisplay(.catalog(documents.catalog))
        guard let doc = documents.active, doc.grant.authorizedScreen() != nil else {
            publishDisplay(.awaitSelection(epoch: documents.epoch))
            setState("suspended", "Choose an approved display to continue sharing.")
            return
        }
        setState("switching", "Preparing \(doc.grant.name) for the iPad.")
        publishDisplay(.activate(display: doc.descriptor.id, epoch: documents.epoch, ink: doc.drawing))
    }

    private func receiveDisplay(_ message: LiveDisplayControl) throws {
        switch message {
        case let .acknowledge(handle, epoch, wantsFrozen, supportsInkReset):
            guard state == "switching", documents.acknowledge(display: handle, epoch: epoch, wantsFrozen: wantsFrozen,
                                                              supportsInkReset: supportsInkReset) else { return }
            if documents.videoFrozen { activateFrozenDisplay(epoch: epoch) }
            else { startMedia(epoch: epoch) }
        case let .inkResetApplied(epoch, id):
            _ = documents.appliedInkReset(epoch: epoch, requestID: id)
        case let .select(handle, epoch):
            guard documents.epoch == epoch else { return }
            guard documents.catalog.contains(where: { $0.id == handle }) else {
                stopMedia()
                documents.rotateEpoch()
                announceDisplay()
                return
            }
            selectAuthorizedDisplay(handle)
        default: throw ProbeFailure("Unexpected display control direction.")
        }
    }

    /// A new authorized epoch can accept ink while its iPad canvas has no shared screen pixels.
    private func activateFrozenDisplay(epoch: UUID) {
        guard let peer = link, let doc = documents.active, let screen = doc.grant.authorizedScreen() else {
            displayChanged(Notification(name: NSApplication.didChangeScreenParametersNotification))
            return
        }
        let handle = doc.descriptor.id
        let overlay = overlays[handle] ?? LiveMacInk(screen: screen, visible: annotationsVisible)
        overlays[handle] = overlay
        overlay.show(doc.drawing)
        frozenGrantWatch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard let self, documents.epoch == epoch else { return }
                guard sharePeer?.permits(pairing.peer) == true, doc.grant.authorizedScreen() != nil else {
                    finish("The frozen display or its sharing permission changed.", failed: true)
                    return
                }
            }
        }
        capturePhase = "frozen"
        setState("live", "Video frozen on iPad. Drawing is still live.")
        onStudioDisplayChange?(handle, peer)
        publishVideoMode(.frozen, epoch: epoch)
    }

    private func startMedia(epoch: UUID) {
        guard !documents.videoFrozen else { return }
        guard let id = current, let generation = peerGeneration, let peer = link,
              let doc = documents.active, let screen = doc.grant.authorizedScreen() else {
            displayChanged(Notification(name: NSApplication.didChangeScreenParametersNotification))
            return
        }
        let handle = doc.descriptor.id
        if frozenGrantWatch == nil {
            let overlay = overlays[handle] ?? LiveMacInk(screen: screen, visible: annotationsVisible)
            overlays[handle] = overlay
            overlay.show(doc.drawing)
        }
        let source = LiveDisplayCapture()
        capture = source
        offeredFirstPicture = false
        let publish: @MainActor @Sendable (Data, @escaping @Sendable () -> Void) -> Void = {
            [weak self, weak source] packet, drained in
            guard let self, let source, capture === source, current == id, peerGeneration == generation,
                  documents.isAcknowledged(epoch: epoch) else { return }
            let first = !offeredFirstPicture
            if first {
                guard doc.grant.authorizedScreen() != nil else {
                    displayChanged(Notification(name: NSApplication.didChangeScreenParametersNotification))
                    return
                }
                offeredFirstPicture = true
                // Ordered before the first new picture, including after a freeze. Older tablets
                // ignore this optional control and receive the usual independent H.264 picture.
                publishVideoMode(.live, epoch: epoch)
                frozenGrantWatch?.cancel()
                frozenGrantWatch = nil
            }
            peer.sendPicture(LiveDisplayPacket.wrap(packet, epoch: epoch), whenDrained: drained)
            frames += 1
            if first {
                let newlyActive = state != "live"
                let medium = activeRoute.map { " over " + $0.title } ?? ""
                setState("live", "Sharing \(doc.grant.name)\(medium).")
                if newlyActive { onStudioDisplayChange?(handle, peer) }
                else { studio?.controlVideoChanged() } // first fresh picture after resuming this same epoch
            } else { writeReport() }
        }
        if frozenGrantWatch == nil {
            capturePhase = "starting"
            setState("starting", "Starting \(doc.grant.name)…")
        } else {
            capturePhase = "resuming"
            setState("live", "Resuming video from \(doc.grant.name)…")
        }
        let fail: @MainActor @Sendable (String) -> Void = { [weak self, weak source] reason in
            guard let self, let source, capture === source, current == id, peerGeneration == generation,
                  documents.epoch == epoch else { return }
            if doc.grant.authorizedScreen() == nil {
                displayChanged(Notification(name: NSApplication.didChangeScreenParametersNotification))
            } else { finish(reason, failed: true) }
        }
        let phaseChanged: @Sendable (LiveCapturePhase) -> Void = { [weak self, weak source] phase in
            Task { @MainActor in
                guard let self, let source, self.capture === source, self.current == id,
                      self.peerGeneration == generation, self.documents.epoch == epoch else { return }
                self.capturePhase = phase.rawValue
                self.writeReport(force: true)
            }
        }
        captureStart = Task { [weak self] in
            guard let self, current == id, peerGeneration == generation, documents.epoch == epoch, !Task.isCancelled else { return }
            do {
                try await source.start(displayID: doc.grant.id, bluetooth: activeRoute == .bluetooth,
                    onFrame: { packet, drained in Task { @MainActor in publish(packet, drained) } }, onFailure: { reason in
                    Task { @MainActor in fail(reason) }
                }, onPhase: phaseChanged)
            } catch { fail(String(describing: error)) }
        }
    }

    private func publishVideoMode(_ mode: LiveVideoMode, epoch: UUID) {
        let control = LiveVideoControl(kind: .state, epoch: epoch, mode: mode)
        if let bytes = try? JSONEncoder().encode(control) { link?.sendControl(bytes) }
    }

    private func setVideoMode(_ mode: LiveVideoMode, epoch: UUID) {
        guard state == "live", documents.isAcknowledged(epoch: epoch) else { return }
        switch mode {
        case .frozen:
            guard frozenGrantWatch == nil, let capture, offeredFirstPicture else { return }
            do {
                frozenGrantWatch = try capture.watchFrozenGrant { [weak self] reason in
                    guard let self, documents.epoch == epoch, frozenGrantWatch != nil else { return }
                    finish(reason, failed: true)
                }
            } catch {
                finish(error.localizedDescription, failed: true)
                return
            }
            documents.videoFrozen = true
            studio?.controlVideoChanged()
            if automatic, routeCandidate != nil {
                cancelRouteCandidate()
                route.isEnabled = true
                displays.isEnabled = true
            }
            stopVideoProducer()
            capturePhase = "frozen"
            setState("live", "Video frozen on iPad. Drawing is still live.")
            publishVideoMode(.frozen, epoch: epoch)
        case .live:
            guard frozenGrantWatch != nil, capture == nil else { return }
            documents.videoFrozen = false
            startMedia(epoch: epoch)
        }
    }

    /// Leave the last accepted strokes on the Mac. The old peer and its media cannot be reused.
    private func pauseForReturn(id: UUID) {
        guard let peer = detachPeer() else { finish("The iPad disconnected."); return }
        peer.stop()
        guard activeScreen != nil else {
            finish("The shared display or its permission changed. Choose it again to share.", failed: true)
            return
        }
        if let adopt = routeAfterDrain {
            routeAfterDrain = nil
            if adopt() { return }
        }
        if automatic { scopePairing(to: .automatic) }
        let canResume = listener?.beginResumeWindow() == true
        guard current == id else { return }
        // A local listener may stop before Network.framework reports its new address.
        let canRediscover = (automatic || activeRoute == .local) && sharePeer?.permits(pairing.peer) == true
        guard canResume || routeCandidate != nil || canRediscover else {
            finish("The iPad disconnected. Start sharing again to reconnect.")
            return
        }
        capturePhase = "paused"
        let waitingForWiFi = !automatic && !canResume && routeCandidate == nil && activeRoute == .local
        setState("paused", waitingForWiFi ? "Waiting for local Wi-Fi. You can choose another connection." : "Waiting for iPad to return")
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        pausedDisplayWatch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, current == id, state == "paused" else { return }
                guard ContinuousClock.now < deadline || pairing.peer != nil else {
                    finish("The iPad did not reconnect within 60 seconds.")
                    return
                }
                guard activeScreen != nil else {
                    finish("The shared display or its permission changed. Choose it again to share.", failed: true)
                    return
                }
            }
        }
    }

    /// Fence the producer, consumer and peer callbacks before scheduling native stream teardown.
    private func stopMedia() {
        heldSlideSteps.removeAll()
        activeOverlay?.setSlideInkHeld(false)
        frozenGrantWatch?.cancel()
        frozenGrantWatch = nil
        stopVideoProducer()
        if let drawing = documents.active?.drawing { activeOverlay?.show(drawing) }
        onStudioDisplayChange?(nil, nil)
        capturePhase = "idle"
    }

    private func stopVideoProducer() {
        link?.discardWaitingSnapshot()
        captureStart?.cancel()
        captureStart = nil
        capture?.revoke()
        if let capture { Task { await capture.stop() } }
        capture = nil
        offeredFirstPicture = false
    }

    private func detachPeer() -> LiveLink? {
        peerGeneration = nil
        stopMedia()
        documents.rotateEpoch()
        let peer = link
        peer?.onClose = nil
        peer?.onMessage = nil
        link = nil
        return peer
    }

    private func setState(_ name: String, _ message: String) {
        state = name
        text.stringValue = message
        item.button?.toolTip = message
        writeReport(force: true)
    }

    private func finish(_ message: String, failed: Bool = false) {
        guard current != nil else { return }
        current = nil
        sharePeer = nil
        if lease >= 0 { try? FileManager.default.removeItem(at: invitationURL) }
        pausedDisplayWatch?.cancel()
        pausedDisplayWatch = nil
        detachPeer()?.stop()
        for overlay in overlays.values { overlay.close() }
        overlays.removeAll()
        annotationsVisible = true
        documents = HostDisplaySession()
        cancelRouteCandidate()
        pathMonitor?.cancel()
        pathMonitor = nil
        listener?.stop()
        listener = nil
        identity = nil
        pendingOffer = nil
        activeRoute = nil
        if automatic { scopePairing(to: .automatic) }
        listeningAddress = nil
        wifiAddress = nil
        allowSwitching.state = .off
        route.isEnabled = true
        displays.isEnabled = true
        listDisplays()
        action.title = "Share with iPad"
        setState(failed ? "failed" : "stopped", message)
        if lease >= 0 { close(lease); lease = -1 }
    }

    private func writeReport(force: Bool = false) {
        guard lease >= 0, let id = lastRun, force || Date().timeIntervalSince(lastWrite) >= 1 else { return }
        lastWrite = Date()
        let status = HostReport(runID: id.uuidString, state: state, framesOffered: frames, inkUpdates: updates,
                                strokeCount: strokes, resumeCount: resumeCount, message: text.stringValue,
                                connection: connectionPhase, mediaRoute: activeRoute?.media?.rawValue, capturePhase: capturePhase,
                                bluetoothControl: activeRoute == .bluetooth ? LiveMacBluetoothTransport.shared.traffic : nil,
                                bluetoothFrameReceipts: activeRoute == .bluetooth ? link?.radioReceiptCount : nil,
                                bluetoothLastFrameRoundTripMs: activeRoute == .bluetooth ? frameRoundTripMs : nil,
                                bluetoothChannels: LiveMacBluetoothTransport.shared.channelSummary)
        if let data = try? JSONEncoder().encode(status) {
            try? LiveHostCache.write(data, to: directory.appendingPathComponent("status.json"))
        }
    }
}
