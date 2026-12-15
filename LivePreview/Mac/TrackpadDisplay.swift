import AppKit
import ApplicationServices

@MainActor
protocol TrackpadTarget: AnyObject {
    var name: String { get }
    var focused: Bool { get }
    func permits(_ action: TrackpadAction, at point: CGPoint) -> Bool
    func deliver(_ input: TrackpadInput, at point: CGPoint)
    func release()
}

extension TrackpadWindow: TrackpadTarget {
    func permits(_ action: TrackpadAction, at point: CGPoint) -> Bool { contains(point) }
}

/// Only the Mac's explicit display-wide grant may post to the WindowServer's session event stream.
@MainActor
final class TrackpadDisplay: TrackpadTarget {
    let name: String
    private let bounds: CGRect
    private var pointer = TrackpadDisplayPointer()
    private var appCommands: TrackpadWindow?
    private let hitTest: @MainActor (CGPoint) -> Bool
    private let warp: @MainActor (CGPoint) -> Void
    private let post: @MainActor (CGEvent) -> Void

    init(name: String, bounds: CGRect, hitTest: @escaping @MainActor (CGPoint) -> Bool = ordinaryHit,
         warp: @escaping @MainActor (CGPoint) -> Void = { CGWarpMouseCursorPosition($0) },
         post: @escaping @MainActor (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        self.name = name
        self.bounds = bounds
        self.hitTest = hitTest
        self.warp = warp
        self.post = post
    }

    var focused: Bool { NSApp.modalWindow == nil }

    static func allows(bundle: String?, own: String?) -> Bool {
        guard let bundle, bundle != own else { return false }
        return !["com.apple.systempreferences", "com.apple.loginwindow", "com.apple.SecurityAgent",
                 "com.apple.LocalAuthentication.UIAgent", "com.apple.AuthorizationUI", "com.apple.ScreenSaver.Engine"].contains(bundle)
    }

    func permits(_ action: TrackpadAction, at point: CGPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        if action == .move { return true }
        return hitTest(point)
    }

    private static func ordinaryHit(at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.10)
        var hit: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit,
              AXUIElementGetPid(hit, &pid) == .success, pid != getpid(),
              let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
              Self.allows(bundle: app.bundleIdentifier, own: Bundle.main.bundleIdentifier) else { return false }
        var subrole: CFTypeRef?, top: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(hit, kAXSubroleAttribute as CFString, &subrole)
        if subrole as? String == kAXSecureTextFieldSubrole { return false }
        // A document's system sheet can be owned by the otherwise permitted foreground process.
        _ = AXUIElementCopyAttributeValue(hit, kAXTopLevelUIElementAttribute as CFString, &top)
        let container: AXUIElement
        if let top, CFGetTypeID(top) == AXUIElementGetTypeID() { container = (top as! AXUIElement) }
        else { container = hit }
        var role: CFTypeRef?, topSubrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(container, kAXRoleAttribute as CFString, &role) == .success else { return false }
        _ = AXUIElementCopyAttributeValue(container, kAXSubroleAttribute as CFString, &topSubrole)
        return role as? String != kAXSheetRole && topSubrole as? String != kAXSystemDialogSubrole
    }

    func deliver(_ input: TrackpadInput, at point: CGPoint) {
        switch input.action {
        case .smartZoom, .rotateLeft, .rotateRight, .zoomIn, .zoomOut, .back, .forward:
            if appCommands?.focused != true { appCommands = TrackpadWindow.capture(in: bounds) }
            guard let target = appCommands, target.contains(point) else { return }
            target.deliver(input, at: point)
        case .hold: break
        case .cancel: release()
        default:
            // Quartz scroll records have no target window. The local display grant authorizes this exact global point.
            warp(point)
            if input.action == .move, !hitTest(point) { return }
            for event in pointer.events(input.action, at: point, dx: input.dx, dy: input.dy) { post(event) }
        }
    }

    func release() {
        let up = pointer.events(.cancel, at: .zero)
        if CGPreflightPostEventAccess(), let event = up.first { post(event) }
        appCommands = nil
    }
}

/// Form complete click pairs and remember the last authorized drag position for a single native release.
struct TrackpadDisplayPointer {
    private var lastDrag: CGPoint?
    private let source = CGEventSource(stateID: .privateState)

    mutating func events(_ action: TrackpadAction, at point: CGPoint, dx: Double = 0, dy: Double = 0) -> [CGEvent] {
        switch action {
        case .move: return mouse(.mouseMoved, at: point).map { [$0] } ?? []
        case .click, .secondary, .doubleClick:
            let right = action == .secondary
            var events = [CGEvent]()
            for count in 1...(action == .doubleClick ? 2 : 1) {
                guard let down = mouse(right ? .rightMouseDown : .leftMouseDown, at: point, count: count),
                      let up = mouse(right ? .rightMouseUp : .leftMouseUp, at: point, count: count) else { return [] }
                events.append(contentsOf: [down, up])
            }
            return events
        case .dragBegin:
            guard lastDrag == nil, let down = mouse(.leftMouseDown, at: point) else { return [] }
            lastDrag = point
            return [down]
        case .dragMove:
            guard lastDrag != nil, let move = mouse(.leftMouseDragged, at: point) else { return [] }
            lastDrag = point
            return [move]
        case .dragEnd, .cancel:
            guard let prior = lastDrag, let up = mouse(.leftMouseUp, at: action == .cancel ? prior : point) else { return [] }
            lastDrag = nil
            return [up]
        case .scroll:
            guard let wheel = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return [] }
            wheel.location = point
            wheel.flags = []
            return [wheel]
        default: return []
        }
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, count: Int = 1) -> CGEvent? {
        let button: CGMouseButton = type == .rightMouseDown || type == .rightMouseUp ? .right : .left
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return nil }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        return event
    }
}
