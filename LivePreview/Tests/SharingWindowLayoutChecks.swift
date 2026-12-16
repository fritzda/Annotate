import AppKit

@main @MainActor
private enum SharingWindowLayoutChecks {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try checkPairedAccess()
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 620, height: 286),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Annotate Live"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = StudioChrome.graphite
        let display = NSPopUpButton(frame: .zero, pullsDown: false)
        display.addItem(withTitle: "Built-in Retina Display  (1470 × 956)")
        let route = NSPopUpButton(frame: .zero, pullsDown: false)
        route.addItems(withTitles: ["Local Wi-Fi", "Nearby Wi-Fi", "USB-C Cable", "Bluetooth", "Automatic"])
        route.selectItem(withTitle: "Automatic")
        let action = NSButton(title: "Stop Sharing", target: nil, action: nil)
        action.bezelColor = StudioChrome.mint
        let switching = NSButton(checkboxWithTitle: "Allow iPad to switch among these displays", target: nil, action: nil)
        let cursor = NSButton(checkboxWithTitle: "Allow iPad cursor on this display", target: nil, action: nil)
        let slide = NSButton(title: "Allow iPad Slide Control…", target: nil, action: nil)
        slide.isHidden = true
        switching.contentTintColor = StudioChrome.mint
        cursor.contentTintColor = StudioChrome.mint
        let status = NSTextField(wrappingLabelWithString: "Sharing Built-in Retina Display over USB-C Cable.")
        // Set the presentation state on the actual controls without opening listeners or reading Keychain.
        let pairing = LiveMacPairing()
        pairing.useRoutes(wifi: true, cable: false, bluetooth: true)
        HostSharingLayout.install(in: window, displays: display, route: route, action: action, allowSwitching: switching,
                                  cursorControl: cursor, slideControl: slide, text: status, pairing: pairing)
        let controls = pairing.controls
        // A hidden control can be detached from the view hierarchy. Retain the arranged views by name.
        let fields = controls.arrangedSubviews.compactMap { $0 as? NSTextField }
        let buttons = controls.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
            .compactMap { $0 as? NSButton }
        guard let allowCursor = buttons.first(where: { $0.identifier?.rawValue == "pairing.allowCursor" }),
              let allowSlides = buttons.first(where: { $0.identifier?.rawValue == "pairing.allowSlides" }) else {
            throw ProbeFailure("The paired iPad needs independent cursor and slide permissions.")
        }
        guard let identity = fields.first(where: { $0.accessibilityIdentifier() == "pairingStatus" }),
              let routes = fields.first(where: { $0.accessibilityIdentifier() == "pairingRoutes" }),
              let pair = buttons.first(where: { $0.title == "Pair an iPad" }),
              let cancel = buttons.first(where: { $0.title == String(localized: "Cancel") }),
              let forget = buttons.first(where: { $0.title == String(localized: "Forget iPad") }),
              let content = window.contentView else { throw ProbeFailure("Missing production sharing controls.") }

        func check(_ scenario: String, actions: [NSButton], routeVisible: Bool, fitsWindow: Bool = false) throws {
            window.layoutIfNeeded()
            content.layoutSubtreeIfNeeded()
            guard Set(buttons.filter { !$0.isHidden }) == Set(actions), routes.isHidden != routeVisible else {
                throw ProbeFailure("Unexpected pairing actions or route status in \(scenario).")
            }
            let document = identity.enclosingScrollView?.documentView ?? content
            var rows: [[NSView]] = [[display, route, action], [switching], [cursor]]
            if !slide.isHidden { rows.append([slide]) }
            rows += [[status], [identity], actions]
            if routeVisible { rows.append([routes]) }
            var previous: CGRect?
            for row in rows {
                var bounds = CGRect.null
                for view in row {
                    let frame = view.convert(view.bounds, to: nil)
                    guard view.window === window, !frame.isEmpty, !bounds.intersects(frame),
                          document.bounds.contains(view.convert(view.bounds, to: document)),
                          !fitsWindow || content.bounds.contains(view.convert(view.bounds, to: content)) else {
                        throw ProbeFailure("A control is clipped, detached or overlaps its neighbor in \(scenario): \(view).")
                    }
                    bounds = bounds.union(frame)
                    if let field = view as? NSTextField, let cell = field.cell {
                        let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: frame.width, height: 10_000))
                        guard frame.height >= ceil(needed.height) else {
                            throw ProbeFailure("A message is clipped in \(scenario): \(field.stringValue).")
                        }
                    }
                }
                if let previous, previous.minY - bounds.maxY < 2 {
                    throw ProbeFailure("Sharing rows overlap or are out of order in \(scenario): \(previous) above \(bounds).")
                }
                previous = bounds
            }
        }

        func snapshot(_ name: String) throws {
            guard let directory = CommandLine.arguments.dropFirst().first else { return }
            window.layoutIfNeeded()
            guard let frame = content.superview, let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
                throw ProbeFailure("AppKit could not render the sharing window.")
            }
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ProbeFailure("Missing PNG.") }
            try png.write(to: URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name + ".png"))
        }

        // Automatic discovery initially shows Bluetooth setup. A healthy USB route hides that message.
        window.layoutIfNeeded()
        pair.isHidden = true
        forget.isHidden = false
        cursor.title = "Start cursor on this display"
        allowCursor.isHidden = false
        allowSlides.isHidden = false
        allowCursor.state = .on
        allowSlides.state = .on
        identity.stringValue = "Paired with iPad"
        window.layoutIfNeeded()
        routes.stringValue = ""
        routes.isHidden = true
        try snapshot("paired")
        let pairedActions = [allowCursor, allowSlides, forget]
        try check("paired USB share", actions: pairedActions, routeVisible: false, fitsWindow: true)

        slide.isHidden = false
        try check("paired with a pending slide request", actions: pairedActions, routeVisible: false, fitsWindow: true)
        try snapshot("pending-slides")
        slide.title = "No slideshow on this display · Retry…"
        identity.stringValue = "Paired with " + String(repeating: "Classroom presentation iPad ", count: 3)
        routes.stringValue = "Wi-Fi discovery is unavailable. For Wi-Fi, allow Annotate in System Settings → " +
            "Privacy & Security → Local Network. Choose Bluetooth on the Mac to pair over Bluetooth."
        routes.isHidden = false
        status.stringValue = "The shared display changed. Choose a display to continue. " +
            String(repeating: "Presentation display ", count: 5)
        for size in [CGSize(width: 620, height: 286), CGSize(width: 480, height: 220), CGSize(width: 800, height: 380)] {
            window.setContentSize(size)
            try check("paired with a route error at \(size)", actions: pairedActions, routeVisible: true)
            if size.width == 480 {
                guard let scroll = routes.enclosingScrollView, let document = scroll.documentView else {
                    throw ProbeFailure("Long route messages must remain reachable in a short window.")
                }
                let frame = routes.convert(routes.bounds, to: document)
                guard !document.visibleRect.contains(frame) else {
                    throw ProbeFailure("The short-window fixture did not overflow its viewport.")
                }
                document.scrollToVisible(frame)
                guard document.visibleRect.contains(frame) else {
                    throw ProbeFailure("Scrolling failed to reveal the entire route explanation.")
                }
                try snapshot("narrow-scrolled")
                document.scrollToVisible(display.convert(display.bounds, to: document))
            }
        }
        try snapshot("route-error")
        routes.isHidden = true
        slide.isHidden = true
        pair.isHidden = false
        forget.isHidden = true
        cursor.title = "Allow iPad cursor on this display"
        allowCursor.isHidden = true
        allowSlides.isHidden = true
        identity.stringValue = "Choose Pair an iPad to allow pairing for 90 seconds."
        window.setContentSize(CGSize(width: 620, height: 286))
        action.title = "Share with iPad"
        status.stringValue = "Choose the Mac display to share with your iPad."
        try check("unpaired after route recovery", actions: [pair], routeVisible: false, fitsWindow: true)
        cancel.isHidden = false
        identity.stringValue = "On your iPad, tap Connect and choose Annotate Mac."
        try check("pairing in progress", actions: [pair, cancel], routeVisible: false, fitsWindow: true)
        cancel.isHidden = true
        try check("cancelled enrollment", actions: [pair], routeVisible: false, fitsWindow: true)
        print("PASS sharing rows, wrapping, bounds and hidden controls across pairing, route changes and window sizes")
    }

    private final class MemoryStore: LivePairStoring {
        var record: LivePairRecord?
        func read() throws -> LivePairRecord? { record }
        func add(_ peer: LivePairRecord) throws { record = peer }
        func forget() throws { record = nil }
    }

    private static func checkPairedAccess() throws {
        let suite = "Annotate.PairedControls.Test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryStore()
        let host = LiveMacPairing(store: store, controlDefaults: defaults)
        host.useRoutes(wifi: false, cable: false, bluetooth: false)
        defer { host.stop() }
        let original = LivePairRecord(name: "Classroom iPad", secret: Data(repeating: 5, count: 32))
        let replacement = LivePairRecord(name: original.name, secret: Data(repeating: 6, count: 32))
        let grant = LiveSharePeer(original), otherGrant = LiveSharePeer(replacement)
        host.start()
        guard host.allows(.cursor, for: grant) == nil else { throw ProbeFailure("An unpaired host accepted a control request.") }
        store.record = original
        host.start()
        let buttons = host.controls.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        guard let cursor = buttons.first(where: { $0.identifier?.rawValue == "pairing.allowCursor" }),
              let slides = buttons.first(where: { $0.identifier?.rawValue == "pairing.allowSlides" }),
              !cursor.isHidden, !slides.isHidden, cursor.state == .on, slides.state == .on,
              host.allows(.cursor, for: grant) == true, host.allows(.slides, for: grant) == true,
              host.allows(.slides, for: otherGrant) == nil, host.allows(.cursor, for: nil) == nil else {
            throw ProbeFailure("Only the matching paired iPad should start with both controls available.")
        }
        var changes = [PairedControl]()
        host.onControlChange = { changes.append($0) }
        cursor.state = .off
        NSApp.sendAction(cursor.action!, to: cursor.target, from: cursor)
        guard changes == [.cursor], host.allows(.cursor, for: grant) == false, host.allows(.slides, for: grant) == true else {
            throw ProbeFailure("Turning off cursor access must notify the cursor feature alone.")
        }
        host.stop()
        guard host.allows(.cursor, for: grant) == nil else { throw ProbeFailure("A stopped host retained paired privileges.") }
        host.start()
        guard cursor.state == .off, slides.state == .on else { throw ProbeFailure("The peer’s preferences did not survive reconnect.") }
        store.record = replacement
        host.start()
        guard host.allows(.cursor, for: grant) == nil, host.allows(.cursor, for: otherGrant) == true else {
            throw ProbeFailure("A replacement with the same display name inherited the previous peer’s identity or settings.")
        }
        slides.state = .off
        NSApp.sendAction(slides.action!, to: slides.target, from: slides)
        guard changes == [.cursor, .slides], host.allows(.slides, for: otherGrant) == false else {
            throw ProbeFailure("The Mac could not revoke the replacement iPad’s slide access independently.")
        }
        slides.state = .on
        NSApp.sendAction(slides.action!, to: slides.target, from: slides)
        host.stop()
        host.start()
        guard changes.last == .slides, slides.state == .on, host.allows(.slides, for: otherGrant) == true else {
            throw ProbeFailure("Enabling slide control did not restore it for the paired iPad.")
        }
        print("PASS paired controls default on, independent revocation, durable opt-out, and exact paired identity")
    }
}
