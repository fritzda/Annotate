import AppKit
import Network

private struct HostReport: Codable {
    let runID: String
    let state: String
    let framesOffered: Int
    let inkUpdates: Int
    let strokeCount: Int
    let message: String
    let connection: String
    let capturePhase: String
}

private struct TabletInvitation: Encodable {
    let runID: String
    let invitation: String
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
private final class HostWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 174),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    private let displays = NSPopUpButton(frame: .zero, pullsDown: false)
    private let route = NSPopUpButton(frame: .zero, pullsDown: false)
    private let text = NSTextField(wrappingLabelWithString: "Choose the Mac display to share with your iPad.")
    private let action = NSButton(title: "Share with iPad", target: nil, action: nil)
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var screens: [CGDirectDisplayID] = []
    private var current: UUID?
    private var lastRun: UUID?
    private var displayID: CGDirectDisplayID?
    private var capturedFrame: CGRect?
    private var listener: LiveListener?
    private var link: LiveLink?
    private var capture: LiveDisplayCapture?
    private var frameTask: Task<Void, Never>?
    private var frameFeed: AsyncStream<Data>.Continuation?
    private var ink: LiveMacInk?
    private var state = "idle"
    private var connectionPhase = "idle"
    private var capturePhase = "idle"
    private var frames = 0
    private var updates = 0
    private var strokes = 0
    private var lastWrite = Date.distantPast
    private var wifiAddress: IPv4Address?
    private var lease: Int32 = -1
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AnnotateLive", isDirectory: true)
    private var invitationURL: URL { directory.appendingPathComponent("invitation.json") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Annotate Live"
        window.delegate = self
        window.isReleasedWhenClosed = false
        text.preferredMaxLayoutWidth = 384
        route.addItems(withTitles: ["Local Wi-Fi", "Nearby Wi-Fi"])
        route.setAccessibilityLabel("Connection")
        let controls = NSStackView(views: [displays, route, action])
        controls.spacing = 12
        let stack = NSStackView(views: [controls, text])
        stack.alignment = .leading
        stack.orientation = .vertical
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
        window.center()
        action.target = self
        action.action = #selector(toggle)
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Annotate Live", action: #selector(reveal), keyEquivalent: "").target = self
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
        reveal()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(systemStopping), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemStopping),
            name: .init("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--share" {
            guard args.count == 4, let selected = UInt32(args[1]), let index = screens.firstIndex(of: selected),
                  let id = UUID(uuidString: args[3]) else {
                text.stringValue = "The selected display or Wi-Fi address is unavailable. Choose a display to start again."
                return
            }
            if args[2] == "nearby" {
                route.selectItem(at: 1)
            } else if let address = IPv4Address(args[2]), ProbeInvitation.isPrivateLAN(address) {
                wifiAddress = address
            } else {
                text.stringValue = "Choose a local Wi-Fi connection to start sharing."
                return
            }
            displays.selectItem(at: index)
            start(id)
        }
    }

    @objc private func reveal() { window.makeKeyAndOrderFront(nil); NSApp.activate() }
    @objc private func stopButton() { finish("Sharing stopped on the Mac.") }
    @objc private func systemStopping(_ notification: Notification) { finish("Sharing stopped while the Mac was inactive.") }
    func applicationWillTerminate(_ notification: Notification) { finish("Annotate Live quit.") }
    func windowWillClose(_ notification: Notification) { finish("Sharing stopped on the Mac.") }

    private func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func listDisplays() {
        let previous = displays.indexOfSelectedItem >= 0 && displays.indexOfSelectedItem < screens.count
            ? screens[displays.indexOfSelectedItem] : nil
        screens = []
        displays.removeAllItems()
        for screen in NSScreen.screens {
            guard let id = screenID(screen) else { continue }
            displays.addItem(withTitle: screen.localizedName + "  (" + String(Int(screen.frame.width)) + " × " + String(Int(screen.frame.height)) + ")")
            screens.append(id)
        }
        if let previous, let index = screens.firstIndex(of: previous) { displays.selectItem(at: index) }
    }

    @objc private func displayChanged(_ notification: Notification) {
        if let id = displayID, let frame = capturedFrame {
            guard let screen = NSScreen.screens.first(where: { screenID($0) == id }), screen.frame == frame,
                  CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0 else {
                finish("The shared display changed. Choose it again to share.")
                listDisplays()
                return
            }
        }
        listDisplays()
    }

    @objc private func toggle() {
        if current != nil { stopButton(); return }
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            text.stringValue = "Allow Screen Recording for Annotate Live, then reopen this window."
            return
        }
        start(UUID())
    }

    private func start(_ id: UUID) {
        guard current == nil else { return }
        current = id
        lastRun = id
        frames = 0; updates = 0; strokes = 0
        connectionPhase = "starting"
        capturePhase = "idle"
        lastWrite = .distantPast
        do {
            guard CGPreflightScreenCaptureAccess() else { throw ProbeFailure("Screen Recording access is required.") }
            let index = displays.indexOfSelectedItem
            guard screens.indices.contains(index), let screen = NSScreen.screens.first(where: { screenID($0) == screens[index] }),
                  CGDisplayIsActive(screens[index]) != 0, CGDisplayIsInMirrorSet(screens[index]) == 0
            else { throw ProbeFailure("Choose an active, independently addressable display.") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let lock = open(directory.appendingPathComponent("session.lock").path, O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_RDWR, 0o600)
            guard lock >= 0 else { throw ProbeFailure("The local session could not be created.") }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                close(lock)
                throw ProbeFailure("Another Annotate Live window is already sharing. Stop that session first.")
            }
            lease = lock
            try? FileManager.default.removeItem(at: invitationURL)
            var resource = URLResourceValues()
            resource.isExcludedFromBackup = true
            var dir = directory
            try dir.setResourceValues(resource)
            guard let config = Bundle.main.path(forResource: "fixture", ofType: "cnf") else { throw ProbeFailure("Missing TLS configuration.") }
            let certificate = try FixtureIdentity(config: config)
            let server: LiveListener
            if route.indexOfSelectedItem == 1 {
                server = try LiveListener(peerToPeerIdentity: certificate.identity, pin: certificate.pin)
            } else {
                let address = try wifiAddress ?? HostInterface.localWiFi().address
                server = try LiveListener(address: address, identity: certificate.identity, pin: certificate.pin)
            }
            server.onDiagnostic = { [weak self] event in
                guard let self, current == id else { return }
                connectionPhase = event
                writeReport(force: true)
            }
            listener = server
            displayID = screens[index]
            capturedFrame = screen.frame
            displays.isEnabled = false
            route.isEnabled = false
            action.title = "Stop Sharing"
            setState("waiting", "Waiting for your paired iPad.")
            server.start(onInvitation: { [weak self] invitation in
                guard let self, current == id else { return }
                do {
                    let bytes = try JSONEncoder().encode(TabletInvitation(runID: id.uuidString, invitation: invitation.text))
                    try bytes.write(to: invitationURL, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: invitationURL.path)
                } catch { finish("The private iPad invitation could not be created.", failed: true) }
            }, onReady: { [weak self] peer in
                guard let self, current == id else { peer.stop(); return }
                try? FileManager.default.removeItem(at: invitationURL)
                connected(peer, screen: screen, id: id)
            }, onError: { [weak self] reason in
                guard let self, current == id else { return }
                finish(reason, failed: true)
            })
        } catch { finish(String(describing: error), failed: true) }
    }

    private func connected(_ peer: LiveLink, screen: NSScreen, id: UUID) {
        guard let selected = displayID else { finish("The chosen display disappeared.", failed: true); return }
        link = peer
        let overlay = LiveMacInk(screen: screen)
        ink = overlay
        peer.onClose = { [weak self] reason in
            guard let self, current == id else { return }
            finish(reason)
        }
        peer.onMessage = { [weak self] type, data in
            guard let self, current == id else { return }
            guard type == 2, let drawing = LiveInk.read(data) else {
                finish("The iPad sent an invalid drawing update.", failed: true); return
            }
            overlay.show(drawing)
            updates += 1
            let changedCount = strokes != drawing.strokes.count
            strokes = drawing.strokes.count
            writeReport(force: changedCount)
        }
        peer.startReading()
        let source = LiveDisplayCapture()
        capture = source
        let (packets, writer) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
        frameFeed = writer
        frameTask = Task { [weak self] in
            for await packet in packets {
                guard let self, current == id, !Task.isCancelled else { break }
                peer.sendLatest(type: 1, data: packet)
                frames += 1
                if state != "live" { setState("live", "Sharing " + screen.localizedName + " with your iPad. Draw with Apple Pencil.") }
                else { writeReport() }
            }
        }
        setState("starting", "iPad authenticated. Starting the selected display…")
        let fail: @MainActor @Sendable (String) -> Void = { [weak self] reason in
            guard let self, current == id else { return }
            finish(reason, failed: true)
        }
        let phaseChanged: @Sendable (LiveCapturePhase) -> Void = { [weak self] phase in
            Task { @MainActor in
                guard let self, self.current == id else { return }
                self.capturePhase = phase.rawValue
                self.writeReport(force: true)
            }
        }
        Task {
            do {
                try await source.start(displayID: selected, onFrame: { writer.yield($0) }, onFailure: { reason in
                    Task { @MainActor in fail(reason) }
                }, onPhase: phaseChanged)
            } catch { fail(String(describing: error)) }
        }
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
        if lease >= 0 { try? FileManager.default.removeItem(at: invitationURL) }
        frameFeed?.finish()
        frameFeed = nil
        frameTask?.cancel()
        frameTask = nil
        let previous = capture
        capture = nil
        Task { await previous?.stop() }
        ink?.close()
        ink = nil
        link?.onClose = nil
        link?.onMessage = nil
        link?.stop()
        link = nil
        listener?.stop()
        listener = nil
        displayID = nil
        capturedFrame = nil
        displays.isEnabled = true
        route.isEnabled = true
        action.title = "Share with iPad"
        setState(failed ? "failed" : "stopped", message)
        if lease >= 0 { close(lease); lease = -1 }
    }

    private func writeReport(force: Bool = false) {
        guard lease >= 0, let id = lastRun, force || Date().timeIntervalSince(lastWrite) >= 1 else { return }
        lastWrite = Date()
        let status = HostReport(runID: id.uuidString, state: state, framesOffered: frames, inkUpdates: updates,
                                strokeCount: strokes, message: text.stringValue,
                                connection: connectionPhase, capturePhase: capturePhase)
        if let data = try? JSONEncoder().encode(status) {
            try? data.write(to: directory.appendingPathComponent("status.json"), options: .atomic)
        }
    }
}
