import AppKit
import Network

/// Capture the pairing endpoint without connecting to a physical iPad during the fixture.
@MainActor
final class LiveMacCableTransport {
    static let isAvailable = true
    static var port: NWEndpoint.Port?
    func startPairing(sessionID: UUID, port: NWEndpoint.Port) { Self.port = port }
    func stop() { Self.port = nil }
}

private final class MemoryPairStore: LivePairStoring {
    private var saved: LivePairRecord?
    func read() throws -> LivePairRecord? { saved }
    func add(_ peer: LivePairRecord) throws {
        guard saved == nil else { throw LivePairWire.invalid }
        saved = peer
    }
    func forget() throws { saved = nil }
}

@main @MainActor
private enum DirectPairingChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let store = MemoryPairStore()
        var wireless: NWListener?
        let host = LiveMacPairing(store: store) { _ in
            let listener = try LiveCableIO.localListener(.any)
            wireless = listener
            return listener
        }
        defer { host.stop() }
        host.start()
        guard wireless == nil, LiveMacCableTransport.port == nil,
              let pair = button("Pair an iPad", in: host.controls) else { throw ProbeFailure("The unpaired host must start dormant with a Pair action.") }
        pair.performClick(nil)
        try await wait { LiveMacCableTransport.port != nil && wireless?.state == .ready }
        guard let port = LiveMacCableTransport.port, let first = wireless,
              let status = field("pairingStatus", in: host.controls),
              let routes = field("pairingRoutes", in: host.controls) else { throw ProbeFailure("The active setup endpoint or status views are missing.") }
        let denied = NWError.dns(-65555)
        first.stateUpdateHandler?(.failed(denied))
        guard !routes.isHidden, routes.stringValue.contains("USB"), routes.stringValue.contains("Bluetooth") else {
            throw ProbeFailure("The Wi-Fi denial must preserve direct pairing alternatives.")
        }
        let client = LiveCableIO.localConnection(port)
        LiveCableIO.start(client)
        defer { client.cancel() }
        let greeting = try await LivePairProtocol.greeting(on: client)
        guard greeting.beacon.request, greeting.beacon.instance == host.instance else {
            throw ProbeFailure("The Mac could not initiate a pairing request after Bonjour failed.")
        }
        var stored: LivePairRecord?
        var codeSurvived = false
        let pad = Task {
            try await LivePairProtocol.enrollPad(on: client, name: "Test iPad", enter: { _ in
                let displayed = status.stringValue
                guard let digits = displayed.split(separator: " ").first(where: {
                    $0.count == 6 && $0.allSatisfy(\.isNumber)
                }) else { return nil }
                host.start()
                guard let retry = wireless, retry !== first else { return nil }
                retry.stateUpdateHandler?(.waiting(denied))
                guard status.stringValue == displayed else { return nil }
                retry.stateUpdateHandler?(.failed(denied))
                codeSurvived = status.stringValue == displayed && LiveMacCableTransport.port == port
                return codeSurvived ? String(digits) : nil
            }, matched: { _ in }, stage: { _ in }, remember: { stored = $0 })
        }
        try await wait { button("Approve iPad", in: host.controls) != nil }
        button("Approve iPad", in: host.controls)?.performClick(nil)
        try await pad.value
        guard codeSurvived, let local = try store.read(), local.secret == stored?.secret else {
            throw ProbeFailure("Direct pairing lost the displayed code or failed to remember the approved peer.")
        }
        guard let remote = stored else { throw LivePairWire.invalid }
        var ingress: LiveSetupLane?
        host.onRequest = { ingress = $0.routeHint?.lane; return .waiting }
        let legacy = LiveCableIO.localConnection(port)
        LiveCableIO.start(legacy)
        defer { legacy.cancel() }
        let welcome = try await LivePairProtocol.greeting(on: legacy)
        // Simulate installing a healthy cable route while a same-lane setup reply is in flight.
        host.useRoutes(wifi: false, cable: true, bluetooth: false)
        _ = try await LivePairProtocol.request(on: legacy, peer: remote, greeting: welcome,
                                              request: LivePairRequest(askToShare: false, stoppedRun: nil))
        guard ingress == .cable else { throw ProbeFailure("A legacy authenticated USB request lost its actual setup route.") }
        host.useRoutes(wifi: true, cable: true, bluetooth: false)
        try await wait { wireless?.state == .ready && LiveMacCableTransport.port == port }
        let pairedInstance = host.instance
        host.useRoutes(wifi: false, cable: true, bluetooth: false)
        host.start()
        try await wait { wireless?.state == .cancelled }
        guard LiveMacCableTransport.port != nil, let forget = button(String(localized: "Forget iPad"), in: host.controls) else {
            throw ProbeFailure("The remembered peer must retain USB setup and its Forget action.")
        }
        try await checkForgetConfirmation(host: host, store: store, peer: local, button: forget, status: status)
        guard try store.read() == nil, LiveMacCableTransport.port == nil, host.instance != pairedInstance else {
            throw ProbeFailure("Forgetting must close the setup route and retire its discovery identifier.")
        }
        pair.performClick(nil)
        try await wait { LiveMacCableTransport.port != nil }
        host.closeEnrollmentWindow()
        guard LiveMacCableTransport.port == nil, button("Cancel", in: host.controls) == nil else {
            throw ProbeFailure("Closing the pairing window must stop advertising the unpaired Mac.")
        }
        print("PASS dormant unpaired host, locally opened code comparison and approval, direct setup through Bonjour denial, authenticated legacy USB ingress across scope change, Wi-Fi reopened after loss, USB-only route, default cancellation, confirmation bound to current host and peer, forget and cancel cleanup")
    }

    static func checkForgetConfirmation(host: LiveMacPairing, store: MemoryPairStore, peer: LivePairRecord,
                                        button: NSButton, status: NSTextField) async throws {
        guard let actions = button.superview,
              let statusIndex = host.controls.arrangedSubviews.firstIndex(of: status),
              let actionsIndex = host.controls.arrangedSubviews.firstIndex(of: actions), statusIndex < actionsIndex else {
            throw ProbeFailure("The paired identity must precede its action.")
        }
        let window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: 480, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host.controls
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.orderBack(nil)
        var revocations = 0
        host.onForget = { revocations += 1 }

        func open() throws -> NSWindow {
            button.performClick(nil)
            guard let sheet = window.attachedSheet else { throw ProbeFailure("Forget must present a sheet on its host window.") }
            return sheet
        }
        let first = try open()
        guard try store.read() == peer, revocations == 0, let cancel = first.defaultButtonCell?.controlView as? NSButton,
              cancel.title == String(localized: "Cancel"), !cancel.hasDestructiveAction,
              cancel.keyEquivalent == "\r" else { throw ProbeFailure("The default action must be Cancel.") }
        try sendKey("\r", code: 36, to: first)
        try await wait { window.attachedSheet == nil }
        let second = try open()
        try sendKey("\u{1b}", code: 53, to: second)
        try await wait { window.attachedSheet == nil }
        guard try store.read() == peer, revocations == 0 else { throw ProbeFailure("Cancelling must preserve the paired device and sharing.") }

        let obsolete = try open()
        host.stop()
        host.start()
        try await wait { window.attachedSheet == nil }
        guard obsolete.sheetParent == nil, try store.read() == peer, revocations == 0 else {
            throw ProbeFailure("A stopped host must dismiss its confirmation before restarting with the same peer.")
        }

        let changed = try open()
        let replacement = LivePairRecord(name: peer.name, secret: ProbeInvitation.randomBytes())
        try store.forget()
        try store.add(replacement)
        window.endSheet(changed, returnCode: .alertSecondButtonReturn)
        try await wait { host.peer == replacement }
        guard try store.read() == replacement, revocations == 1 else {
            throw ProbeFailure("Confirmation for an earlier identity must preserve the replacement, even with the same display name.")
        }

        let confirmed = try open()
        guard let action = confirmed.contentView.flatMap(destructiveButton), action.keyEquivalent.isEmpty else {
            throw ProbeFailure("The destructive button must require an explicit choice.")
        }
        action.performClick(nil)
        try await wait { host.peer == nil }
        guard revocations == 2 else { throw ProbeFailure("Confirming must revoke the current grant once.") }
    }

    static func destructiveButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.hasDestructiveAction { return button }
        return view.subviews.lazy.compactMap(destructiveButton).first
    }

    static func sendKey(_ value: String, code: UInt16, to window: NSWindow) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: value,
                                           charactersIgnoringModifiers: value, isARepeat: false, keyCode: code) else {
            throw ProbeFailure("The fixture could not create a keyboard event.")
        }
        NSApp.sendEvent(event)
    }

    static func field(_ id: String, in stack: NSStackView) -> NSTextField? {
        stack.arrangedSubviews.compactMap { $0 as? NSTextField }.first { $0.accessibilityIdentifier() == id }
    }

    static func button(_ text: String, in stack: NSStackView) -> NSButton? {
        stack.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
            .compactMap { $0 as? NSButton }.first { $0.title == text && !$0.isHidden && $0.isEnabled }
    }

    static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw ProbeFailure("The expected pairing control did not become available.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
