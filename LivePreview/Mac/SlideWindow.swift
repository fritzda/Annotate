import AppKit
import ApplicationServices

@MainActor
protocol SlideControllingWindow: AnyObject {
    var focused: Bool { get }
    func step(_ direction: SlideDirection) -> SlideAccess
}

/// Bound to the foreground Mac window and, for browsers, to the exact web area and deck chosen locally.
@MainActor
final class SlideWindow: SlideControllingWindow {
    private let running: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let number: CGWindowID
    private let display: CGRect
    private let title: String
    private let web: AXUIElement?
    private let deckID: String?
    private var native: NativeSlideShow?
    private var buttons: [SlideDirection: AXUIElement] = [:]

    private init(running: NSRunningApplication, app: AXUIElement, window: AXUIElement, number: CGWindowID,
                 display: CGRect, title: String, web: AXUIElement?, page: GoogleSlidePage?) {
        self.running = running
        self.app = app
        self.window = window
        self.number = number
        self.display = display
        self.title = title
        self.web = web
        deckID = page?.deckID
    }

    static func capture(in display: CGRect) async throws -> SlideWindow? {
        guard let running = NSWorkspace.shared.frontmostApplication, let bundle = running.bundleIdentifier,
              SlidePlayer.nativeBundles.contains(bundle) || SlidePlayer.browserBundles.contains(bundle) else { return nil }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.10)
        guard let window = LiveAX.element(app, kAXFocusedWindowAttribute), let frame = LiveAX.axFrame(window),
              display.insetBy(dx: -1, dy: -1).contains(frame), let number = windowNumber(pid: running.processIdentifier, frame: frame),
              let focus = focus(in: window, app: app, pid: running.processIdentifier) else { return nil }
        let isBrowser = SlidePlayer.browserBundles.contains(bundle)
        let page = focus.web.flatMap(googlePage)
        if isBrowser && page == nil { return nil }
        let target = SlideWindow(running: running, app: app, window: window, number: number, display: display,
                                 title: text(window, kAXTitleAttribute), web: isBrowser ? focus.web : nil, page: page)
        if let web = target.web, let page {
            let found = navigation(in: web, playerRoute: page.playerRoute)
            // A deck may enter presentation mode in the /edit tab. Ordinary editing also uses that URL.
            guard page.playerRoute || found.provesViewer else { return nil }
            target.buttons = found.elements
        } else {
            try await NativeSlideShow.authorize(pid: running.processIdentifier)
            guard !Task.isCancelled, target.focused else { return nil }
            target.native = try NativeSlideShow.capture(pid: running.processIdentifier, bundle: bundle, windowTitle: target.title, frame: frame)
            guard target.isNativePlayer() else { return nil }
        }
        return target
    }

    var focused: Bool {
        guard !running.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier,
              let current = LiveAX.element(app, kAXFocusedWindowAttribute), CFEqual(current, window),
              let frame = LiveAX.axFrame(window), display.insetBy(dx: -1, dy: -1).contains(frame),
              let focus = Self.focus(in: window, app: app, pid: running.processIdentifier) else { return false }
        if let web {
            guard let active = focus.web, CFEqual(web, active), let page = Self.googlePage(web), page.deckID == deckID else { return false }
            // The player inside /edit can close without replacing the browser window or AXWebArea.
            if page.playerRoute { return true }
            if buttons.count == 2 && buttons.allSatisfy({ Self.direction(of: $0.value, inside: web, playerRoute: false) == $0.key }) { return true }
            let current = Self.navigation(in: web, playerRoute: false)
            buttons = current.elements
            return current.provesViewer
        }
        return title == Self.text(window, kAXTitleAttribute)
    }

    func step(_ direction: SlideDirection) -> SlideAccess {
        guard focused else { return .focusChanged }
        if let web {
            guard let page = Self.googlePage(web) else { return .focusChanged }
            if buttons[direction].map({ Self.direction(of: $0, inside: web, playerRoute: page.playerRoute) == direction }) != true {
                buttons = Self.navigation(in: web, playerRoute: page.playerRoute).elements
            }
            guard let button = buttons[direction],
                  Self.direction(of: button, inside: web, playerRoute: page.playerRoute) == direction else { return .controlsHidden }
            guard LiveAX.attribute(button, kAXEnabledAttribute) as? Bool != false else { return .boundary }
            // AXPress addresses this element in this page, even if browser focus changes immediately after validation.
            guard focused else { return .focusChanged }
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success ? .ready : .controlsHidden
        }
        guard isNativePlayer(), let frame = LiveAX.axFrame(window),
              Self.windowNumber(pid: running.processIdentifier, frame: frame) == number else { return .focusChanged }
        guard let native, focused else { return .focusChanged }
        do { try native.step(direction); return .ready }
        catch NativeSlideShow.Failure.authorization { return .automation }
        catch NativeSlideShow.Failure.uncertain { return .uncertain }
        catch { return .focusChanged }
    }

    private static func text(_ element: AXUIElement, _ attribute: String) -> String {
        LiveAX.attribute(element, attribute) as? String ?? ""
    }

    private static func googlePage(_ web: AXUIElement) -> GoogleSlidePage? {
        guard let raw = LiveAX.attribute(web, kAXURLAttribute) else { return nil }
        let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:))
        return url.flatMap(GoogleSlidePage.init(url:))
    }

    private struct Focus { var web: AXUIElement? }

    private static func focus(in window: AXUIElement, app: AXUIElement, pid: pid_t) -> Focus? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.10)
        var actual: pid_t = 0
        guard NSApp?.modalWindow == nil, let front = LiveAX.element(system, kAXFocusedApplicationAttribute),
              AXUIElementGetPid(front, &actual) == .success, actual == pid,
              text(window, kAXRoleAttribute) == kAXWindowRole,
              LiveAX.attribute(window, kAXModalAttribute) as? Bool != true,
              !SlidePlayer.unsafeFocus(role: kAXWindowRole, subrole: text(window, kAXSubroleAttribute), editable: false),
              !LiveAX.children(window).contains(where: { text($0, kAXRoleAttribute) == kAXSheetRole }) else { return nil }
        var result = Focus()
        guard var node = LiveAX.element(app, kAXFocusedUIElementAttribute) else { return result }
        for _ in 0..<40 {
            let role = text(node, kAXRoleAttribute)
            guard !role.isEmpty, !SlidePlayer.unsafeFocus(role: role, subrole: text(node, kAXSubroleAttribute),
                  editable: LiveAX.attribute(node, "AXEditable") as? Bool == true) else { return nil }
            if role == "AXWebArea" {
                // Accept same-deck nested player frames. A slide iframe in an unrelated tab is not a grant.
                guard let page = googlePage(node) else { return nil }
                if let inner = result.web, googlePage(inner)?.deckID != page.deckID { return nil }
                if result.web == nil { result.web = node }
            }
            if CFEqual(node, window) { return result }
            guard let parent = LiveAX.element(node, kAXParentAttribute) else { return nil }
            node = parent
        }
        return nil
    }

    private static func direction(of button: AXUIElement, inside web: AXUIElement, playerRoute: Bool) -> SlideDirection? {
        guard text(button, kAXRoleAttribute) == kAXButtonRole else { return nil }
        let labels = labels(of: button)
        guard SlidePlayer.browserButton(labels: labels) != nil else { return nil }
        var node = button, viewer = false
        for _ in 0..<32 {
            guard let parent = LiveAX.element(node, kAXParentAttribute) else { return nil }
            if CFEqual(parent, web) {
                return SlidePlayer.navigationDirection(labels: labels, playerRoute: playerRoute, playerAncestor: viewer)
            }
            if text(parent, kAXRoleAttribute) == "AXWebArea" { return nil }
            let ancestor = self.labels(of: parent)
            if ancestor.contains(where: { $0.lowercased().contains("speakernotes") }) { return nil }
            viewer = viewer || SlidePlayer.isGooglePlayerMarker(ancestor)
            node = parent
        }
        return nil
    }

    private static func labels(of node: AXUIElement) -> [String] {
        let classes = LiveAX.attribute(node, "AXDOMClassList") as? [String] ?? []
        return classes + [kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].map { text(node, $0) }
    }

    private struct Navigation {
        var elements: [SlideDirection: AXUIElement] = [:]
        var provesViewer: Bool { elements.count == 2 }
    }

    private static func navigation(in web: AXUIElement, playerRoute: Bool) -> Navigation {
        var found = Navigation()
        var queue = [web]
        var next = 0
        while next < queue.count && next < 260 {
            let node = queue[next]
            next += 1
            let role = text(node, kAXRoleAttribute)
            if role == "AXWebArea" && !CFEqual(node, web) { continue }
            if role == kAXButtonRole {
                if let direction = direction(of: node, inside: web, playerRoute: playerRoute) {
                    found.elements[direction] = node
                    if found.provesViewer { return found }
                }
            } else if ![kAXStaticTextRole, kAXImageRole, "AXHeading", "AXLink"].contains(role) {
                // Player controls follow the slide artwork in the web area's child order.
                let remaining = max(0, 320 - queue.count)
                queue.append(contentsOf: LiveAX.children(node).reversed().prefix(remaining))
            }
        }
        return found
    }

    private func isNativePlayer() -> Bool {
        guard let bundle = running.bundleIdentifier, let frame = LiveAX.axFrame(window) else { return false }
        // Inspect window chrome, not the slide's content. A presented slide can itself contain tables and hundreds of shapes.
        let direct = LiveAX.children(window)
        let containers = direct.filter { Self.text($0, kAXRoleAttribute) == kAXGroupRole }
        let chrome = direct + containers.prefix(5).flatMap { LiveAX.children($0).prefix(20) }
        let editor = chrome.contains { [kAXToolbarRole, kAXOutlineRole, kAXSplitGroupRole, kAXSheetRole, kAXRulerRole].contains(Self.text($0, kAXRoleAttribute)) }
        let markers = ([window] + containers).flatMap { node in
            [kAXIdentifierAttribute, kAXRoleDescriptionAttribute, kAXDescriptionAttribute].map { Self.text(node, $0) }
        }
        let document = LiveAX.attribute(window, kAXDocumentAttribute)
        let hasDocument = (document as? URL) != nil || !(document as? String ?? "").isEmpty
        return SlidePlayer.native(bundle: bundle, title: title, frame: frame, display: display,
            hasDocument: hasDocument,
            windowControls: LiveAX.element(window, kAXCloseButtonAttribute) != nil, editorUI: editor, markers: markers, playbackName: native?.name)
    }

    private static func windowNumber(pid: pid_t, frame: CGRect) -> CGWindowID? {
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let matches = rows.compactMap { row -> CGWindowID? in
            guard row[kCGWindowOwnerPID as String] as? Int32 == pid,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let box = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  abs(frame.minX - box.minX) <= 1, abs(frame.minY - box.minY) <= 1,
                  abs(frame.width - box.width) <= 1, abs(frame.height - box.height) <= 1 else { return nil }
            return row[kCGWindowNumber as String] as? CGWindowID
        }
        return matches.count == 1 ? matches[0] : nil
    }
}
