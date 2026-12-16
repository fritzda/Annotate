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
            workspaceNotifications: events, choices: { _ in preconditionFailure("A paired request enumerated the local window picker.") })

        init() {
            studio.host.pairedControlShareID = UUID()
            studio.host.pairedSlidesAllowed = true
        }

        func request(epoch: UUID? = nil) { _ = slides.receive(LiveStudioCommand(kind: "studio.slideRequest", epoch: epoch ?? self.epoch)) }
        func leave() { _ = slides.receive(LiveStudioCommand(kind: "studio.slideLeave", epoch: epoch)) }
        func foregroundChanged() { events.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
        func step(_ grant: UUID, _ sequence: UInt64 = 1) throws {
            let bytes = try JSONEncoder().encode(SlideStep(grant: grant, sequence: sequence, direction: .next))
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
        try requestAndReturn()
        try localStopAndOptOut()
        try replaceShare()
        for reason in Retirement.allCases { try cancelPending(reason) }
        print("PASS paired foreground slide control, event-driven retry, fresh grants on return, local Stop, opt-out and cancelled consent")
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
