import UIKit

@MainActor final class LiveStudioPad {
    @MainActor final class Controller {
        let canvasColumn = UIStackView()
        var activeDisplayEpoch: UUID? = UUID()
        var cursorVideoStatus: String?
        private(set) var recoveries: [UUID] = []
        func recoverSlideInk(epoch: UUID) { recoveries.append(epoch) }
    }
    let controller = Controller()
    var ready = true, showsDesktop = true
    var hasSlideMarks = true
    private(set) var slideInkHeld = false
    func setSlideInkHeld(_ held: Bool) { slideInkHeld = held }
    var tool = LiveStudioTool.pen
    var sent = [LiveStudioCommand]()
    func send(_ kind: String, flag: Bool? = nil, stroke: LiveInkStroke? = nil, payload: Data? = nil) {
        sent.append(LiveStudioCommand(kind: "studio." + kind, epoch: controller.activeDisplayEpoch!, flag: flag, payload: payload))
    }
}

@main @MainActor enum SlidePadChecks {
    static func main() throws {
        try checkClearChoiceFence()
        try checkInkChoice()
        try checkPendingInk()
        try checkPairedRetry()
        let studio = LiveStudioPad(), slides = StudioPresentation(studio: studio)
        let toggle = slides.toolbarButtons()[0], epoch = studio.controller.activeDisplayEpoch!, grant = UUID()
        func approve(_ id: UUID? = nil) throws {
            let data = try JSONEncoder().encode(SlideAccessReply(status: .ready, grant: id ?? grant))
            precondition(slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: data)))
        }
        slides.refresh()
        precondition(view("studio.slideControls", in: studio.controller.canvasColumn) == nil)
        toggle.sendActions(for: .touchUpInside)
        slides.refresh()
        let arrows = view("studio.slideControls", in: studio.controller.canvasColumn)!
        let previous = view("studio.previousSlide", in: arrows) as! UIButton
        let next = view("studio.nextSlide", in: arrows) as! UIButton
        precondition(!next.isEnabled && studio.sent.map(\.kind) == ["studio.slideRequest"])
        let guidance = view("studio.slideGuidance", in: arrows) as! UILabel
        let guidanceRow = guidance.superview!
        for status in [SlideAccess.awaitingMac, .opening, .waitingForAudience, .unsupported, .automation, .windowMoved, .offscreen,
                      .activateWindow, .afterConsent, .nativeInactive, .nativeIdentity, .nativeQuery] {
            let bytes = try JSONEncoder().encode(SlideAccessReply(status: status, grant: nil))
            _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: bytes))
            precondition(!guidanceRow.isHidden && guidance.text == status.guidance && !next.isEnabled && !previous.isEnabled)
        }
        try approve()
        studio.tool = .marker
        slides.refresh()
        next.sendActions(for: .touchUpInside)
        try approve() // a duplicate grant acknowledgment must not reset the sequence
        previous.sendActions(for: .touchUpInside)
        let steps = studio.sent.compactMap { command in command.payload.flatMap(SlideStep.read) }
        precondition(studio.tool == .marker && steps.map(\.sequence) == [1, 2] && steps.map(\.direction) == [.next, .previous])
        precondition(!studio.slideInkHeld && steps.allSatisfy { $0.inkFence == nil })
        let paused = try JSONEncoder().encode(SlideAccessReply(status: .focusChanged, grant: nil))
        _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: paused))
        precondition(!previous.isEnabled && !next.isEnabled && guidance.text == SlideAccess.focusChanged.guidance)
        let resumable = try JSONEncoder().encode(SlideAccessReply(status: .waitingForAudience, grant: nil))
        _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: resumable))
        let beforeDisabledTap = studio.sent.count
        next.sendActions(for: .touchUpInside)
        precondition(!previous.isEnabled && !next.isEnabled && !guidanceRow.isHidden && guidance.text == SlideAccess.waitingForAudience.guidance)
        precondition(studio.sent.count == beforeDisabledTap)
        let resumed = UUID()
        try approve(resumed)
        previous.sendActions(for: .touchUpInside)
        let restored = studio.sent.last?.payload.flatMap(SlideStep.read)
        precondition(next.isEnabled && guidanceRow.isHidden && restored?.grant == resumed && restored?.sequence == 1)
        studio.controller.cursorVideoStatus = "Frozen"
        slides.refresh()
        precondition(arrows.superview != nil && !next.isEnabled)
        studio.controller.cursorVideoStatus = nil
        slides.refresh()
        precondition(!next.isEnabled && studio.sent.last?.kind == "studio.slideRequest")
        studio.ready = false
        slides.refresh()
        precondition(arrows.superview == nil && !next.isEnabled)
        studio.ready = true
        slides.refresh()
        try approve()
        toggle.sendActions(for: .touchUpInside)
        precondition(arrows.superview == nil && studio.sent.last?.kind == "studio.slideLeave" && studio.tool == .marker)
        print("PASS UIKit slide toggle, tool preservation, request and step sequencing, paired retry, and grant expiry")
    }

    private static func checkPendingInk() throws {
        let studio = LiveStudioPad(), slides = StudioPresentation(studio: studio)
        let epoch = studio.controller.activeDisplayEpoch!, grant = UUID()
        let maximal = try JSONEncoder().encode(SlideAccessReply(status: .controlsHidden, grant: grant, paired: true,
                                                                inkQuestion: .max, inkFence: true))
        precondition(maximal.count <= 160 && SlideAccessReply.read(maximal)?.inkQuestion == .max)
        slides.toolbarButtons()[0].sendActions(for: .touchUpInside)
        let capability = try JSONSerialization.data(withJSONObject: ["status": "ready", "grant": grant.uuidString, "inkFence": true])
        _ = slides.receive(.init(kind: "studio.slideStatus", epoch: epoch, payload: capability))
        let next = view("studio.nextSlide", in: studio.controller.canvasColumn) as! UIButton
        next.sendActions(for: .touchUpInside)
        guard studio.slideInkHeld else {
            print("FAIL: a Pencil stroke can begin on the changed slide before its position is confirmed")
            exit(1)
        }
        next.sendActions(for: .touchUpInside)
        func settle(_ number: UInt64, grant id: UUID, epoch scope: UUID) throws {
            let bytes = try JSONSerialization.data(withJSONObject: ["grant": id.uuidString, "sequence": number])
            _ = slides.receive(.init(kind: "studio.slideInkSettled", epoch: scope, payload: bytes))
        }
        try settle(2, grant: grant, epoch: epoch) // Rejected or rate-limited while the first arrow is still pending.
        try settle(1, grant: UUID(), epoch: epoch)
        try settle(1, grant: grant, epoch: UUID())
        precondition(studio.slideInkHeld)
        slides.toolbarButtons()[0].sendActions(for: .touchUpInside)
        precondition(studio.slideInkHeld, "Leaving Presentation mode cannot reopen ink ahead of a queued reset")
        try settle(1, grant: grant, epoch: epoch)
        precondition(!studio.slideInkHeld)
        slides.toolbarButtons()[0].sendActions(for: .touchUpInside)
        _ = slides.receive(.init(kind: "studio.slideStatus", epoch: epoch, payload: capability))
        next.sendActions(for: .touchUpInside)
        precondition(studio.slideInkHeld)
        let deadline = Date(timeIntervalSinceNow: 10)
        while studio.slideInkHeld && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04)) }
        precondition(!studio.slideInkHeld && studio.controller.recoveries == [epoch])
        print("PASS matched navigation settlement, rejected arrow, stale grant, leaving during confirmation and lost-receipt recovery")
    }

    private static func checkClearChoiceFence() throws {
        let studio = LiveStudioPad(), slides = StudioPresentation(studio: studio)
        let epoch = studio.controller.activeDisplayEpoch!, grant = UUID()
        let column = studio.controller.canvasColumn
        slides.toolbarButtons()[0].sendActions(for: .touchUpInside)
        func status(_ fields: [String: Any]) throws {
            var reply: [String: Any] = ["status": "ready", "grant": grant.uuidString]
            reply.merge(fields) { _, value in value }
            _ = slides.receive(.init(kind: "studio.slideStatus", epoch: epoch, payload: try JSONSerialization.data(withJSONObject: reply)))
        }
        func settle(_ sequence: Int, _ choiceID: String? = nil, grant scope: UUID = grant, epoch display: UUID = epoch) throws {
            var reply: [String: Any] = ["grant": scope.uuidString, "sequence": sequence]
            if let choiceID { reply["choiceID"] = choiceID }
            _ = slides.receive(.init(kind: "studio.slideInkSettled", epoch: display, payload: try JSONSerialization.data(withJSONObject: reply)))
        }
        try status(["inkFence": true])
        (view("studio.nextSlide", in: column) as! UIButton).sendActions(for: .touchUpInside)
        try settle(1)
        precondition(!studio.slideInkHeld)
        try status(["inkQuestion": 1, "choiceFence": true])
        let clear = view("studio.clearSlideMarks", in: column) as! UIButton
        clear.sendActions(for: .touchUpInside)
        guard studio.slideInkHeld else { print("FAIL: drawing reopened while a manual Clear was in flight"); exit(1) }
        let data = try JSONSerialization.jsonObject(with: studio.sent.last!.payload!) as! [String: Any]
        let choice = data["choiceID"] as! String
        try settle(1) // A duplicate of the original arrow's receipt cannot release its later Clear decision.
        try settle(1, UUID().uuidString)
        try settle(1, choice, grant: UUID())
        try settle(1, choice, epoch: UUID())
        precondition(studio.slideInkHeld)
        try settle(1, choice)
        precondition(!studio.slideInkHeld)
        (view("studio.nextSlide", in: column) as! UIButton).sendActions(for: .touchUpInside)
        try status(["inkQuestion": 2, "choiceFence": true])
        clear.sendActions(for: .touchUpInside)
        let overlapping = try JSONSerialization.jsonObject(with: studio.sent.last!.payload!) as! [String: Any]
        try settle(2)
        precondition(studio.slideInkHeld, "The arrow completed after the presenter tapped Clear.")
        try settle(2, overlapping["choiceID"] as? String)
        precondition(!studio.slideInkHeld)
        try status(["inkQuestion": 3, "choiceFence": true])
        (view("studio.keepSlideMarks", in: column) as! UIButton).sendActions(for: .touchUpInside)
        precondition(!studio.slideInkHeld)
        try status(["inkQuestion": 4])
        clear.sendActions(for: .touchUpInside)
        let legacy = try JSONSerialization.jsonObject(with: studio.sent.last!.payload!) as! [String: Any]
        precondition(!studio.slideInkHeld && legacy["choiceID"] == nil, "A previous host cannot acknowledge a Clear choice.")
        try status(["inkQuestion": 5, "choiceFence": true])
        clear.sendActions(for: .touchUpInside)
        let deadline = Date(timeIntervalSinceNow: 10)
        while studio.slideInkHeld && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04)) }
        precondition(!studio.slideInkHeld && studio.controller.recoveries == [epoch], "A lost Clear receipt must obtain a fresh display baseline.")
        print("PASS manual Clear, overlapping and stale receipts, compatible Keep, earlier hosts and lost-choice recovery")
    }

    private static func checkInkChoice() throws {
        let studio = LiveStudioPad(), slides = StudioPresentation(studio: studio)
        slides.toolbarButtons()[0].sendActions(for: .touchUpInside)
        let column = studio.controller.canvasColumn, epoch = studio.controller.activeDisplayEpoch!, grant = UUID()
        let bytes = try JSONSerialization.data(withJSONObject: ["status": "ready", "grant": grant.uuidString, "inkQuestion": 2])
        _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: bytes))
        guard let clear = view("studio.clearSlideMarks", in: column) as? UIButton,
              let keep = view("studio.keepSlideMarks", in: column) as? UIButton, clear.superview?.isHidden == false else {
            preconditionFailure("An unconfirmed slide change needs Clear and Keep choices outside the canvas.")
        }
        keep.sendActions(for: .touchUpInside)
        let decision = try JSONSerialization.jsonObject(with: studio.sent.last!.payload!) as! [String: Any]
        precondition(studio.sent.last?.kind == "studio.slideInkChoice" && decision["clear"] as? Bool == false &&
            decision["sequence"] as? Int == 2 && decision["grant"] as? String == grant.uuidString)
        let count = studio.sent.count
        clear.sendActions(for: .touchUpInside)
        precondition(clear.superview?.isHidden == true && studio.sent.count == count)
        _ = slides.receive(.init(kind: "studio.slideStatus", epoch: epoch, payload: bytes))
        precondition(clear.superview?.isHidden == true, "A repeated status reopened an answered question.")
        studio.hasSlideMarks = false
        let empty = try JSONEncoder().encode(SlideAccessReply(status: .boundary, grant: grant, inkQuestion: 3))
        _ = slides.receive(.init(kind: "studio.slideStatus", epoch: epoch, payload: empty))
        precondition(clear.superview?.isHidden == true, "An empty canvas should not ask what to do with its marks.")
        studio.hasSlideMarks = true
        _ = slides.receive(.init(kind: "studio.slideStatus", epoch: epoch, payload: empty))
        precondition(clear.superview?.isHidden == true, "A question from an empty slide could clear fresh ink.")
    }

    private static func checkPairedRetry() throws {
        let studio = LiveStudioPad(), slides = StudioPresentation(studio: studio)
        let toggle = slides.toolbarButtons()[0], epoch = studio.controller.activeDisplayEpoch!
        toggle.sendActions(for: .touchUpInside)
        func status(_ value: String, paired: Bool, epoch: UUID) throws {
            let bytes = try JSONSerialization.data(withJSONObject: ["status": value, "paired": paired])
            _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: bytes))
        }
        try status("unsupported", paired: true, epoch: epoch)
        guard let retry = view("studio.retrySlideControl", in: studio.controller.canvasColumn) as? UIButton, !retry.isHidden else {
            preconditionFailure("A paired iPad needs a retry action while waiting for a foreground show")
        }
        let count = studio.sent.count
        retry.sendActions(for: .touchUpInside)
        precondition(studio.sent.count == count + 1 && studio.sent.last?.kind == "studio.slideRequest" && studio.sent.last?.epoch == epoch)
        retry.sendActions(for: .touchUpInside) // A second tap while the Mac is opening is ignored.
        for (value, paired) in [("stopped", true), ("unsupported", false)] {
            try status(value, paired: paired, epoch: epoch)
            retry.sendActions(for: .touchUpInside)
        }
        precondition(studio.sent.count == count + 1)
        try status("automation", paired: true, epoch: UUID())
        retry.sendActions(for: .touchUpInside)
        precondition(studio.sent.count == count + 1, "A reply from a different display enabled retry")
        try status("automation", paired: true, epoch: epoch)
        studio.controller.activeDisplayEpoch = UUID()
        retry.sendActions(for: .touchUpInside)
        precondition(studio.sent.count == count + 1, "A stale retry sent a request for the next display")
        studio.controller.activeDisplayEpoch = epoch
        studio.controller.cursorVideoStatus = "Frozen"
        slides.refresh()
        retry.sendActions(for: .touchUpInside)
        precondition(studio.sent.count == count + 1)
    }

    private static func view(_ id: String, in parent: UIView) -> UIView? {
        if parent.accessibilityIdentifier == id { return parent }
        return parent.subviews.lazy.compactMap { view(id, in: $0) }.first
    }
}
