import UIKit

@MainActor final class LiveStudioPad {
    @MainActor final class Controller {
        var activeDisplayEpoch: UUID? = UUID()
        var cursorVideoStatus: String?
    }
    let controller = Controller()
    let surface = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
    var toolbarEdge = LiveToolbarEdge.left
    var ready = true, showsDesktop = true
    var tool = LiveStudioTool.pen
    var sent = [LiveStudioCommand]()
    func send(_ kind: String, flag: Bool? = nil, stroke: LiveInkStroke? = nil, payload: Data? = nil) {
        sent.append(LiveStudioCommand(kind: "studio." + kind, epoch: controller.activeDisplayEpoch!, flag: flag, payload: payload))
    }
}

@main @MainActor enum SlidePadChecks {
    static func main() throws {
        let studio = LiveStudioPad(), slides = StudioPresentation(studio: studio)
        let toggle = slides.toolbarButtons()[0], epoch = studio.controller.activeDisplayEpoch!, grant = UUID()
        let arrows = studio.surface.subviews.compactMap { $0 as? UIStackView }.first!
        let previous = arrows.arrangedSubviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Previous slide" }!
        let next = arrows.arrangedSubviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Next slide" }!
        func approve(_ id: UUID? = nil) throws {
            let data = try JSONEncoder().encode(SlideAccessReply(status: .ready, grant: id ?? grant))
            precondition(slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: data)))
        }
        slides.refresh()
        precondition(arrows.isHidden)
        toggle.sendActions(for: .touchUpInside)
        slides.refresh()
        precondition(!arrows.isHidden && !next.isEnabled && studio.sent.map(\.kind) == ["studio.slideRequest"])
        let guidance = arrows.arrangedSubviews.compactMap { $0 as? UILabel }.first!
        for status in [SlideAccess.awaitingMac, .opening, .waitingForAudience, .unsupported, .automation, .windowMoved, .offscreen,
                      .activateWindow, .afterConsent, .nativeInactive, .nativeIdentity, .nativeQuery] {
            let bytes = try JSONEncoder().encode(SlideAccessReply(status: status, grant: nil))
            _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: bytes))
            precondition(!guidance.isHidden && guidance.text == status.guidance && !next.isEnabled && !previous.isEnabled)
        }
        for edge in LiveToolbarEdge.allCases {
            studio.toolbarEdge = edge
            slides.refresh()
            studio.surface.layoutIfNeeded()
            for button in [previous, next] {
                let rect = button.convert(button.bounds, to: studio.surface)
                precondition(rect.width >= 44 && rect.height >= 44 && studio.surface.bounds.contains(rect))
            }
        }
        try approve()
        studio.tool = .marker
        slides.refresh()
        next.sendActions(for: .touchUpInside)
        try approve() // a duplicate grant acknowledgment must not reset the sequence
        previous.sendActions(for: .touchUpInside)
        let steps = studio.sent.compactMap { command in command.payload.flatMap(SlideStep.read) }
        precondition(studio.tool == .marker && steps.map(\.sequence) == [1, 2] && steps.map(\.direction) == [.next, .previous])
        let paused = try JSONEncoder().encode(SlideAccessReply(status: .focusChanged, grant: nil))
        _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: paused))
        precondition(!previous.isEnabled && !next.isEnabled && guidance.text == SlideAccess.focusChanged.guidance)
        let resumable = try JSONEncoder().encode(SlideAccessReply(status: .waitingForAudience, grant: nil))
        _ = slides.receive(LiveStudioCommand(kind: "studio.slideStatus", epoch: epoch, payload: resumable))
        let beforeDisabledTap = studio.sent.count
        next.sendActions(for: .touchUpInside)
        precondition(!previous.isEnabled && !next.isEnabled && !guidance.isHidden && guidance.text == SlideAccess.waitingForAudience.guidance)
        precondition(studio.sent.count == beforeDisabledTap)
        let resumed = UUID()
        try approve(resumed)
        previous.sendActions(for: .touchUpInside)
        let restored = studio.sent.last?.payload.flatMap(SlideStep.read)
        precondition(next.isEnabled && guidance.isHidden && restored?.grant == resumed && restored?.sequence == 1)
        studio.controller.cursorVideoStatus = "Frozen"
        slides.refresh()
        precondition(!arrows.isHidden && !next.isEnabled)
        studio.controller.cursorVideoStatus = nil
        slides.refresh()
        precondition(!next.isEnabled && studio.sent.last?.kind == "studio.slideRequest")
        try approve()
        toggle.sendActions(for: .touchUpInside)
        precondition(arrows.isHidden && studio.sent.last?.kind == "studio.slideLeave" && studio.tool == .marker)
        print("PASS UIKit presentation toggle preserves the selected drawing tool, stages approval once, exposes two 44 pt buttons on all four rail edges and retires frozen grants")
    }
}
