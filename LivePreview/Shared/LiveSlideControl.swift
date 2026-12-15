import Foundation

enum SlideDirection: String, Codable { case previous, next }

/// The Mac supplies the grant. The peer can choose one step, never an app, key code or window.
struct SlideStep: Codable, Equatable {
    let grant: UUID
    let sequence: UInt64
    let direction: SlideDirection

    static func read(_ payload: Data) -> Self? {
        guard payload.count <= 160, let step = try? JSONDecoder().decode(Self.self, from: payload),
              step.sequence > 0 else { return nil }
        return step
    }
}

struct SlideSession {
    private(set) var grant: UUID?
    private var epoch: UUID?
    private var sequence: UInt64 = 0
    private var rateStart = -Double.infinity
    private var count = 0

    mutating func arm(_ grant: UUID, epoch: UUID) {
        self = Self()
        self.grant = grant
        self.epoch = epoch
    }

    mutating func disarm() { self = Self() }

    mutating func accept(_ step: SlideStep, epoch: UUID, now: Double) -> Bool {
        guard self.epoch == epoch, grant == step.grant, sequence < step.sequence else { return false }
        sequence = step.sequence // Consume the intent before dispatch. A rejected/replayed step is never retried.
        if now - rateStart >= 1 { rateStart = now; count = 0 }
        guard count < 8 else { return false }
        count += 1
        return true
    }
}

enum SlideAccess: String, Codable {
    case awaitingMac, opening, ready, stopped, focusChanged, unsupported, accessibility, automation, uncertain, directHost, resumeVideo, controlsHidden, boundary
    case waitingForAudience, windowMoved, offscreen, activateWindow, afterConsent, nativeInactive, nativeIdentity, nativeQuery

    var keepsGrant: Bool { self == .ready || self == .controlsHidden || self == .boundary }

    var guidance: String {
        switch self {
        case .awaitingMac: "In the Mac sharing window, click Allow iPad Slide Control and choose your slideshow."
        case .opening: "Opening the chosen slideshow. Check the Mac for a permission request."
        case .waitingForAudience: "Use Command-Tab on the Mac to bring the chosen slideshow forward. The arrows will turn on automatically."
        case .ready: "Slide control is on"
        case .stopped: "Slide control stopped. Choose a slideshow in the Mac sharing window to resume."
        case .focusChanged: "Return to the slideshow on the shared display and allow slide control again on the Mac."
        case .unsupported: "Start a Keynote, PowerPoint or Google Slides slideshow on the shared display, then allow slide control again."
        case .windowMoved: "The chosen slideshow closed or moved. Choose its audience window again on the shared display."
        case .offscreen: "Switch the shared Mac display to the Space containing the slideshow, then approve the audience window."
        case .activateWindow: "Bring the audience slideshow to the front on the shared display, then approve it from Annotate Live’s menu bar icon."
        case .afterConsent: "Return to the audience slideshow after the Automation prompt and approve it from Annotate Live’s menu bar icon."
        case .nativeInactive: "The presentation app reports that the slideshow is inactive. Resume playback and choose its audience window."
        case .nativeIdentity: "The presentation app is playing a different deck. Choose the matching audience window again."
        case .nativeQuery: "The presentation app could not identify its running show. Close any dialog, resume playback, and choose the slideshow again."
        case .accessibility: "Allow Annotate Live in Mac Accessibility settings, return to the slideshow and allow slide control again."
        case .automation: "Allow Annotate Live to control the presentation app in Mac Privacy & Security → Automation, then approve the slideshow again."
        case .uncertain: "The presentation app did not confirm delivery. Check the slide on the Mac before allowing control again."
        case .directHost: "Open the directly distributed Annotate Live host on the Mac to use slide control."
        case .resumeVideo: "Resume live video and allow slide control again on the Mac."
        case .controlsHidden: "Open the regular Google slideshow or reveal its controls at the lower left, then try again."
        case .boundary: "This slideshow control is unavailable on the current slide."
        }
    }
}

struct SlideAccessReply: Codable {
    let status: SlideAccess
    var grant: UUID?

    static func read(_ bytes: Data) -> Self? {
        guard bytes.count <= 128, let reply = try? JSONDecoder().decode(Self.self, from: bytes),
              (reply.grant != nil) == reply.status.keepsGrant else { return nil }
        return reply
    }
}
