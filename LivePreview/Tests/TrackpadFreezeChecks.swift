import AppKit

// An authenticated display and capturer stub for the production Mac cursor feature.
// Keeping the drawing epoch active while freezing reproduces the normal host lifecycle.
@MainActor
final class LiveStudioMac {
    final class Host {
        let activeDisplayEpoch: UUID? = UUID()
        let activeScreen = NSScreen.screens.first
        let cursorPeerName: String? = "Fixture iPad"
        var cursorDisplayEpoch: UUID?
        private(set) var windowReveals = 0
        init() { cursorDisplayEpoch = activeDisplayEpoch }
        func reveal() { windowReveals += 1 }
    }
    let host = Host()
    let link: Bool? = true
    var sent = [LiveStudioCommand]()
    func send(_ kind: String, flag: Bool? = nil, payload: Data? = nil) {
        sent.append(LiveStudioCommand(kind: "studio." + kind, epoch: host.activeDisplayEpoch!, flag: flag, payload: payload))
    }
}

@MainActor protocol LiveStudioMacFeature { init(studio: LiveStudioMac) }
@MainActor enum HostDisplayGrant {
    static func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
@main @MainActor
private enum TrackpadFreezeChecks {
    // The unshown window has coordinates on the shared display. Record ordering without calling WindowServer.
    private final class SharingWindowSpy: NSWindow {
        var orders = [String]()
        override func orderOut(_ sender: Any?) { orders.append("orderOut") }
        override func orderFront(_ sender: Any?) { orders.append("orderFront") }
        override func orderBack(_ sender: Any?) { orders.append("orderBack") }
        override func makeKey() { orders.append("makeKey") }
        override func makeKeyAndOrderFront(_ sender: Any?) { orders.append("makeKeyAndOrderFront") }
        override func miniaturize(_ sender: Any?) { orders.append("miniaturize") }
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for (peer, display) in [
            ("Classroom iPad", "Built-in Retina Display"),
            (String(repeating: "Classroom iPad ", count: 6), String(repeating: "Presentation Display ", count: 5))
        ] {
            let sheet = StudioMacTrackpad.approvalSheet(peer: peer, display: display)
            sheet.layout()
            guard let scope = sheet.accessoryView as? NSTextField, let parent = sheet.window.contentView else {
                preconditionFailure("Cursor approval must show the iPad and the destination display")
            }
            parent.layoutSubtreeIfNeeded()
            let label = scope.convert(scope.bounds, to: parent)
            precondition(scope.stringValue.contains(peer) && scope.stringValue.contains(display))
            let required = scope.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.width, height: 1000))
            precondition(label.height >= ceil(required.height) && parent.bounds.contains(label))
            for button in sheet.buttons {
                let frame = button.convert(button.bounds, to: parent)
                precondition(parent.bounds.contains(frame) && !frame.intersects(label), "Scope overlaps an approval action")
            }
            precondition(sheet.buttons[0].keyEquivalent == "\r" && sheet.buttons[1].keyEquivalent.isEmpty)
        }
        let studio = LiveStudioMac(), host = studio.host
        guard let screen = host.activeScreen else { preconditionFailure("Run the cursor test from a logged-in Mac session") }
        let epoch = host.activeDisplayEpoch!
        var permitsPosting = false, permissionRequests = 0
        let permissions = StudioMacTrackpad.Permissions(trusted: { true }, mayPost: { permitsPosting },
                                                      requestTrust: {}, requestPost: { permissionRequests += 1 })
        var sheets = [NSAlert]()
        var responses = [@MainActor (NSApplication.ModalResponse) -> Void]()
        let cursor = StudioMacTrackpad(studio: studio, permissions: permissions) { alert, _, reply in
            sheets.append(alert)
            responses.append(reply)
        }
        let window = SharingWindowSpy(contentRect: CGRect(x: screen.frame.midX - 200, y: screen.frame.midY - 110,
                                                          width: 400, height: 220),
                                      styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = cursor.displayButton
        let initialFrame = window.frame
        precondition(initialFrame.intersects(screen.frame) && !window.isVisible)
        var unexpectedWindowChanges = [String]()
        func checkWindow(_ approval: String) {
            if window.frame != initialFrame { unexpectedWindowChanges.append("\(approval) moved the sharing window") }
            unexpectedWindowChanges += window.orders.map { "\(approval) called \($0)" }
            window.orders.removeAll()
        }
        let request = LiveStudioCommand(kind: "studio.trackpadRequest", epoch: epoch)
        func freeze() {
            host.cursorDisplayEpoch = nil
            cursor.displayChanged()
        }
        func resume() {
            host.cursorDisplayEpoch = epoch
            cursor.displayChanged()
        }
        func grants() -> [UUID] {
            studio.sent.filter { $0.flag == true }.map { command in
                guard let payload = command.payload, let grant = try? JSONDecoder().decode(TrackpadGrant.self, from: payload)
                else { preconditionFailure("Invalid positive cursor grant") }
                return grant.id
            }
        }
        func answer(_ index: Int) { responses[index](.alertSecondButtonReturn) }

        cursor.displayChanged()
        precondition(cursor.receive(request) && cursor.receive(request) && sheets.count == 1 && grants().isEmpty)
        let review = cursor.menuItems().first { $0.tag == 0 }!
        precondition(cursor.validateMenuItem(review) && review.title == "Review iPad Cursor Request…",
                     "A pending sheet must be findable from the Mac status menu during a fullscreen show")
        precondition(host.windowReveals == 0, "Repeated iPad requests must leave the foreground app alone")
        NSApp.sendAction(review.action!, to: review.target, from: review)
        precondition(host.windowReveals == 1 && sheets.count == 1 && grants().isEmpty && permissionRequests == 0,
                     "Local Review must reveal the existing Mac decision without granting control")
        freeze()
        NSApp.sendAction(review.action!, to: review.target, from: review)
        precondition(host.windowReveals == 1 && grants().isEmpty)
        answer(0)
        precondition(host.activeDisplayEpoch == epoch && !cursor.displayButton.isEnabled && grants().isEmpty && permissionRequests == 0)
        precondition(cursor.receive(request) && sheets.count == 1 && grants().isEmpty)

        resume()
        precondition(cursor.receive(request) && sheets.count == 2)
        NSApp.sendAction(review.action!, to: review.target, from: review)
        precondition(host.windowReveals == 1 && grants().isEmpty && permissionRequests == 0,
                     "An old Review command must not act on a replacement request for the same display")
        answer(1)
        precondition(permissionRequests == 1 && cursor.displayButton.state == .on && grants().isEmpty)
        freeze()
        permitsPosting = true
        resume()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.65))
        precondition(grants().isEmpty && cursor.displayButton.state == .off, "A retired permission wait granted control after resume")

        precondition(cursor.receive(request) && cursor.receive(request) && sheets.count == 3)
        answer(2)
        let first = grants()
        precondition(first.count == 1 && cursor.displayButton.state == .on)
        checkWindow("Request sheet")
        freeze()
        precondition(cursor.displayButton.state == .off && !cursor.displayButton.isEnabled)
        let reason = try JSONDecoder().decode(TrackpadAccessStatus.self, from: studio.sent.last!.payload!)
        precondition(studio.sent.last?.flag == false && reason == .resumeVideo && grants() == first)
        resume()
        precondition(grants() == first && cursor.displayButton.isEnabled)
        guard let action = cursor.displayButton.action else { preconditionFailure("No local grant action") }
        NSApp.sendAction(action, to: cursor.displayButton.target, from: cursor.displayButton)
        let rearmed = grants()
        precondition(rearmed.count == 2 && rearmed[0] != rearmed[1])
        checkWindow("Local checkbox")
        freeze()
        resume()
        precondition(cursor.receive(request) && sheets.count == 4)
        responses[3](.alertFirstButtonReturn)
        freeze()
        resume()
        precondition(cursor.receive(request) && sheets.count == 4 && grants() == rearmed,
                     "Freezing and resuming should honor the Mac user's Keep Off choice")
        NSApp.sendAction(action, to: cursor.displayButton.target, from: cursor.displayButton)
        precondition(grants().count == 3, "The local Mac user can enable control after choosing Keep Off")
        checkWindow("Local checkbox after Keep Off")
        cursor.displayChanged()

        permitsPosting = false
        NSApp.sendAction(action, to: cursor.displayButton.target, from: cursor.displayButton)
        precondition(permissionRequests == 2 && grants().count == 3)
        permitsPosting = true
        let deadline = Date(timeIntervalSinceNow: 3)
        while grants().count == 3 && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        precondition(grants().count == 4 && cursor.displayButton.state == .on, "Pending local approval did not arm the cursor")
        checkWindow("Deferred Accessibility")
        precondition(host.windowReveals == 1, "Only the explicit Review action should have revealed the sharing window")
        precondition(unexpectedWindowChanges.isEmpty, unexpectedWindowChanges.joined(separator: ", "))
        cursor.displayChanged()
        print("PASS cursor revocation and fresh grants; sheet, checkbox and deferred approval preserve sharing window placement and order")
    }
}
