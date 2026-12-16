import AppKit

@MainActor final class LiveStudioMac {
    @MainActor final class Host {
        struct InkHold {
            let held: Bool
            let epoch: UUID
            let grant: UUID
            let sequence: UInt64
            let choiceID: UUID?
            let clears: Int
        }
        var activeDisplayEpoch: UUID? = UUID()
        var cursorDisplayEpoch: UUID?
        var pairedSlidesAllowed: Bool?
        var pairedControlShareID: UUID?
        var clearedEpochs: [UUID] = []
        var inkHolds: [InkHold] = []
        func clearInkForSlideChange(epoch: UUID) { clearedEpochs.append(epoch) }
        func setSlideInkHeld(_ held: Bool, epoch: UUID, grant: UUID, sequence: UInt64, choiceID: UUID? = nil) {
            inkHolds.append(InkHold(held: held, epoch: epoch, grant: grant, sequence: sequence, choiceID: choiceID, clears: clearedEpochs.count))
        }
        func requestControlAccessibility() {}
        var activeScreen: NSScreen? { nil }
        init() { cursorDisplayEpoch = activeDisplayEpoch }
    }
    let host = Host()
    var link: Bool? = true
    var replies = [SlideAccessReply]()
    func send(_ kind: String, flag: Bool? = nil, payload: Data? = nil) {
        precondition(kind == "slideStatus")
        replies.append(SlideAccessReply.read(payload!)!)
    }
}
@MainActor protocol LiveStudioMacFeature { init(studio: LiveStudioMac) }
@MainActor enum HostDisplayGrant {
    static func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@main @MainActor enum SlideGrantChecks {
    final class Player: SlideControllingWindow {
        var focused = true
        var offered = true
        var selections = 0
        var failure: SlideApprovalFailure?
        var waitForUser = false
        var windowOpen = true
        var originalDocument = true
        var resumeChecks = 0
        var actions = [SlideDirection]()
        var position: String?
        var earlyPositions: [String] = []
        var stepOutcome: SlideAccess = .ready
        var onStep: ((SlideDirection) -> Void)?
        var positionReads = 0
        var suspendNextPosition = false
        var suspendedPosition: CheckedContinuation<String?, Never>?
        func slidePosition() async -> String? {
            positionReads += 1
            if suspendNextPosition {
                suspendNextPosition = false
                return await withCheckedContinuation { suspendedPosition = $0 }
            }
            return earlyPositions.isEmpty ? position : earlyPositions.removeFirst()
        }
        var location: SlideWindowObservation?
        var stability = SlideWindowStability()
        var now = ContinuousClock.now
        func allowsForeground(_ pid: pid_t) -> Bool { focused }
        func availability(resuming: Bool) -> SlideAvailability {
            guard windowOpen else { return .ended(SlideApprovalFailure(.windowMoved, "Fixture window closed.")) }
            guard focused else { return .paused("Fixture switched apps.") }
            if let location {
                switch stability.check(location, resuming: resuming, now: now) {
                case .ready: break
                case let other: return other
                }
            }
            if resuming {
                resumeChecks += 1
                guard originalDocument else { return .ended(SlideApprovalFailure(.nativeIdentity, "Fixture deck replaced.")) }
            }
            return .ready
        }
        func step(_ direction: SlideDirection) -> SlideAccess {
            actions.append(direction)
            onStep?(direction)
            return stepOutcome
        }
    }

    static func main() throws {
        _ = NSApplication.shared
        try PairedSlideGrantChecks.run()
        var handoff = SlideActivationAttempt(initial: 10, host: 11, player: 12)
        precondition(handoff.mayAssist(frontmost: 10))
        precondition(handoff.takeFrontmostFallback(frontmost: 10))
        precondition(!handoff.takeFrontmostFallback(frontmost: 10))
        precondition(handoff.mayAssist(frontmost: 12))
        precondition(!handoff.mayAssist(frontmost: 99))
        precondition(!handoff.mayAssist(frontmost: 11))
        var intervened = SlideActivationAttempt(initial: 11, host: 11, player: 12)
        precondition(!intervened.mayAssist(frontmost: 99))
        precondition(!intervened.takeFrontmostFallback(frontmost: 11))
        let frame = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let title = "PowerPoint Slide Show – [Test deck]"
        var row: [String: Any] = [kCGWindowNumber as String: UInt32(41), kCGWindowName as String: title,
            kCGWindowOwnerPID as String: Int32(123), kCGWindowBounds as String: frame.dictionaryRepresentation]
        precondition(SlideWindowList.localPicker.number(pid: 123, frame: frame, title: title, in: [row]) == 41)
        precondition(SlideWindowList.onScreen.number(pid: 123, frame: frame, title: title, in: [row]) == nil)
        row[kCGWindowIsOnscreen as String] = true
        precondition(SlideWindowList.onScreen.number(pid: 123, frame: frame, title: title, in: [row]) == 41)
        precondition(SlideWindowList.onScreen.number(pid: 123, frame: frame, title: title, in: [row, row]) == nil)
        precondition(SlideWindowList.localPicker.number(pid: 123, frame: frame.offsetBy(dx: 2400, dy: 0), title: title, in: [row]) == nil)
        let binding = SlideWindowBinding(pid: 123, number: 41, display: frame, nativeTitle: title, matchesServerTitle: true)
        let transition = SlideWindowTransitionChecks(binding: binding, frame: frame, row: row, title: title)
        transition.run()
        let studio = LiveStudioMac(), player = Player(), epoch = studio.host.activeDisplayEpoch!
        let badRequest = LiveStudioCommand(kind: "studio.slideRequest", epoch: epoch, flag: true, payload: Data([1]))
        let oversized = LiveStudioCommand(kind: "studio.slideStep", epoch: epoch, payload: Data(repeating: 1, count: 1024))
        for invalid in [badRequest, oversized] {
            let bytes = try JSONEncoder().encode(invalid)
            precondition(LiveStudioCommand.read(bytes, epoch: epoch) == nil, "Malformed slide envelope accepted")
        }
        var permitted = true, permissionRequests = 0, direct = true
        var picker: NSMenu?
        let feature = StudioMacSlides(studio: studio, directHost: { direct }, permitted: { permitted },
            requestPermission: { permissionRequests += 1 }, capture: { _ in player }, displayBounds: { frame },
            workspaceNotifications: NotificationCenter(), choices: { _ in
                player.offered ? [SlideApprovalChoice(title: "PowerPoint · Test deck") { selection in
                    player.selections += 1
                    if let failure = player.failure { throw failure }
                    if player.waitForUser {
                        selection.report(.waitingForAudience)
                        try await Task.sleep(for: .milliseconds(150))
                        try selection.check()
                    }
                    return player
                }] : []
            }, presentChoices: { _, menu in picker = menu; return true })
        func request() { _ = feature.receive(LiveStudioCommand(kind: "studio.slideRequest", epoch: epoch)) }
        func allowLocally() {
            let item = feature.menuItems()[0]
            precondition(feature.validateMenuItem(item))
            NSApp.sendAction(item.action!, to: item.target, from: item)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        }
        func step(_ grant: UUID, _ sequence: UInt64, _ direction: SlideDirection, epoch: UUID) throws {
            let bytes = try JSONEncoder().encode(SlideStep(grant: grant, sequence: sequence, direction: direction))
            _ = feature.receive(LiveStudioCommand(kind: "studio.slideStep", epoch: epoch, payload: bytes))
        }
        precondition(feature.approvalButton.isHidden)
        request()
        precondition(studio.replies.last?.status == .awaitingMac && studio.replies.last?.grant == nil)
        precondition(!feature.approvalButton.isHidden && feature.approvalButton.isEnabled && player.selections == 0 && picker == nil)
        feature.approvalButton.performClick(nil)
        let choice = picker!.items.first!
        precondition(choice.title == "PowerPoint · Test deck" && studio.replies.last?.grant == nil)
        feature.displayChanged()
        NSApp.sendAction(choice.action!, to: choice.target, from: choice)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        precondition(player.selections == 0 && feature.approvalButton.isHidden)
        request()
        player.offered = false
        feature.approvalButton.performClick(nil)
        precondition(studio.replies.last?.status == .unsupported && studio.replies.last?.grant == nil)
        player.offered = true
        feature.approvalButton.performClick(nil)
        let selected = picker!.items.first!
        NSApp.sendAction(selected.action!, to: selected.target, from: selected)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        precondition(studio.replies.last?.status == .ready && player.selections == 1)
        let buttonGrant = studio.replies.last!.grant!
        try step(buttonGrant, 1, .next, epoch: epoch)
        precondition(player.actions == [.next])
        player.actions.removeAll()
        feature.approvalButton.performClick(nil)
        try step(buttonGrant, 2, .next, epoch: epoch)
        precondition(studio.replies.last?.status == .stopped && player.actions.isEmpty)
        // Command-Tab can return an off-display AX frame for one read while WindowServer still
        // identifies the very same on-screen window. No arrow may travel on the withdrawn grant.
        player.location = transition.sample(frame)
        allowLocally()
        let beforeTransition = studio.replies.last!.grant!
        player.location = transition.sample(frame.offsetBy(dx: 2100, dy: 0))
        try step(beforeTransition, 1, .next, epoch: epoch)
        precondition(studio.replies.last?.status == .waitingForAudience && player.actions.isEmpty)
        player.location = transition.sample(frame)
        request()
        precondition(studio.replies.last?.grant == nil, "A single good frame cannot prove a finished Spaces transition.")
        player.now += .milliseconds(450)
        request()
        let afterTransition = studio.replies.last!.grant!
        precondition(afterTransition != beforeTransition)
        try step(beforeTransition, 2, .next, epoch: epoch)
        precondition(player.actions.isEmpty)
        try step(afterTransition, 1, .next, epoch: epoch)
        precondition(player.actions == [.next])
        player.actions.removeAll()
        var newAudience = row
        newAudience[kCGWindowNumber as String] = UInt32(88)
        player.location = binding.observation(axFrame: frame, axTitle: title, rows: [newAudience])
        request()
        precondition(studio.replies.last?.status == .waitingForAudience)
        for _ in 0..<6 {
            player.now += .milliseconds(450)
            request()
        }
        precondition(studio.replies.last?.status == .windowMoved && feature.approvalButton.toolTip?.contains("start Slide Show again") == true)
        player.location = transition.sample(frame)
        request()
        try step(afterTransition, 2, .next, epoch: epoch)
        precondition(studio.replies.last?.grant == nil && player.actions.isEmpty)
        player.location = nil
        player.resumeChecks = 0
        for reason in [SlideAccess.windowMoved, .offscreen, .activateWindow, .afterConsent, .nativeInactive, .nativeIdentity, .nativeQuery] {
            player.failure = SlideApprovalFailure(reason, "Local stage marker.")
            feature.approvalButton.performClick(nil)
            let pick = picker!.items.first!
            NSApp.sendAction(pick.action!, to: pick.target, from: pick)
            let deadline = Date(timeIntervalSinceNow: 2)
            while studio.replies.last?.status == .opening && deadline > Date() {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            request()
            guard let reply = studio.replies.last else { preconditionFailure("Missing status") }
            let wire = try JSONEncoder().encode(reply)
            precondition(reply.status == reason && reply.grant == nil && feature.approvalButton.toolTip?.contains("Local stage marker.") == true)
            precondition(!String(decoding: wire, as: UTF8.self).contains("Local stage marker."))
        }
        player.failure = nil
        player.waitForUser = true
        feature.approvalButton.performClick(nil)
        let pending = picker!.items.first!
        NSApp.sendAction(pending.action!, to: pending.target, from: pending)
        let waitingDeadline = Date(timeIntervalSinceNow: 2)
        while studio.replies.last?.status == .opening && Date() < waitingDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
        }
        precondition(studio.replies.last?.status == .waitingForAudience && studio.replies.last?.grant == nil)
        _ = feature.receive(LiveStudioCommand(kind: "studio.slideLeave", epoch: epoch))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        precondition(studio.replies.last?.status == .awaitingMac && studio.replies.last?.grant == nil)
        request()
        player.waitForUser = false
        try step(UUID(), 1, .next, epoch: epoch)
        precondition(player.actions.isEmpty && permissionRequests == 0)
        direct = false
        request()
        precondition(studio.replies.last?.status == .directHost)
        direct = true; permitted = false
        allowLocally()
        precondition(studio.replies.last?.status == .accessibility && permissionRequests == 1)
        permitted = true
        allowLocally()
        let grant = studio.replies.last!.grant!
        request()
        precondition(studio.replies.last?.grant == grant)
        try step(grant, 1, .next, epoch: UUID())
        try step(grant, 1, .next, epoch: epoch)
        try step(grant, 1, .next, epoch: epoch)
        try step(grant, 2, .previous, epoch: epoch)
        precondition(player.actions == [.next, .previous])
        player.focused = false
        try step(grant, 3, .next, epoch: epoch)
        precondition(studio.replies.dropLast().last?.status == .focusChanged && studio.replies.dropLast().last?.grant == nil)
        precondition(studio.replies.last?.status == .waitingForAudience && studio.replies.last?.grant == nil && player.actions.count == 2)
        let stop = feature.menuItems()[0]
        precondition(feature.validateMenuItem(stop) && stop.title == "Stop iPad Slide Control" && feature.approvalButton.title.contains("Stop"))
        try step(grant, 4, .next, epoch: epoch)
        let repliesWhileAway = studio.replies.count
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.55))
        precondition(studio.replies.count == repliesWhileAway && player.resumeChecks == 0)
        player.focused = true
        let returnDeadline = Date(timeIntervalSinceNow: 3)
        while studio.replies.last?.grant == nil && Date() < returnDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        let second = studio.replies.last!.grant!
        precondition(studio.replies.last?.status == .ready && second != grant && player.resumeChecks == 1)
        try step(grant, 5, .next, epoch: epoch)
        precondition(player.actions.count == 2)
        try step(second, 1, .previous, epoch: epoch)
        try step(second, 1, .previous, epoch: epoch)
        precondition(player.actions == [.next, .previous, .previous])
        player.focused = false
        request()
        player.originalDocument = false
        player.focused = true
        request()
        precondition(studio.replies.last?.status == .nativeIdentity && studio.replies.last?.grant == nil)
        precondition(studio.replies.dropLast().last?.status == .stopped, "Previously released iPads must see a terminal revocation.")
        player.originalDocument = true
        request()
        precondition(studio.replies.last?.grant == nil)
        allowLocally()
        let beforeStop = studio.replies.last!.grant!
        player.focused = false
        request()
        feature.approvalButton.performClick(nil)
        player.focused = true
        request()
        try step(beforeStop, 1, .next, epoch: epoch)
        precondition(studio.replies.last?.status == .stopped && player.actions.count == 3)
        allowLocally()
        player.focused = false
        request()
        player.windowOpen = false
        request()
        precondition(studio.replies.last?.status == .windowMoved && studio.replies.last?.grant == nil)
        player.windowOpen = true
        player.focused = true
        request()
        precondition(studio.replies.last?.grant == nil)
        allowLocally()
        let beforeFreeze = studio.replies.last!.grant!
        player.focused = false
        request()
        studio.host.cursorDisplayEpoch = nil
        feature.displayChanged()
        studio.host.cursorDisplayEpoch = epoch
        player.focused = true
        request()
        try step(beforeFreeze, 1, .next, epoch: epoch)
        precondition(studio.replies.last?.grant == nil && player.actions.count == 3)
        allowLocally()
        let third = studio.replies.last!.grant!
        player.focused = false
        request()
        _ = feature.receive(LiveStudioCommand(kind: "studio.slideLeave", epoch: epoch))
        player.focused = true
        request()
        try step(third, 1, .next, epoch: epoch)
        precondition(studio.replies.last?.grant == nil && player.actions.count == 3)
        allowLocally()
        player.focused = false
        request()
        studio.link = nil
        let disconnectDeadline = Date(timeIntervalSinceNow: 3)
        while studio.replies.last?.status != .resumeVideo && Date() < disconnectDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        precondition(studio.replies.last?.status == .resumeVideo)
        studio.link = true
        player.focused = true
        request()
        precondition(studio.replies.last?.grant == nil)
        print("PASS local chooser, native handoff, transient AX/WindowServer geometry and titles, fresh grant after return, closed/moved/replaced windows, stale steps, Stop and freeze")
    }
}
