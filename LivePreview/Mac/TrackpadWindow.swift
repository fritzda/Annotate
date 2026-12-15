import AppKit
import ApplicationServices

/// A locally chosen standard document window. The wire never carries process IDs, window numbers or keys.
@MainActor
final class TrackpadWindow {
    static let applications: Set<String> = ["com.apple.Safari", "com.apple.Preview", "com.apple.TextEdit", "com.apple.finder"]
    let name: String
    private let running: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let number: CGWindowID
    private let title: String?
    private let document: String?
    private var lastButtonPoint: CGPoint?
    private var lastButtonFrame: CGRect?
    private var zoomed = false

    private init(_ running: NSRunningApplication, app: AXUIElement, window: AXUIElement, number: CGWindowID) {
        self.running = running
        self.app = app
        self.window = window
        self.number = number
        name = running.localizedName ?? "Mac app"
        title = LiveAX.attribute(window, kAXTitleAttribute) as? String
        document = LiveAX.attribute(window, kAXDocumentAttribute) as? String
    }

    static func capture(in display: CGRect) -> TrackpadWindow? {
        guard let running = NSWorkspace.shared.frontmostApplication, let bundle = running.bundleIdentifier,
              applications.contains(bundle) else { return nil }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.10)
        guard let window = LiveAX.element(app, kAXFocusedWindowAttribute),
              LiveAX.attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              let frame = LiveAX.axFrame(window), frame.intersects(display),
              let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let matches = rows.compactMap { row -> CGWindowID? in
            guard row[kCGWindowOwnerPID as String] as? Int32 == running.processIdentifier,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  abs(frame.minX - bounds.minX) <= 1, abs(frame.minY - bounds.minY) <= 1,
                  abs(frame.width - bounds.width) <= 1, abs(frame.height - bounds.height) <= 1 else { return nil }
            return row[kCGWindowNumber as String] as? CGWindowID
        }
        guard matches.count == 1, let id = matches.first else { return nil }
        let target = Self(running, app: app, window: window, number: id)
        return target.focused ? target : nil
    }

    var focused: Bool {
        guard !running.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier,
              let focusedWindow = LiveAX.element(app, kAXFocusedWindowAttribute), CFEqual(window, focusedWindow),
              LiveAX.attribute(window, kAXTitleAttribute) as? String == title,
              LiveAX.attribute(window, kAXDocumentAttribute) as? String == document,
              !LiveAX.children(window).contains(where: { LiveAX.attribute($0, kAXRoleAttribute) as? String == kAXSheetRole }) else { return false }
        if let field = LiveAX.element(app, kAXFocusedUIElementAttribute),
           LiveAX.attribute(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole { return false }
        return true
    }

    func contains(_ point: CGPoint) -> Bool { hitElement(at: point) != nil }

    private func hitElement(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.10)
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit, LiveAX.attribute(hit, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let top = LiveAX.element(hit, kAXTopLevelUIElementAttribute) ?? LiveAX.element(hit, kAXWindowAttribute)
                        ?? (CFEqual(hit, window) ? hit : nil), CFEqual(top, window) else { return nil }
        return hit
    }

    func deliver(_ input: TrackpadInput, at point: CGPoint) {
        switch input.action {
        case .move:
            CGWarpMouseCursorPosition(point)
            postMouse(.mouseMoved, at: point, count: 0)
        case .click, .secondary, .doubleClick:
            let secondary = input.action == .secondary
            let count = input.action == .doubleClick ? 2 : 1
            CGWarpMouseCursorPosition(point)
            for click in 1...count {
                guard focused, contains(point) else { return }
                postMouse(secondary ? .rightMouseDown : .leftMouseDown, at: point, count: click)
                postMouse(secondary ? .rightMouseUp : .leftMouseUp, at: point, count: click)
            }
        case .dragBegin:
            CGWarpMouseCursorPosition(point)
            if postMouse(.leftMouseDown, at: point) { lastButtonPoint = point }
        case .dragMove:
            guard lastButtonPoint != nil else { return }
            CGWarpMouseCursorPosition(point)
            if postMouse(.leftMouseDragged, at: point) { lastButtonPoint = point }
        case .dragEnd:
            if lastButtonPoint != nil { lastButtonPoint = point }
            release()
        case .cancel: release()
        case .hold: break
        case .scroll:
            scroll(at: point, dx: input.dx, dy: input.dy)
        default: perform(input.action, at: point)
        }
    }

    /// Releases only this window's retained down. Never synthesize a global up at a new focus or pointer.
    func release() {
        guard let point = lastButtonPoint else { return }
        lastButtonPoint = nil
        defer { lastButtonFrame = nil }
        guard !running.isTerminated, CGPreflightPostEventAccess(), let frame = lastButtonFrame else { return }
        TrackpadEvents.mouse(.leftMouseUp, at: point, in: frame, window: number, count: 1)?.postToPid(running.processIdentifier)
    }

    @discardableResult private func postMouse(_ type: NSEvent.EventType, at point: CGPoint, count: Int = 1) -> Bool {
        guard let frame = LiveAX.axFrame(window),
              let event = TrackpadEvents.mouse(type, at: point, in: frame, window: number, count: count) else { return false }
        if type == .leftMouseDown || type == .leftMouseDragged { lastButtonFrame = frame }
        event.postToPid(running.processIdentifier)
        return true
    }

    /// Quartz wheel events discard the NSWindow number. Address an actual scroll bar in the hit window.
    private func scroll(at point: CGPoint, dx: Double, dy: Double) {
        var node = hitElement(at: point)
        for _ in 0..<32 {
            guard let element = node, !CFEqual(element, window) else { return }
            if LiveAX.attribute(element, kAXRoleAttribute) as? String == kAXScrollAreaRole,
               let frame = LiveAX.axFrame(element) {
                let content = (LiveAX.attribute(element, kAXContentsAttribute) as? [AXUIElement])?.first
                let size = content.flatMap(LiveAX.axFrame)?.size ?? .zero
                let horizontal = setScrollBar(in: element, attribute: kAXHorizontalScrollBarAttribute, delta: dx,
                                              viewport: frame.width, content: size.width)
                let vertical = setScrollBar(in: element, attribute: kAXVerticalScrollBarAttribute, delta: dy,
                                            viewport: frame.height, content: size.height)
                if horizontal || vertical { return }
            }
            node = LiveAX.element(element, kAXParentAttribute)
        }
    }

    private func setScrollBar(in area: AXUIElement, attribute: String, delta: Double, viewport: Double, content: Double) -> Bool {
        guard delta != 0, let bar = LiveAX.element(area, attribute),
              let current = LiveAX.attribute(bar, kAXValueAttribute) as? Double else { return false }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
              let value = TrackpadScroll.value(current: current, min: LiveAX.attribute(bar, kAXMinValueAttribute) as? Double ?? 0,
                  max: LiveAX.attribute(bar, kAXMaxValueAttribute) as? Double ?? 1, delta: delta, viewport: viewport, content: content),
              focused else { return false }
        return AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: value)) == .success
    }

    /// Use the foreground app's enabled menu command. Never send an unscoped key or a private gesture event.
    private func perform(_ action: TrackpadAction, at point: CGPoint) {
        let actual: TrackpadAction = action == .smartZoom ? (zoomed ? .zoomOut : .zoomIn) : action
        guard let path = Self.menuPath(actual, bundle: running.bundleIdentifier),
              let menu = LiveAX.element(app, kAXMenuBarAttribute),
              let top = LiveAX.children(menu).first(where: { LiveAX.attribute($0, kAXTitleAttribute) as? String == path.menu }),
              let submenu = LiveAX.children(top).first,
              let item = LiveAX.children(submenu).first(where: { LiveAX.attribute($0, kAXTitleAttribute) as? String == path.item }),
              LiveAX.attribute(item, kAXEnabledAttribute) as? Bool == true, focused, contains(point),
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { return }
        if action == .smartZoom { zoomed.toggle() }
        else if actual == .zoomIn || actual == .zoomOut { zoomed = false }
    }

    static func menuPath(_ action: TrackpadAction, bundle: String?) -> (menu: String, item: String)? {
        switch (bundle, action) {
        case ("com.apple.Safari", .zoomIn), ("com.apple.Preview", .zoomIn): ("View", "Zoom In")
        case ("com.apple.Safari", .zoomOut), ("com.apple.Preview", .zoomOut): ("View", "Zoom Out")
        case ("com.apple.Preview", .rotateLeft): ("Tools", "Rotate Left")
        case ("com.apple.Preview", .rotateRight): ("Tools", "Rotate Right")
        case ("com.apple.Safari", .back): ("History", "Back")
        case ("com.apple.Safari", .forward): ("History", "Forward")
        case ("com.apple.Preview", .back): ("Go", "Previous Page")
        case ("com.apple.Preview", .forward): ("Go", "Next Page")
        case ("com.apple.finder", .back): ("Go", "Back")
        case ("com.apple.finder", .forward): ("Go", "Forward")
        default: nil
        }
    }

}

@MainActor
enum LiveAX {
    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func axFrame(_ element: AXUIElement) -> CGRect? {
        guard let location = attribute(element, kAXPositionAttribute), CFGetTypeID(location) == AXValueGetTypeID(),
              let extent = attribute(element, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue((location as! AXValue), .cgPoint, &point),
              AXValueGetValue((extent as! AXValue), .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}

/// Construct window-addressed records separately from posting so fixtures can inspect real Quartz events.
@MainActor
enum TrackpadEvents {
    static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in frame: CGRect, window: CGWindowID, count: Int) -> CGEvent? {
        let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        guard let event = NSEvent.mouseEvent(with: type, location: local, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window), context: nil,
                eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown || type == .rightMouseDown || type == .leftMouseDragged ? 1 : 0)?.cgEvent else { return nil }
        return address(event, point: point, window: window)
    }

    private static func address(_ event: CGEvent, point: CGPoint, window: CGWindowID) -> CGEvent {
        event.flags = []
        event.location = point
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        return event
    }
}

enum TrackpadScroll {
    static func value(current: Double, min lower: Double, max upper: Double, delta: Double,
                      viewport: Double, content: Double) -> Double? {
        guard viewport.isFinite, viewport > 0, content.isFinite, delta.isFinite,
              lower.isFinite, upper.isFinite, lower < upper, (lower...upper).contains(current) else { return nil }
        // Some accessibility scroll areas omit their content extent. Keep those scrolls gradual.
        let travel = content > viewport ? content - viewport : viewport * 4
        return max(lower, min(upper, current - delta / travel * (upper - lower)))
    }
}
