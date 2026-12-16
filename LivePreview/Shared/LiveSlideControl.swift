import Foundation

enum SlideDirection: String, Codable { case previous, next }

/// The Mac supplies the grant. The peer can choose one step, never an app, key code or window.
struct SlideStep: Codable, Equatable {
    let grant: UUID
    let sequence: UInt64
    let direction: SlideDirection
    var inkFence: Bool?

    static func read(_ payload: Data) -> Self? {
        guard payload.count <= 160, let step = try? JSONDecoder().decode(Self.self, from: payload),
              step.sequence > 0 else { return nil }
        return step
    }
}

struct SlideSession {
    private(set) var grant: UUID?
    private var epoch: UUID?
    private(set) var sequence: UInt64 = 0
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

    var canRetry: Bool {
        switch self {
        case .unsupported, .focusChanged, .accessibility, .automation, .uncertain, .windowMoved,
             .offscreen, .activateWindow, .afterConsent, .nativeInactive, .nativeIdentity, .nativeQuery: true
        default: false
        }
    }

    func guidance(forPaired paired: Bool) -> String {
        guard paired else { return guidance }
        return switch self {
        case .awaitingMac: "Start your slideshow on the shared Mac display."
        case .opening: "Checking the frontmost slideshow. Check the Mac for a permission request."
        case .unsupported: "Play a PowerPoint, Keynote or Google Slides show on the shared Mac display, then tap Retry."
        case .stopped: "Slide control is stopped on the Mac. Use its sharing controls to allow it again."
        case .accessibility: "Allow Annotate Live in Mac Privacy & Security → Accessibility. Return to the slideshow and tap Retry."
        case .automation: "Allow Annotate Live to control your presentation app in Mac Privacy & Security → Automation. Return to the show and tap Retry."
        case .afterConsent, .offscreen, .activateWindow, .focusChanged: "Bring the audience slideshow to the front on the shared Mac display, then tap Retry."
        case .nativeInactive, .nativeIdentity, .windowMoved: "Play the audience slideshow you want on the shared Mac display, then tap Retry."
        case .nativeQuery: "Close any dialog in the presentation app, return to the running slideshow, then tap Retry."
        case .uncertain: "The presentation app could not confirm the last step. Check the current slide before tapping Retry."
        case .resumeVideo: "Resume live video to control slides."
        default: guidance
        }
    }

    var guidance: String {
        switch self {
        case .awaitingMac: "In the Mac sharing window, click Allow iPad Slide Control and choose your slideshow."
        case .opening: "Opening the chosen slideshow. Check the Mac for a permission request."
        case .waitingForAudience: "Bring the approved slideshow forward on the Mac. The arrows will turn on automatically."
        case .ready: "Slide control is on"
        case .stopped: "Slide control stopped. Choose a slideshow in the Mac sharing window to resume."
        case .focusChanged: "Return to the slideshow on the shared display and allow slide control again on the Mac."
        case .unsupported: "Start a Keynote, PowerPoint or Google Slides slideshow on the shared display, then allow slide control again."
        case .windowMoved: "Choose the playing slideshow again on the shared display. If the editor is open, start Slide Show first."
        case .offscreen: "Switch the shared Mac display to the Space containing the slideshow, then approve the audience window."
        case .activateWindow: "Bring the audience slideshow to the front on the shared display, then approve it from Annotate Live’s menu bar icon."
        case .afterConsent: "Return to the audience slideshow after the Automation prompt and approve it from Annotate Live’s menu bar icon."
        case .nativeInactive: "Start Slide Show again on the shared display, then choose its audience window in Annotate Live."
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
    var paired: Bool?
    var inkQuestion: UInt64?
    var inkFence: Bool?
    var choiceFence: Bool?

    static func read(_ bytes: Data) -> Self? {
        guard bytes.count <= 160, let reply = try? JSONDecoder().decode(Self.self, from: bytes),
              (reply.grant != nil) == reply.status.keepsGrant,
              reply.inkQuestion == nil || (reply.status.keepsGrant && reply.inkQuestion != 0) else { return nil }
        return reply
    }
}

struct SlideInkSettlement: Codable, Hashable {
    let grant: UUID
    let sequence: UInt64
    /// Distinguishes a subsequent Clear decision from the arrow that raised the question.
    var choiceID: UUID?

    static func read(_ bytes: Data) -> Self? {
        guard bytes.count <= 160, let value = try? JSONDecoder().decode(Self.self, from: bytes), value.sequence > 0 else { return nil }
        return value
    }
}

/// The answer applies only to the unobservable step for which the Mac offered a choice.
struct SlideInkChoice: Codable {
    let grant: UUID
    let sequence: UInt64
    let clear: Bool
    var choiceID: UUID?

    static func read(_ bytes: Data) -> Self? {
        guard bytes.count <= 160, let value = try? JSONDecoder().decode(Self.self, from: bytes), value.sequence > 0 else { return nil }
        return value
    }
}
