import AppKit

@MainActor
enum PairedSlideGrantChecks {
    @MainActor private final class Fixture {
        let studio = LiveStudioMac()
        let player = SlideGrantChecks.Player()
        let events = NotificationCenter()
        let frame = CGRect(x: 1440, y: 0, width: 1024, height: 768)
        var direct = true, permitted = true, supported = true, audience = true
        var captures = 0, permissionRequests = 0
        var holdCapture = false
        var pending: CheckedContinuation<Void, Never>?
        var presentPicker: ((NSMenu) -> Bool)?
        var epoch: UUID { studio.host.activeDisplayEpoch! }
        var reply: SlideAccessReply? { studio.replies.last }
        lazy var slides = StudioMacSlides(studio: studio, directHost: { [unowned self] in direct },
            permitted: { [unowned self] in permitted }, requestPermission: { [unowned self] in permissionRequests += 1 },
            capture: { [unowned self] bounds in
                precondition(bounds == frame, "The audience window must be on the shared display.")
                captures += 1
                if holdCapture { await withCheckedContinuation { pending = $0 } }
                return audience ? player : nil
            }, supportedFrontmost: { [unowned self] in supported }, displayBounds: { [unowned self] in frame },
            workspaceNotifications: events, choices: { [unowned self] bounds in
                precondition(bounds == frame && presentPicker != nil, "A paired request enumerated the local window picker.")
                return [SlideApprovalChoice(title: "Fixture slideshow") { [unowned self] selection in
                    try selection.check()
                    player.selections += 1
                    return player
                }]
            }, presentChoices: { [unowned self] _, menu in presentPicker!(menu) })

        init() {
            studio.host.pairedControlShareID = UUID()
            studio.host.pairedSlidesAllowed = true
        }

        func request(epoch: UUID? = nil) { _ = slides.receive(LiveStudioCommand(kind: "studio.slideRequest", epoch: epoch ?? self.epoch)) }
        func leave() { _ = slides.receive(LiveStudioCommand(kind: "studio.slideLeave", epoch: epoch)) }
        func foregroundChanged() { events.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
        func menuItem(stopping: Bool) -> NSMenuItem {
            let item = slides.menuItems()[0]
            precondition(slides.validateMenuItem(item) && item.state == (stopping ? .on : .off))
            precondition(item.title.hasPrefix(stopping ? "Stop" : "Allow"))
            return item
        }
        func choose(_ item: NSMenuItem) { NSApp.sendAction(item.action!, to: item.target, from: item) }
        func step(_ grant: UUID, _ sequence: UInt64 = 1, direction: SlideDirection = .next) throws {
            let bytes = try JSONEncoder().encode(SlideStep(grant: grant, sequence: sequence, direction: direction))
            _ = slides.receive(LiveStudioCommand(kind: "studio.slideStep", epoch: epoch, payload: bytes))
        }
        func wait(_ description: String, until condition: () -> Bool) {
            let deadline = Date(timeIntervalSinceNow: 3)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
            precondition(condition(), description)
        }
        func ready() -> UUID {
            wait("Expected a paired grant for the foreground show.") { reply?.status == .ready && reply?.grant != nil }
            precondition(reply?.paired == true)
            return reply!.grant!
        }
    }

    static func run() throws {
        try clearOnSlideChange()
        try unresolvedSlide()
        try retirePendingObservation()
        try requestAndReturn()
        try localStopAndOptOut()
        try replaceShare()
        retainedMenuActions()
        pickerDuringPairedWait()
        dismissPicker()
        for reason in [Retirement.stop, .optOut, .display] { cancelOpenPicker(reason) }
        for reason in Retirement.allCases { try cancelPending(reason) }
        print("PASS paired foreground slide control, retained menu actions, Retry during local picking, picker dismissal, fresh grants on return, Stop and opt-out")
    }

    private static func clearOnSlideChange() throws {
        let fixture = Fixture()
        fixture.player.position = "one"
        fixture.request()
        let grant = fixture.ready()
        // A build, or the first slide's Back button, can report success while the slide stays put.
        try fixture.step(grant)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.28))
        precondition(fixture.studio.host.clearedEpochs.isEmpty)
        fixture.player.onStep = { direction in fixture.player.position = direction == .next ? "two" : "one" }
        try fixture.step(grant, 2)
        try fixture.step(grant, 3, direction: .previous)
        fixture.wait("Both a confirmed forward and a return must start clean.") { fixture.studio.host.clearedEpochs.count == 2 }
        precondition(fixture.studio.host.clearedEpochs == [fixture.epoch, fixture.epoch])
        try fixture.step(grant, 3) // Replayed reliable input.
        fixture.player.position = "three" // A keyboard jump on the Mac.
        fixture.wait("Changing the slide directly on the Mac must also clear the active display.") { fixture.studio.host.clearedEpochs.count == 3 }
        fixture.leave()
        fixture.player.position = "four"
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.55))
        precondition(fixture.studio.host.clearedEpochs.count == 3)
        fixture.player.onStep = nil
    }

    private static func unresolvedSlide() throws {
        let fixture = Fixture()
        fixture.request()
        let grant = fixture.ready()
        func answer(grant: UUID, sequence: UInt64, clear: Bool) throws {
            let choice = SlideInkChoice(grant: grant, sequence: sequence, clear: clear)
            let payload = try JSONEncoder().encode(choice)
            let bytes = try JSONEncoder().encode(LiveStudioCommand(kind: "studio.slideInkChoice", epoch: fixture.epoch, payload: payload))
            _ = fixture.slides.receive(LiveStudioCommand.read(bytes, epoch: fixture.epoch)!)
        }
        try fixture.step(grant)
        fixture.wait("Unknown player position should leave a decision on the iPad.") { fixture.reply?.inkQuestion == 1 }
        try answer(grant: UUID(), sequence: 1, clear: true)
        try answer(grant: grant, sequence: 9, clear: true)
        precondition(fixture.reply?.inkQuestion == 1 && fixture.studio.host.clearedEpochs.isEmpty)
        try answer(grant: grant, sequence: 1, clear: false)
        precondition(fixture.reply?.inkQuestion == nil && fixture.studio.host.clearedEpochs.isEmpty)
        try fixture.step(grant, 2)
        fixture.wait("Returning on the same player should also ask if its position is unknown.") { fixture.reply?.inkQuestion == 2 }
        try answer(grant: grant, sequence: 1, clear: true)
        try answer(grant: grant, sequence: 2, clear: true)
        try answer(grant: grant, sequence: 2, clear: true)
        precondition(fixture.studio.host.clearedEpochs == [fixture.epoch], "A manual answer is valid once for one step.")
        try fixture.step(grant, 3)
        fixture.wait("Expected third question.") { fixture.reply?.inkQuestion == 3 }
        fixture.player.focused = false
        try answer(grant: grant, sequence: 3, clear: true)
        precondition(fixture.studio.host.clearedEpochs == [fixture.epoch] && fixture.reply?.grant == nil)
        fixture.leave()
    }

    private static func retirePendingObservation() throws {
        let fixture = Fixture()
        fixture.player.position = "one"
        fixture.request()
        let grant = fixture.ready()
        fixture.player.suspendNextPosition = true
        try fixture.step(grant)
        fixture.wait("Expected a pending read of the old presentation.") { fixture.player.suspendedPosition != nil }
        fixture.leave()
        fixture.studio.host.activeDisplayEpoch = UUID()
        fixture.studio.host.cursorDisplayEpoch = fixture.epoch
        fixture.slides.displayChanged()
        fixture.player.suspendedPosition?.resume(returning: "two")
        fixture.player.suspendedPosition = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        precondition(fixture.studio.host.clearedEpochs.isEmpty, "A delayed sample cleared an unrelated display.")
    }

    private static func requestAndReturn() throws {
        let fixture = Fixture()
        fixture.request(epoch: UUID())
        precondition(fixture.reply == nil && fixture.captures == 0)
        fixture.direct = false
        fixture.request()
        precondition(fixture.reply?.status == .directHost && fixture.captures == 0)
        fixture.direct = true
        fixture.permitted = false
        fixture.supported = false
        fixture.request()
        precondition(fixture.reply?.status == .unsupported && fixture.reply?.paired == true && fixture.permissionRequests == 0)
        fixture.supported = true
        fixture.foregroundChanged()
        fixture.request()
        precondition(fixture.reply?.status == .accessibility && fixture.permissionRequests == 1 && fixture.captures == 0)
        fixture.permitted = true
        fixture.audience = false
        fixture.foregroundChanged()
        fixture.wait("An editor is ineligible.") { fixture.captures == 1 && fixture.reply?.status == .unsupported }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.65))
        precondition(fixture.captures == 1, "An idle slide request must wait for a user action or workspace change.")
        fixture.audience = true
        fixture.request()
        fixture.request()
        let grant = fixture.ready()
        precondition(fixture.captures == 2)
        try fixture.step(grant)
        fixture.player.focused = false
        fixture.foregroundChanged()
        precondition(fixture.reply?.status == .waitingForAudience && fixture.reply?.grant == nil)
        try fixture.step(grant, 2)
        fixture.request()
        fixture.player.focused = true
        fixture.foregroundChanged()
        let resumed = fixture.ready()
        precondition(resumed != grant && fixture.captures == 2 && fixture.player.resumeChecks == 1)
        try fixture.step(grant, 3)
        try fixture.step(resumed)
        precondition(fixture.player.actions == [.next, .next])
        fixture.permitted = false
        try fixture.step(resumed, 2)
        precondition(fixture.reply?.status == .accessibility && fixture.reply?.grant == nil && fixture.player.actions.count == 2)
        fixture.permitted = true
        fixture.foregroundChanged()
        precondition(fixture.reply?.grant == nil && fixture.captures == 2)
        fixture.request()
        precondition(fixture.ready() != resumed)
        fixture.leave()
    }

    private static func localStopAndOptOut() throws {
        let fixture = Fixture()
        fixture.request()
        let grant = fixture.ready()
        fixture.slides.approvalButton.performClick(nil)
        fixture.request()
        try fixture.step(grant)
        fixture.leave()
        fixture.studio.host.activeDisplayEpoch = UUID()
        fixture.studio.host.cursorDisplayEpoch = fixture.epoch
        fixture.slides.displayChanged()
        fixture.request()
        fixture.foregroundChanged()
        precondition(fixture.reply?.status == .stopped && fixture.captures == 1 && fixture.player.actions.isEmpty)
        fixture.studio.host.pairedSlidesAllowed = false
        fixture.slides.pairedAccessChanged()
        fixture.request()
        precondition(fixture.reply?.status == .stopped && !fixture.slides.approvalButton.isEnabled && fixture.captures == 1)
        fixture.studio.host.pairedSlidesAllowed = true
        fixture.slides.pairedAccessChanged()
        let renewed = fixture.ready()
        precondition(renewed != grant)
        // A step cannot beat the UI's policy-change notification.
        fixture.studio.host.pairedSlidesAllowed = false
        try fixture.step(renewed)
        precondition(fixture.player.actions.isEmpty && fixture.reply?.grant == nil)
        fixture.leave()
    }

    private static func replaceShare() throws {
        let fixture = Fixture()
        fixture.audience = false
        fixture.request()
        fixture.wait("Expected to wait for a show.") { fixture.reply?.status == .unsupported }
        fixture.studio.host.pairedControlShareID = UUID()
        fixture.audience = true
        fixture.foregroundChanged()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        precondition(fixture.captures == 1 && fixture.reply?.grant == nil, "A pending request followed another paired share.")
        fixture.request()
        let fresh = fixture.ready()
        fixture.studio.host.pairedControlShareID = UUID()
        try fixture.step(fresh)
        precondition(fixture.player.actions.isEmpty && fixture.reply?.grant == nil)
        fixture.leave()
    }

    private static func retainedMenuActions() {
        let fixture = Fixture()
        let start = fixture.menuItem(stopping: false)
        fixture.request()
        let grant = fixture.ready()
        fixture.choose(start)
        precondition(fixture.reply?.grant == grant, "A displayed Start stopped a newly active grant")
        let stop = fixture.menuItem(stopping: true)
        fixture.leave()
        fixture.choose(stop)
        fixture.request()
        precondition(fixture.reply?.status == .stopped && fixture.captures == 1, "A displayed Stop restarted slides after the iPad left")

        fixture.studio.host.pairedControlShareID = UUID()
        fixture.slides.displayChanged()
        let replies = fixture.studio.replies.count
        fixture.choose(start)
        fixture.choose(stop)
        precondition(fixture.studio.replies.count == replies, "A retained action affected the replacement share")
        let replacementStart = fixture.menuItem(stopping: false)
        fixture.request()
        let replacement = fixture.ready()
        fixture.choose(stop)
        precondition(fixture.reply?.grant == replacement && fixture.captures == 2)
        let currentStop = fixture.menuItem(stopping: true)
        fixture.studio.host.activeDisplayEpoch = UUID()
        fixture.studio.host.cursorDisplayEpoch = fixture.epoch
        fixture.slides.displayChanged()
        fixture.studio.link = nil
        fixture.studio.host.pairedSlidesAllowed = nil
        fixture.choose(currentStop)
        fixture.studio.link = true
        fixture.studio.host.pairedSlidesAllowed = true
        fixture.slides.displayChanged()
        fixture.choose(replacementStart)
        fixture.request()
        precondition(fixture.reply?.status == .stopped, "Stop must hold when the iPad reconnects to this share with a new epoch")
        fixture.leave()
    }

    private static func pickerDuringPairedWait() {
        let fixture = Fixture()
        fixture.supported = false
        fixture.request()
        precondition(fixture.slides.approvalButton.title.contains("Choose"))
        fixture.foregroundChanged()
        var presented = false
        fixture.presentPicker = { [unowned fixture] menu in
            presented = true
            let choice = menu.items[0]
            var received = false
            Task { @MainActor in
                fixture.request()
                fixture.supported = true
                fixture.request()
                received = true
            }
            fixture.wait("The queued iPad Retry must arrive during menu tracking.") { received }
            precondition(fixture.reply?.status == .awaitingMac && fixture.slides.validateMenuItem(choice))
            // A previously queued workspace retry can run inside native menu tracking.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            precondition(fixture.captures == 0 && fixture.slides.validateMenuItem(choice), "An iPad retry superseded the open picker")
            fixture.choose(choice)
            return true
        }
        fixture.slides.approvalButton.performClick(nil)
        precondition(presented, "The Mac sharing window must open the slideshow picker while the iPad waits")
        _ = fixture.ready()
        precondition(fixture.captures == 0 && fixture.player.selections == 1)
        fixture.leave()
    }

    private static func dismissPicker() {
        let fixture = Fixture()
        fixture.supported = false
        fixture.request()
        var dismissedItem: NSMenuItem?
        fixture.presentPicker = { [unowned fixture] menu in
            dismissedItem = menu.items[0]
            fixture.request()
            return false
        }
        fixture.slides.approvalButton.performClick(nil)
        guard let dismissedItem else { preconditionFailure("Missing local slideshow picker") }
        precondition(fixture.reply?.status.canRetry == true && !fixture.slides.validateMenuItem(dismissedItem))
        fixture.choose(dismissedItem)
        fixture.supported = true
        fixture.request()
        _ = fixture.ready()
        precondition(fixture.player.selections == 0 && fixture.captures == 1, "Dismissing the picker must allow a fresh iPad retry")
        fixture.leave()
    }

    private static func cancelOpenPicker(_ reason: Retirement) {
        let fixture = Fixture()
        fixture.supported = false
        fixture.request()
        let stop = fixture.menuItem(stopping: true)
        var presented = false
        fixture.presentPicker = { [unowned fixture] menu in
            presented = true
            let choice = menu.items[0]
            fixture.request()
            switch reason {
            case .stop: fixture.choose(stop)
            case .optOut: fixture.studio.host.pairedSlidesAllowed = false; fixture.slides.pairedAccessChanged()
            case .display:
                fixture.studio.host.activeDisplayEpoch = UUID()
                fixture.studio.host.cursorDisplayEpoch = fixture.epoch
                fixture.slides.displayChanged()
            default: preconditionFailure("Unexpected picker cancellation")
            }
            precondition(!fixture.slides.validateMenuItem(choice))
            fixture.choose(choice)
            return false
        }
        fixture.slides.approvalButton.performClick(nil)
        let cancelledStatus: SlideAccess = reason == .display ? .awaitingMac : .stopped
        precondition(presented && fixture.reply?.status == cancelledStatus)
        fixture.supported = true
        fixture.foregroundChanged()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        precondition(fixture.captures == 0 && fixture.player.selections == 0 && fixture.reply?.grant == nil)
        fixture.leave()
    }

    private enum Retirement: CaseIterable { case leave, stop, freeze, display, disconnect, permission, optOut, forget, replaceShare }

    private static func cancelPending(_ reason: Retirement) throws {
        let fixture = Fixture()
        fixture.holdCapture = true
        fixture.request()
        fixture.wait("Expected pending foreground authorization.") { fixture.pending != nil }
        switch reason {
        case .leave: fixture.leave()
        case .stop: fixture.slides.approvalButton.performClick(nil)
        case .freeze: fixture.studio.host.cursorDisplayEpoch = nil; fixture.slides.displayChanged()
        case .display:
            fixture.studio.host.activeDisplayEpoch = UUID()
            fixture.studio.host.cursorDisplayEpoch = fixture.epoch
            fixture.slides.displayChanged()
        case .disconnect: fixture.studio.link = nil; fixture.slides.displayChanged()
        case .permission: fixture.permitted = false
        case .optOut: fixture.studio.host.pairedSlidesAllowed = false; fixture.slides.pairedAccessChanged()
        case .forget: fixture.studio.host.pairedSlidesAllowed = nil; fixture.slides.pairedAccessChanged()
        case .replaceShare: fixture.studio.host.pairedControlShareID = UUID()
        }
        fixture.holdCapture = false
        fixture.pending!.resume()
        fixture.pending = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        fixture.foregroundChanged()
        precondition(fixture.reply?.grant == nil && fixture.captures == 1 && fixture.player.actions.isEmpty,
                     "A late permission reply restored control after \(reason).")
        fixture.leave()
    }
}
