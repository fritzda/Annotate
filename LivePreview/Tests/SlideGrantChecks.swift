import AppKit

@MainActor final class LiveStudioMac {
    @MainActor final class Host {
        var activeDisplayEpoch: UUID? = UUID()
        var cursorDisplayEpoch: UUID?
        var activeScreen: NSScreen? { NSScreen.screens.first }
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
    private final class Player: SlideControllingWindow {
        var focused = true
        var actions = [SlideDirection]()
        func step(_ direction: SlideDirection) -> SlideAccess { actions.append(direction); return .ready }
    }

    static func main() throws {
        _ = NSApplication.shared
        precondition(!NSScreen.screens.isEmpty, "Run the slide grant fixture in a logged-in desktop session.")
        let studio = LiveStudioMac(), player = Player(), epoch = studio.host.activeDisplayEpoch!
        let badRequest = LiveStudioCommand(kind: "studio.slideRequest", epoch: epoch, flag: true, payload: Data([1]))
        let oversized = LiveStudioCommand(kind: "studio.slideStep", epoch: epoch, payload: Data(repeating: 1, count: 1024))
        for invalid in [badRequest, oversized] {
            let bytes = try JSONEncoder().encode(invalid)
            precondition(LiveStudioCommand.read(bytes, epoch: epoch) == nil, "Malformed slide envelope accepted")
        }
        var permitted = true, permissionRequests = 0, direct = true
        let feature = StudioMacSlides(studio: studio, directHost: { direct }, permitted: { permitted },
            requestPermission: { permissionRequests += 1 }, capture: { _ in player })
        func request() { _ = feature.receive(LiveStudioCommand(kind: "studio.slideRequest", epoch: epoch)) }
        func allowLocally() {
            let item = feature.menuItems()[0]
            NSApp.sendAction(item.action!, to: item.target, from: item)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        }
        func step(_ grant: UUID, _ sequence: UInt64, _ direction: SlideDirection, epoch: UUID) throws {
            let bytes = try JSONEncoder().encode(SlideStep(grant: grant, sequence: sequence, direction: direction))
            _ = feature.receive(LiveStudioCommand(kind: "studio.slideStep", epoch: epoch, payload: bytes))
        }
        request()
        precondition(studio.replies.last?.status == .awaitingMac && studio.replies.last?.grant == nil)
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
        precondition(studio.replies.last?.status == .focusChanged && player.actions.count == 2)
        player.focused = true
        allowLocally()
        precondition(studio.replies.last?.grant != grant && studio.replies.last?.grant != nil)
        let second = studio.replies.last!.grant!
        studio.host.cursorDisplayEpoch = nil
        feature.displayChanged()
        studio.host.cursorDisplayEpoch = epoch
        try step(second, 1, .next, epoch: epoch)
        precondition(player.actions.count == 2)
        allowLocally()
        let third = studio.replies.last!.grant!
        _ = feature.receive(LiveStudioCommand(kind: "studio.slideLeave", epoch: epoch))
        try step(third, 1, .next, epoch: epoch)
        precondition(player.actions.count == 2)
        print("PASS local Mac approval, permission feedback, distinct grants, live video, active focus, iPad exit and per-step delivery")
    }
}
