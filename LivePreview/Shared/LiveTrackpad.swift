import CoreGraphics
import Foundation

enum TrackpadAction: String, Codable {
    case move, click, doubleClick, secondary, dragBegin, dragMove, hold, dragEnd, cancel
    case scroll, zoomIn, zoomOut, smartZoom, rotateLeft, rotateRight, back, forward
}

/// The peer supplies a gesture and display-local position. The Mac alone chooses an app and window.
struct TrackpadInput: Codable, Equatable {
    let grant: UUID
    let gesture: UUID
    let sequence: UInt64
    let action: TrackpadAction
    let u: Double
    let v: Double
    var dx: Double = 0
    var dy: Double = 0

    static func read(_ payload: Data) -> Self? {
        guard payload.count <= 512, let input = try? JSONDecoder().decode(Self.self, from: payload),
              input.sequence > 0, (0...1).contains(input.u), (0...1).contains(input.v),
              (-240...240).contains(input.dx), (-240...240).contains(input.dy),
              input.action == .scroll || (input.dx == 0 && input.dy == 0) else { return nil }
        return input
    }

    static func point(_ u: Double, _ v: Double, in bounds: CGRect) -> CGPoint? {
        guard (0...1).contains(u), (0...1).contains(v), bounds.width >= 1, bounds.height >= 1,
              bounds.minX.isFinite, bounds.minY.isFinite, bounds.maxX.isFinite, bounds.maxY.isFinite else { return nil }
        return CGPoint(x: min(bounds.maxX - 1, bounds.minX + u * bounds.width),
                       y: min(bounds.maxY - 1, bounds.minY + v * bounds.height))
    }
}

extension TrackpadInput {
    init?(action: TrackpadAction, at point: CGPoint, in bounds: CGRect, grant: UUID, gesture: UUID,
          sequence: UInt64, dx: Double, dy: Double) {
        guard bounds.width > 0, bounds.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        self.init(grant: grant, gesture: gesture, sequence: sequence, action: action,
                  u: max(0, min(1, (point.x - bounds.minX) / bounds.width)),
                  v: max(0, min(1, (point.y - bounds.minY) / bounds.height)), dx: dx, dy: dy)
    }
}

struct TrackpadGrant: Codable {
    let id: UUID
    let app: String
}

/// A denial can explain the next local action without granting input or accepting remote text.
enum TrackpadAccessStatus: String, Codable {
    case off, requesting, awaitingApproval, accessibility, directHost, declined, disabled, resumeVideo
    static let reviewMenuTitle = "Review iPad Cursor Request…"

    var guidance: String {
        switch self {
        case .off: "Tap Mac cursor to request control."
        case .requesting: "Requesting cursor control…"
        case .awaitingApproval: "In the Mac menu bar, open Annotate Live and choose “\(Self.reviewMenuTitle)” or “Show Annotate Live”."
        case .accessibility: "Allow Annotate Live in your Mac’s Accessibility settings. If needed, tap Mac cursor again."
        case .directHost: "Open the directly distributed Annotate Live host on your Mac to use the cursor"
        case .resumeVideo: "Resume live video to control the Mac cursor"
        case .declined: "Cursor stays off. You can enable it in Annotate Live on your Mac."
        case .disabled: "Turn on Allow cursor for this iPad in Annotate Live on your Mac, then tap Mac cursor."
        }
    }
}

/// Authorization, ordering and the button lease are independent of system event delivery.
struct TrackpadSession {
    private(set) var grant: UUID?
    private var epoch: UUID?
    private var sequence: UInt64 = 0
    var dragging: Bool { drag != nil }
    private var drag: UUID?
    private var dragDeadline: Double = 0
    private var rateStart: Double = -.infinity
    private var received = 0

    mutating func arm(_ id: UUID, epoch: UUID) {
        self = Self()
        grant = id
        self.epoch = epoch
    }

    /// Returns whether the target adapter must release a button.
    @discardableResult mutating func disarm() -> Bool {
        let release = drag != nil
        self = Self()
        return release
    }

    func dragExpired(at now: Double) -> Bool { drag != nil && now >= dragDeadline }

    mutating func accept(_ input: TrackpadInput, epoch: UUID, now: Double) -> Bool {
        guard grant == input.grant, self.epoch == epoch, input.sequence > sequence, !dragExpired(at: now) else { return false }
        sequence = input.sequence
        if now - rateStart >= 1 { rateStart = now; received = 0 }
        received += 1
        guard received <= 120 || input.action == .dragEnd || input.action == .cancel else { return false }
        switch input.action {
        case .dragBegin:
            guard drag == nil else { return false }
            drag = input.gesture
            dragDeadline = now + 0.5
        case .dragMove, .hold:
            guard drag == input.gesture else { return false }
            dragDeadline = now + 0.5
        case .dragEnd, .cancel:
            guard drag == input.gesture else { return false }
            drag = nil
        default:
            guard drag == nil else { return false }
        }
        return true
    }
}

/// Once a two-finger chord has chosen an action, jitter in its other axes cannot start another.
struct TrackpadPair {
    enum Output: Equatable {
        case scroll(Double, Double)
        case action(TrackpadAction)
    }
    private enum Mode { case scroll, pinch, rotate }
    private let center: CGPoint
    private var lastCenter: CGPoint
    private var referenceSpan: Double
    private let angle: Double
    private var mode: Mode?
    private var didRotate = false
    private(set) var moved = false

    static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    init(_ a: CGPoint, _ b: CGPoint) {
        center = Self.midpoint(a, b)
        lastCenter = center
        referenceSpan = max(1, hypot(b.x - a.x, b.y - a.y))
        angle = atan2(b.y - a.y, b.x - a.x)
    }

    mutating func update(_ a: CGPoint, _ b: CGPoint, rotation: Bool) -> Output? {
        let here = Self.midpoint(a, b)
        let span = max(1, hypot(b.x - a.x, b.y - a.y))
        let difference = atan2(b.y - a.y, b.x - a.x) - angle
        let turn = atan2(sin(difference), cos(difference))
        let travel = hypot(here.x - center.x, here.y - center.y)
        let scale = log(span / referenceSpan)
        if mode == nil {
            let scroll = travel / 7, pinch = abs(scale) / 0.14, twist = abs(turn) / 0.28
            moved = moved || max(scroll, pinch, twist) >= 1
            if scroll >= 1, scroll >= pinch, scroll >= twist { mode = .scroll }
            else if pinch >= 1, pinch >= twist { mode = .pinch }
            else if rotation, twist >= 1 { mode = .rotate }
        }
        switch mode {
        case .scroll:
            // Quantize total travel so slow motion accumulates and a stationary half-pixel never oscillates.
            let snapped = CGPoint(x: center.x + (here.x - center.x).rounded(),
                                  y: center.y + (here.y - center.y).rounded())
            let dx = snapped.x - lastCenter.x, dy = snapped.y - lastCenter.y
            lastCenter = snapped
            guard dx != 0 || dy != 0 else { return nil }
            return .scroll(max(-240, min(240, dx)), max(-240, min(240, dy)))
        case .pinch where abs(scale) >= log(1.18):
            referenceSpan = span
            return .action(scale > 0 ? .zoomIn : .zoomOut)
        case .rotate where !didRotate && abs(turn) >= .pi / 4:
            didRotate = true
            return .action(turn > 0 ? .rotateRight : .rotateLeft)
        default: return nil
        }
    }
}

/// With Smart Zoom enabled, a two-finger double tap must never open a context menu first.
struct TrackpadTaps {
    struct Result: Equatable {
        let action: TrackpadAction
        let point: CGPoint
    }

    private var pending: (fingers: Int, point: CGPoint, time: Double)?
    var waiting: Bool { pending != nil }

    mutating func tap(_ fingers: Int, _ point: CGPoint, at now: Double, secondary: Bool, smart: Bool) -> [Result] {
        guard fingers == 1 || fingers == 2 && (secondary || smart) else { return [] }
        if let first = pending, first.fingers == fingers, now - first.time <= 0.30,
           hypot(first.point.x - point.x, first.point.y - point.y) <= 28 {
            pending = nil
            return [Result(action: fingers == 1 ? .doubleClick : .smartZoom, point: point)]
        }
        var results = finish(secondary: secondary).map { [$0] } ?? []
        if fingers == 2 && !smart {
            results.append(Result(action: .secondary, point: point))
        } else {
            pending = (fingers, point, now)
        }
        return results
    }

    mutating func finish(secondary: Bool) -> Result? {
        guard let tap = pending else { return nil }
        pending = nil
        if tap.fingers == 1 { return Result(action: .click, point: tap.point) }
        return secondary ? Result(action: .secondary, point: tap.point) : nil
    }
}
