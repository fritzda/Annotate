import AppKit

// An authenticated display and capturer stub for the production Mac cursor feature.
// Keeping the drawing epoch active while freezing reproduces the normal host lifecycle.
@MainActor
final class LiveStudioMac {
    final class Host {
        var activeDisplayEpoch: UUID? = UUID()
        let activeScreen = NSScreen.screens.first
        let cursorPeerName: String? = "Fixture iPad"
        var pairedCursorAllowed: Bool?
        var pairedControlShareID: UUID? = UUID()
        var cursorDisplayEpoch: UUID?
        private(set) var windowReveals = 0
        init() { cursorDisplayEpoch = activeDisplayEpoch }
        func reveal() { windowReveals += 1 }
        func requestControlAccessibility() { preconditionFailure("Test the cursor with injected permissions") }
    }
    let host = Host()
    var link: Bool? = true
    var sent = [LiveStudioCommand]()
    func send(_ kind: String, flag: Bool? = nil, payload: Data? = nil) {
        guard let epoch = host.activeDisplayEpoch, link != nil else { return }
        sent.append(LiveStudioCommand(kind: "studio." + kind, epoch: epoch, flag: flag, payload: payload))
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
    private final class TargetSpy: TrackpadTarget {
        let name = "Fixture display"
        var focused = true
        var ordinaryHit = true
        var delivered = [TrackpadAction]()
        var released = 0
        func permits(_ action: TrackpadAction, at point: CGPoint) -> Bool { ordinaryHit }
        func deliver(_ input: TrackpadInput, at point: CGPoint) { delivered.append(input.action) }
        func release() { released += 1 }
    }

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
        try checkPairedCursor()
        checkPairedPermissions()
        checkWindowScope()
        checkRetainedMenuActions()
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
        let cursor = StudioMacTrackpad(studio: studio, permissions: permissions, directHost: true,
                                      makeDisplayTarget: { _, _ in TargetSpy() }) { alert, _, reply in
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
        print("PASS paired cursor start, retained menu Start/Stop/Cancel across focus and share changes, window-only scope, deferred OS permission and legacy approval")
    }

    private static func checkPairedCursor() throws {
        let studio = LiveStudioMac(), host = studio.host
        precondition(host.activeScreen != nil, "An offscreen AppKit check needs a logged-in Mac display")
        let epoch = host.activeDisplayEpoch!
        let request = LiveStudioCommand(kind: "studio.trackpadRequest", epoch: epoch)
        host.pairedCursorAllowed = true
        var prompts = 0, sheets = 0
        let target = TargetSpy()
        let permissions = StudioMacTrackpad.Permissions(trusted: { true }, mayPost: { true },
                                                       requestTrust: { prompts += 1 }, requestPost: { prompts += 1 })
        let cursor = StudioMacTrackpad(studio: studio, permissions: permissions, directHost: true,
                                      makeDisplayTarget: { _, _ in target }) { _, _, _ in sheets += 1 }
        let window = SharingWindowSpy(contentRect: CGRect(x: 0, y: 0, width: 300, height: 160),
                                      styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = cursor.displayButton
        func grants() -> [UUID] {
            studio.sent.filter { $0.flag == true }.map { try! JSONDecoder().decode(TrackpadGrant.self, from: $0.payload!).id }
        }
        cursor.displayChanged()
        precondition(cursor.receive(.init(kind: "studio.trackpadRequest", epoch: UUID())) && studio.sent.isEmpty)
        precondition(cursor.receive(request) && grants().count == 1 && sheets == 0 && prompts == 0,
                     "Choosing Cursor on a permitted paired iPad must immediately grant the shared display")
        let id = grants()[0]
        precondition(cursor.receive(request) && grants() == [id, id], "An iPad retry must preserve the active grant")
        precondition(window.orders.isEmpty && host.windowReveals == 0 && !window.isVisible)
        let gesture = UUID()
        func send(_ action: TrackpadAction, sequence: UInt64, grant: UUID = id, commandEpoch: UUID = epoch) throws {
            let input = TrackpadInput(grant: grant, gesture: gesture, sequence: sequence, action: action, u: 0.4, v: 0.3)
            let command = LiveStudioCommand(kind: "studio.trackpad", epoch: commandEpoch, payload: try JSONEncoder().encode(input))
            precondition(cursor.receive(command))
        }
        try send(.click, sequence: 1, commandEpoch: UUID())
        target.ordinaryHit = false
        try send(.click, sequence: 2)
        target.ordinaryHit = true
        try send(.dragBegin, sequence: 3)
        precondition(target.delivered == [.dragBegin], "Only the authorized display hit may receive cursor input")

        let stop = cursor.menuItems().first { $0.tag == 0 }!
        precondition(cursor.validateMenuItem(stop) && stop.title.contains("Stop"))
        NSApp.sendAction(stop.action!, to: stop.target, from: stop)
        try send(.dragMove, sequence: 4)
        precondition(target.delivered == [.dragBegin] && target.released == 1, "Stopping must release a held drag")
        precondition(cursor.receive(request) && grants() == [id, id] && cursor.displayButton.state == .off,
                     "Repeating a request must honor the Mac’s Stop command")
        host.cursorDisplayEpoch = nil
        cursor.displayChanged()
        host.cursorDisplayEpoch = epoch
        cursor.displayChanged()
        precondition(cursor.receive(request) && grants() == [id, id], "A freeze must preserve the Mac’s Stop choice")
        let switched = UUID()
        host.activeDisplayEpoch = switched
        host.cursorDisplayEpoch = switched
        cursor.displayChanged()
        let switchedRequest = LiveStudioCommand(kind: "studio.trackpadRequest", epoch: switched)
        precondition(cursor.receive(switchedRequest) && grants() == [id, id], "Switching displays must preserve Stop for this share")

        host.pairedControlShareID = UUID()
        cursor.displayChanged()
        precondition(cursor.receive(switchedRequest) && grants().count == 3 && grants().last != id)
        let fresh = grants().last!
        host.pairedCursorAllowed = false
        try send(.click, sequence: 1, grant: fresh, commandEpoch: switched)
        precondition(target.delivered == [.dragBegin] && target.released == 2,
                     "An input racing a policy change must release its grant without delivery")
        cursor.pairedAccessChanged()
        precondition(cursor.receive(switchedRequest) && !cursor.displayButton.isEnabled && grants().count == 3 && sheets == 0)
        let disabled = try JSONDecoder().decode(TrackpadAccessStatus.self, from: studio.sent.last!.payload!)
        precondition(disabled == .disabled && !cursor.validateMenuItem(stop))
        host.pairedCursorAllowed = true
        cursor.pairedAccessChanged()
        precondition(cursor.receive(switchedRequest) && grants().count == 4 && cursor.displayButton.isEnabled)
        host.pairedCursorAllowed = nil
        try send(.click, sequence: 1, grant: grants().last!, commandEpoch: switched)
        precondition(target.delivered == [.dragBegin] && target.released == 3, "Losing the paired identity must invalidate input")
        precondition(cursor.receive(switchedRequest) && sheets == 1 && grants().count == 4)
        precondition(prompts == 0 && window.orders.isEmpty && !window.isVisible)
        cursor.displayChanged()
    }

    private static func checkPairedPermissions() {
        let studio = LiveStudioMac(), host = studio.host, epoch = studio.host.activeDisplayEpoch!
        host.pairedCursorAllowed = true
        var trusted = false, post = false, trustRequests = 0, postRequests = 0
        let permissions = StudioMacTrackpad.Permissions(trusted: { trusted }, mayPost: { post },
                                                       requestTrust: { trustRequests += 1 }, requestPost: { postRequests += 1 })
        let request = LiveStudioCommand(kind: "studio.trackpadRequest", epoch: epoch)
        let store = StudioMacTrackpad(studio: studio, permissions: permissions, directHost: false) { _, _, _ in
            preconditionFailure("The sandbox host cannot approve cursor control")
        }
        precondition(store.receive(request) && trustRequests == 0 && postRequests == 0)
        precondition(try! JSONDecoder().decode(TrackpadAccessStatus.self, from: studio.sent.last!.payload!) == .directHost)

        let cursor = StudioMacTrackpad(studio: studio, permissions: permissions, directHost: true,
                                      makeDisplayTarget: { _, _ in TargetSpy() }) { _, _, _ in
            preconditionFailure("A permitted paired cursor must go directly to OS permissions")
        }
        func grants() -> Int { studio.sent.filter { $0.flag == true }.count }
        func waitUntil(_ check: () -> Bool) {
            let deadline = Date(timeIntervalSinceNow: 3)
            while !check(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
            precondition(check())
        }

        host.cursorDisplayEpoch = nil
        cursor.displayChanged()
        precondition(cursor.receive(request) && trustRequests == 0 && grants() == 0)
        host.cursorDisplayEpoch = epoch
        cursor.displayChanged()
        precondition(cursor.receive(request) && cursor.receive(request) && trustRequests == 1 && postRequests == 0 && grants() == 0)
        trusted = true
        waitUntil { postRequests == 1 }
        precondition(cursor.receive(request) && trustRequests == 1 && postRequests == 1)
        host.pairedCursorAllowed = false
        cursor.pairedAccessChanged()
        post = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        precondition(grants() == 0 && cursor.displayButton.state == .off, "A disabled peer gained input after an OS grant")

        host.pairedCursorAllowed = true
        cursor.pairedAccessChanged()
        post = false
        precondition(cursor.receive(request) && postRequests == 1, "Retrying must not prompt twice for the same share")
        post = true
        waitUntil { grants() == 1 }
        precondition(cursor.displayButton.state == .on && host.windowReveals == 0)
        post = false
        precondition(cursor.receive(request) && postRequests == 2,
                     "One explicit retry must request missing access even if it arrives before the grant watcher")
        host.pairedCursorAllowed = nil
        post = true
        waitUntil { cursor.displayButton.state == .off }
        precondition(grants() == 1, "A pending permission must not arm a different peer")
        host.pairedCursorAllowed = true
        cursor.pairedAccessChanged()
        precondition(cursor.receive(request) && grants() == 2)
        trusted = false
        waitUntil { cursor.displayButton.state == .off }
        precondition(trustRequests == 1, "A passive permission loss must revoke the grant without prompting")
        cursor.displayChanged()
    }

    private static func checkWindowScope() {
        let studio = LiveStudioMac(), window = TargetSpy()
        studio.host.pairedCursorAllowed = true
        var displays = 0
        let permissions = StudioMacTrackpad.Permissions(trusted: { true }, mayPost: { true },
                                                       requestTrust: { preconditionFailure("Unexpected Accessibility request") },
                                                       requestPost: { preconditionFailure("Unexpected post-event request") })
        let cursor = StudioMacTrackpad(studio: studio, permissions: permissions, directHost: true,
                                      makeDisplayTarget: { _, _ in
                                          displays += 1
                                          return TargetSpy()
                                      },
                                      captureWindow: { _ in window }) { _, _, _ in preconditionFailure("Unexpected sheet") }
        let document = cursor.menuItems().first { $0.tag == 1 }!
        precondition(cursor.validateMenuItem(document))
        NSApp.sendAction(document.action!, to: document.target, from: document)
        let request = LiveStudioCommand(kind: "studio.trackpadRequest", epoch: studio.host.activeDisplayEpoch!)
        precondition(cursor.receive(request) && studio.sent.last?.flag == true && displays == 0)
        let stop = cursor.menuItems().first { $0.tag == 1 }!
        precondition(cursor.validateMenuItem(stop) && stop.state == .on)
        window.focused = false
        precondition(cursor.receive(request) && cursor.receive(request) && window.released == 1 && displays == 0,
                     "A repeat request must never widen the Mac’s window-only grant after focus changes")
        window.focused = true
        NSApp.sendAction(stop.action!, to: stop.target, from: stop)
        precondition(studio.sent.last?.flag == false, "A displayed window Stop reopened the window after focus returned")
        let start = cursor.displayButton
        NSApp.sendAction(start.action!, to: start.target, from: start)
        precondition(displays == 1 && start.state == .on, "An explicit Mac Start may grant the shared display again")
        cursor.displayChanged()
    }

    private static func checkRetainedMenuActions() {
        let studio = LiveStudioMac(), host = studio.host
        host.pairedCursorAllowed = true
        var permitted = true
        let cursor = StudioMacTrackpad(studio: studio, permissions: .init(trusted: { true }, mayPost: { permitted },
            requestTrust: {}, requestPost: {}), directHost: true, makeDisplayTarget: { _, _ in TargetSpy() }) {
                _, _, _ in preconditionFailure("A paired menu action opened a sheet")
            }
        func request() {
            _ = cursor.receive(.init(kind: "studio.trackpadRequest", epoch: host.activeDisplayEpoch!))
        }
        func item(_ verb: String) -> NSMenuItem {
            let item = cursor.menuItems().first { $0.tag == 0 }!
            precondition(cursor.validateMenuItem(item) && item.title.hasPrefix(verb))
            return item
        }
        func choose(_ item: NSMenuItem) { NSApp.sendAction(item.action!, to: item.target, from: item) }
        func grants() -> Int { studio.sent.filter { $0.flag == true }.count }

        let start = item("Start")
        request()
        choose(start)
        precondition(grants() == 1 && cursor.displayButton.state == .on, "A displayed Start stopped a newly active grant")

        let stop = item("Stop")
        permitted = false
        let deadline = Date(timeIntervalSinceNow: 3)
        while cursor.displayButton.state == .on && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        precondition(cursor.displayButton.state == .off)
        permitted = true
        choose(stop)
        request()
        precondition(grants() == 1 && cursor.displayButton.state == .off, "A displayed Stop restarted a retired grant")

        permitted = false
        cursor.displayButton.performClick(nil)
        let cancel = item("Cancel")
        host.activeDisplayEpoch = UUID()
        host.cursorDisplayEpoch = host.activeDisplayEpoch
        cursor.displayChanged()
        permitted = true
        choose(cancel)
        choose(start)
        request()
        precondition(grants() == 1 && cursor.displayButton.state == .off, "The pending Cancel must still stop this share after an epoch change")

        let previousShareStart = item("Start")
        host.pairedControlShareID = UUID()
        cursor.displayChanged()
        let replies = studio.sent.count
        choose(previousShareStart)
        choose(stop)
        choose(cancel)
        precondition(studio.sent.count == replies && cursor.displayButton.state == .off, "An old action affected the replacement share")
        request()
        precondition(grants() == 2 && cursor.displayButton.state == .on)
        choose(stop)
        precondition(grants() == 2 && cursor.displayButton.state == .on, "An old Stop affected the replacement grant")

        let stopBeforeDisconnect = item("Stop")
        studio.link = nil
        host.pairedCursorAllowed = nil
        cursor.displayChanged()
        choose(stopBeforeDisconnect)
        studio.link = true
        host.pairedCursorAllowed = true
        cursor.displayChanged()
        request()
        precondition(grants() == 2 && cursor.displayButton.state == .off, "Stop must hold when this paired iPad reconnects to the same share")
        cursor.displayButton.performClick(nil)
        precondition(grants() == 3 && cursor.displayButton.state == .on)
        cursor.displayButton.performClick(nil)
        precondition(grants() == 3 && cursor.displayButton.state == .off)
        cursor.displayChanged()
    }
}
