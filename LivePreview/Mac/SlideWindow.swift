import AppKit
import ApplicationServices

@MainActor
protocol SlideControllingWindow: AnyObject {
    var focused: Bool { get }
    func availability(resuming: Bool) -> SlideAvailability
    func allowsForeground(_ pid: pid_t) -> Bool
    func step(_ direction: SlideDirection) -> SlideAccess
    /// Opaque, local evidence of the displayed slide in this window. Missing evidence preserves ink.
    func slidePosition() async -> String?
}

extension SlideControllingWindow {
    func slidePosition() async -> String? { nil }
}

enum SlideAvailability {
    case ready
    case paused(String)
    case ended(SlideApprovalFailure)
}

@MainActor
struct SlideApprovalChoice {
    let title: String
    let select: (SlideLocalSelection) async throws -> (any SlideControllingWindow)?
}

/// This capability is supplied only by a local Mac selection, and revoked with its peer/display.
@MainActor
struct SlideLocalSelection {
    let initialFrontmost: pid_t?
    let isCurrent: () -> Bool
    let report: (SlideAccess) -> Void

    func check() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }
}

struct SlideActivationAttempt {
    let initial: pid_t?
    let host: pid_t
    let player: pid_t
    private var assisted = false
    private var userSwitched = false
    private var reachedPlayer = false

    init(initial: pid_t?, host: pid_t, player: pid_t) {
        self.initial = initial
        self.host = host
        self.player = player
    }

    mutating func mayAssist(frontmost: pid_t?) -> Bool {
        guard !userSwitched, let frontmost else { return false }
        if frontmost == player { reachedPlayer = true; return true }
        if reachedPlayer || frontmost != initial && frontmost != host { userSwitched = true }
        return !userSwitched
    }

    mutating func takeFrontmostFallback(frontmost: pid_t?) -> Bool {
        guard !assisted, mayAssist(frontmost: frontmost), frontmost != player else { return false }
        assisted = true
        return true
    }
}

/// Local discovery includes other Spaces. A grant and every slide step require the current Space.
enum SlideWindowList {
    case localPicker, onScreen

    func snapshot() -> [[String: Any]] {
        let options: CGWindowListOption = self == .localPicker ? .excludeDesktopElements : .optionOnScreenOnly
        return CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    }

    func number(pid: pid_t, frame: CGRect, title: String, in rows: [[String: Any]]) -> CGWindowID? {
        let matches = rows.compactMap { row -> (CGWindowID, String?)? in
            guard row[kCGWindowOwnerPID as String] as? Int32 == pid,
                  self == .localPicker || row[kCGWindowIsOnscreen as String] as? Bool == true,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let box = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  SlideWindowBinding.sameFrame(frame, box),
                  let number = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return (number, row[kCGWindowName as String] as? String)
        }
        if matches.count == 1 { return matches[0].0 }
        let named = matches.filter { !title.isEmpty && $0.1 == title }
        return named.count == 1 ? named[0].0 : nil
    }
}

/// Retains one audience window and, for browsers, its exact web area and deck.
@MainActor
final class SlideWindow: SlideControllingWindow {
    private let running: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let binding: SlideWindowBinding
    private var display: CGRect { binding.display }
    private var stability = SlideWindowStability()
    private let title: String
    private let web: AXUIElement?
    private let deckID: String?
    private let googlePosition: GoogleSlidePosition?
    private let powerPointLayout: PowerPointAudienceLayout?
    private var native: NativeSlideShow?
    private var permitsPresenterConsole = false
    private var initialHostHandoff = false
    private var inactiveSince: ContinuousClock.Instant?
    private var buttons: [SlideDirection: AXUIElement] = [:]

    private init(running: NSRunningApplication, app: AXUIElement, window: AXUIElement, binding: SlideWindowBinding,
                 title: String, web: AXUIElement?, page: GoogleSlidePage?) {
        self.running = running
        self.app = app
        self.window = window
        self.binding = binding
        self.title = title
        self.web = web
        deckID = page?.deckID
        if let web, let page { googlePosition = GoogleSlidePosition(web: web, deck: page.deckID) }
        else { googlePosition = nil }
        powerPointLayout = PowerPointAudienceLayout(bundle: running.bundleIdentifier, title: title, app: app, window: window)
    }

    static func capture(in display: CGRect) async throws -> SlideWindow? {
        guard let running = NSWorkspace.shared.frontmostApplication, supported(running), let bundle = running.bundleIdentifier else { return nil }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.10)
        guard let window = LiveAX.element(app, kAXFocusedWindowAttribute),
              let target = candidate(running, app: app, window: window, display: display,
                                     list: .onScreen, rows: SlideWindowList.onScreen.snapshot()), target.focused else { return nil }
        // This path inspects only the frontmost app's focused window. It cannot activate a
        // player, raise its window, or fall back to a background audience or presenter console.
        if target.web == nil {
            try await NativeSlideShow.authorize(pid: running.processIdentifier, bundle: bundle)
            try Task.checkCancellation()
            let observed = target.binding.read(window)
            guard let frame = observed.visibleFrame, target.focusDenial(observed) == nil else {
                throw SlideApprovalFailure(.afterConsent, "The original audience window lost focus while checking Automation.")
            }
            target.native = try NativeSlideShow.capture(pid: running.processIdentifier, bundle: bundle, windowTitle: target.title, frame: frame)
        }
        return target
    }

    static func hasSupportedFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication.map(supported) ?? false
    }

    /// Enumerate only in response to the local Mac picker. Window names never leave the Mac.
    static func choices(in display: CGRect) -> [SlideApprovalChoice] {
        var choices = [SlideApprovalChoice]()
        let rows = SlideWindowList.localPicker.snapshot()
        for running in NSWorkspace.shared.runningApplications where supported(running) && !running.isHidden {
            let app = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.10)
            let windows: [AXUIElement]
            if SlidePlayer.browserBundles.contains(running.bundleIdentifier ?? "") {
                // A browser's focused tab can prove its current deck without reading background tabs.
                windows = LiveAX.element(app, kAXFocusedWindowAttribute).map { [$0] } ?? []
            } else {
                windows = LiveAX.attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            }
            for window in windows.prefix(24) {
                guard let target = candidate(running, app: app, window: window, display: display, list: .localPicker, rows: rows) else { continue }
                let deck = NativeSlideShow.powerPointDeck(in: target.title) ?? target.title
                let appName = running.localizedName ?? "Slideshow"
                let label = deck.isEmpty ? appName : "\(appName) · \(deck.prefix(90))"
                choices.append(SlideApprovalChoice(title: label) { selection in try await target.authorized(selection: selection) })
            }
        }
        return choices.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func supported(_ running: NSRunningApplication) -> Bool {
        guard let bundle = running.bundleIdentifier else { return false }
        return SlidePlayer.nativeBundles.contains(bundle) || SlidePlayer.browserBundles.contains(bundle)
    }

    private static func candidate(_ running: NSRunningApplication, app: AXUIElement, window: AXUIElement, display: CGRect,
                                  list: SlideWindowList, rows: [[String: Any]]) -> SlideWindow? {
        let pid = running.processIdentifier
        guard let frame = LiveAX.axFrame(window), display.insetBy(dx: -1, dy: -1).contains(frame) else { return nil }
        let title = text(window, kAXTitleAttribute)
        guard LiveAX.attribute(window, kAXMinimizedAttribute) as? Bool != true, safeWindow(window),
              let number = list.number(pid: pid, frame: frame, title: title, in: rows) else { return nil }
        let isBrowser = SlidePlayer.browserBundles.contains(running.bundleIdentifier ?? "")
        let web = isBrowser ? (try? focus(in: window, app: app, pid: pid, requireFrontmost: false).get())?.web : nil
        let page = web.flatMap(googlePage)
        let original = rows.first { $0[kCGWindowNumber as String] as? CGWindowID == number }
        let matchesServerTitle = !title.isEmpty && original?[kCGWindowName as String] as? String == title
        let binding = SlideWindowBinding(pid: pid, number: number, display: display, nativeTitle: isBrowser ? nil : title,
                                         matchesServerTitle: matchesServerTitle)
        let target = SlideWindow(running: running, app: app, window: window, binding: binding, title: title, web: web, page: page)
        if isBrowser {
            guard let web, let page else { return nil }
            let found = navigation(in: web, playerRoute: page.playerRoute)
            guard page.playerRoute || found.provesViewer else { return nil }
            target.buttons = found.elements
        } else if !target.isNativePlayer(frame: frame) { return nil }
        return target
    }

    private func authorized(selection: SlideLocalSelection) async throws -> SlideWindow? {
        try selection.check()
        permitsPresenterConsole = true
        let initial = binding.read(window)
        guard initial.onApprovedDisplay, let bundle = running.bundleIdentifier else {
            throw SlideApprovalFailure(.windowMoved, "The selected window no longer has its approved identifier and geometry.")
        }
        var attempt = SlideActivationAttempt(initial: selection.initialFrontmost, host: getpid(), player: running.processIdentifier)
        // The Mac user selected this exact native show in our window. It is safe to ask for
        // Automation here; resolving its document and sending steps still require audience focus.
        let checkedFromHost = web == nil && frontmostPID == getpid() && initial.visibleFrame != nil
        if checkedFromHost {
            try await NativeSlideShow.authorize(pid: running.processIdentifier, bundle: bundle)
            try selection.check()
        }
        if attempt.mayAssist(frontmost: frontmostPID) { requestFocus() }
        var useHostHandoff = try await waitForFocus(afterConsent: false, selection: selection, attempt: &attempt)
        if web == nil {
            if !checkedFromHost {
                selection.report(.opening)
                try await NativeSlideShow.authorize(pid: running.processIdentifier, bundle: bundle)
                try selection.check()
                useHostHandoff = try await waitForFocus(afterConsent: true, selection: selection, attempt: &attempt)
            }
            guard let frame = binding.read(window).visibleFrame else {
                throw SlideApprovalFailure(.windowMoved, "The presentation window disappeared after permission was checked.")
            }
            native = try NativeSlideShow.capture(pid: running.processIdentifier, bundle: bundle, windowTitle: title, frame: frame,
                                                 hostHandoff: useHostHandoff)
            initialHostHandoff = useHostHandoff
        }
        return self
    }

    private var frontmostPID: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private func requestFocus() {
        if #available(macOS 14, *), NSApp.isActive {
            NSApp.yieldActivation(to: running)
            _ = running.activate(from: .current, options: [])
        } else {
            _ = running.activate(options: [])
        }
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    /// Returns true only for an explicitly selected, named native show behind the host’s own controls.
    private func waitForFocus(afterConsent: Bool, selection: SlideLocalSelection, attempt: inout SlideActivationAttempt) async throws -> Bool {
        let start = ContinuousClock.now
        let deadline = start.advanced(by: .seconds(18))
        var correctedWindow = false
        var waitingForUser = false
        repeat {
            try selection.check()
            let observed = binding.read(window)
            if let reason = focusDenial(observed) {
                let current = frontmostPID
                let elapsed = start.duration(to: .now)
                let mayAssist = attempt.mayAssist(frontmost: current)
                if mayAssist, reason == .frontmost, elapsed >= .milliseconds(350),
                   attempt.takeFrontmostFallback(frontmost: current), observed.onApprovedDisplay {
                    // AXFrontmost applies to this existing application PID and cannot start an app.
                    if Self.setTrue(kAXFrontmostAttribute, on: app) {
                        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                    }
                }
                if mayAssist, elapsed >= .milliseconds(800), nativeAudienceBehindHost(observed) { return true }
                // Activating an app is asynchronous. In another Space its editor can become key
                // after the initial AXRaise. Select the approved audience window once the app is active.
                if mayAssist, !correctedWindow, reason == .otherWindow, observed.onApprovedDisplay {
                    correctedWindow = true
                    _ = Self.setTrue(kAXMainAttribute, on: window)
                    _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                }
            } else {
                _ = attempt.mayAssist(frontmost: frontmostPID)
                if waitingForUser { selection.report(.opening) }
                return false
            }
            if !waitingForUser, start.duration(to: .now) >= .seconds(1) {
                waitingForUser = true
                selection.report(.waitingForAudience)
            }
            try await Task.sleep(for: .milliseconds(waitingForUser ? 240 : 100))
        } while ContinuousClock.now < deadline
        let observed = binding.read(window)
        if !observed.onApprovedDisplay {
            throw SlideApprovalFailure(.windowMoved, "The selected window no longer has its approved identifier and geometry.")
        }
        if observed.visibleFrame == nil {
            throw SlideApprovalFailure(.offscreen, "WindowServer lists the selected window outside the current Space.")
        }
        guard let failure = focusDenial(observed) else { return false }
        throw SlideApprovalFailure(afterConsent ? .afterConsent : .activateWindow, failure.rawValue)
    }

    private static func setTrue(_ attribute: String, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        return AXUIElementSetAttributeValue(element, attribute as CFString, kCFBooleanTrue) == .success
    }

    private func nativeAudienceBehindHost(_ observed: SlideWindowObservation) -> Bool {
        guard frontmostPID == getpid(), NSApp?.modalWindow == nil, web == nil, !title.isEmpty,
              let frame = observed.visibleFrame, isNativePlayer(frame: frame), let bundle = running.bundleIdentifier,
              bundle != "com.microsoft.Powerpoint" || NativeSlideShow.powerPointDeck(in: title) != nil,
              let current = LiveAX.element(app, kAXFocusedWindowAttribute), CFEqual(current, window) else { return false }
        let system = AXUIElementCreateSystemWide()
        var pid: pid_t = 0
        guard let front = LiveAX.element(system, kAXFocusedApplicationAttribute),
              AXUIElementGetPid(front, &pid) == .success, pid == getpid() else { return false }
        if case .success = Self.focus(in: current, app: app, pid: running.processIdentifier, requireFrontmost: false, native: true) {
            return true
        }
        return false
    }

    private func hasHostHandoff(_ observed: SlideWindowObservation) -> Bool {
        guard initialHostHandoff else { return false }
        guard native != nil, nativeAudienceBehindHost(observed) else {
            initialHostHandoff = false
            return false
        }
        return true
    }

    var focused: Bool { hasFocus(binding.read(window)) }

    private func hasFocus(_ observed: SlideWindowObservation) -> Bool {
        if focusDenial(observed) == nil {
            initialHostHandoff = false
            return true
        }
        return hasHostHandoff(observed)
    }

    func allowsForeground(_ pid: pid_t) -> Bool {
        let allowed = SlidePlayer.allowsForeground(pid, player: running.processIdentifier, host: getpid(), initialHostHandoff: &initialHostHandoff)
        if !allowed {
            stability = SlideWindowStability()
            inactiveSince = nil
        }
        return allowed
    }

    func availability(resuming: Bool) -> SlideAvailability {
        if resuming { initialHostHandoff = false }
        guard !running.isTerminated else { return .ended(SlideApprovalFailure(.windowMoved, "The approved presentation app quit.")) }
        guard let frontmostPID, allowsForeground(frontmostPID) else {
            // While the user works elsewhere there is no reason to query that app, this deck, or WindowServer.
            initialHostHandoff = false
            stability = SlideWindowStability()
            inactiveSince = nil
            return .paused(FocusDenial.frontmost.rawValue)
        }
        let observed = binding.read(window)
        let location = stability.check(observed, resuming: resuming)
        guard case .ready = location, let frame = observed.visibleFrame else {
            inactiveSince = nil
            return location
        }
        if let reason = focusDenial(observed) {
            if !resuming, hasHostHandoff(observed) { return .ready }
            if reason == .webPage {
                return .ended(SlideApprovalFailure(.unsupported, "The browser changed the approved slideshow or left its player."))
            }
            if let web, let page = Self.googlePage(web), page.deckID != deckID {
                return .ended(SlideApprovalFailure(.windowMoved, "The original Google Slides page no longer identifies the approved deck."))
            }
            return .paused(reason.rawValue)
        }
        initialHostHandoff = false
        if resuming, let native {
            do {
                // The exact window is frontmost. A read-only check rebinds nothing; it proves the old document.
                guard isNativePlayer(frame: frame) else {
                    throw SlideApprovalFailure(.nativeInactive, "The audience window left playback.")
                }
                try native.verifyDocument(hostHandoff: false)
                let final = binding.read(window)
                let location = stability.check(final, resuming: true)
                guard case .ready = location else { return location }
                if let denial = focusDenial(final) { return .paused(denial.rawValue) }
                inactiveSince = nil
            } catch let failure as SlideApprovalFailure {
                if failure.status == .nativeInactive {
                    let now = ContinuousClock.now
                    let since = inactiveSince ?? now
                    inactiveSince = since
                    if since.duration(to: now) < .seconds(2) { return .paused(failure.stage) }
                }
                return .ended(failure)
            } catch NativeSlideShow.Failure.authorization {
                return .ended(SlideApprovalFailure(.automation, "Automation permission changed while the slideshow was paused."))
            } catch { return .ended(SlideApprovalFailure(.nativeQuery, "The presentation app could not confirm the original document.")) }
        }
        return .ready
    }

    private func focusDenial(_ observed: SlideWindowObservation) -> FocusDenial? {
        guard !running.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier else { return .frontmost }
        guard let current = LiveAX.element(app, kAXFocusedWindowAttribute) else { return .noWindow }
        guard observed.visibleFrame != nil else { return .geometry }
        let focus: Focus
        if !CFEqual(current, window) {
            // Some two-display players keep the operator's presenter console focused.
            guard permitsPresenterConsole, web == nil, let consoleFrame = LiveAX.axFrame(current),
                  !display.intersects(consoleFrame), let bundle = running.bundleIdentifier,
                  !Self.hasDocument(current), !Self.editorChrome(current),
                  SlidePlayer.presenter(bundle: bundle, title: Self.text(current, kAXTitleAttribute), audienceTitle: title) else { return .otherWindow }
        }
        switch Self.focus(in: current, app: app, pid: running.processIdentifier, native: web == nil) {
        case .success(let result): focus = result
        case .failure(let reason): return reason
        }
        if let web {
            guard let active = focus.web, CFEqual(web, active) else { return .otherBrowserFocus }
            guard let page = Self.googlePage(web) else { return .otherBrowserFocus }
            guard page.deckID == deckID else { return .webPage }
            // The player inside /edit can close without replacing the browser window or AXWebArea.
            if page.playerRoute { return nil }
            if buttons.count == 2 && buttons.allSatisfy({ Self.direction(of: $0.value, inside: web, playerRoute: false) == $0.key }) { return nil }
            let current = Self.navigation(in: web, playerRoute: false)
            buttons = current.elements
            return current.provesViewer ? nil : .webPage
        }
        return nil
    }

    private func verifiedForStep() -> SlideWindowObservation? {
        let observed = binding.read(window)
        guard case .ready = stability.check(observed, resuming: false), hasFocus(observed) else { return nil }
        return observed
    }

    func slidePosition() async -> String? {
        guard !Task.isCancelled, !running.isTerminated else { return nil }
        let initial = binding.read(window)
        guard let frame = initial.visibleFrame, hasFocus(initial) else { return nil }
        let handoff = hasHostHandoff(initial)
        let value: String?
        if let googlePosition { value = await googlePosition.sample() }
        else if let native { value = await native.slidePosition(hostHandoff: handoff) { [powerPointLayout] in powerPointLayout?.ordinal() } }
        else { return nil }
        guard let value, !Task.isCancelled, !running.isTerminated else { return nil }
        let final = binding.read(window)
        guard let endFrame = final.visibleFrame, SlideWindowBinding.sameFrame(frame, endFrame),
              hasFocus(final), hasHostHandoff(final) == handoff else { return nil }
        return value
    }

    func step(_ direction: SlideDirection) -> SlideAccess {
        guard let observed = verifiedForStep(), let frame = observed.visibleFrame else { return .focusChanged }
        if let web {
            guard let page = Self.googlePage(web) else { return .focusChanged }
            if buttons[direction].map({ Self.direction(of: $0, inside: web, playerRoute: page.playerRoute) == direction }) != true {
                buttons = Self.navigation(in: web, playerRoute: page.playerRoute).elements
            }
            guard let button = buttons[direction],
                  Self.direction(of: button, inside: web, playerRoute: page.playerRoute) == direction else { return .controlsHidden }
            guard LiveAX.attribute(button, kAXEnabledAttribute) as? Bool != false else { return .boundary }
            // AXPress addresses this element in this page, even if browser focus changes immediately after validation.
            guard verifiedForStep() != nil else { return .focusChanged }
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success ? .ready : .controlsHidden
        }
        guard isNativePlayer(frame: frame), let native else { return .focusChanged }
        let handoff = hasHostHandoff(observed)
        do {
            let sent = try native.step(direction, hostHandoff: handoff) {
                guard let final = verifiedForStep() else { return false }
                return hasHostHandoff(final) == handoff
            }
            return sent ? .ready : .focusChanged
        }
        catch NativeSlideShow.Failure.authorization { return .automation }
        catch NativeSlideShow.Failure.uncertain { return .uncertain }
        catch let failure as SlideApprovalFailure { return failure.status }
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
    private enum FocusDenial: String, Error {
        case frontmost = "The presentation application did not become frontmost."
        case noWindow = "The presentation app has no focused accessibility window."
        case otherWindow = "The presentation app focused a different window."
        case geometry = "The audience window’s geometry no longer matches the shared display."
        case modal = "A modal window or sheet has focus."
        case systemFocus = "The system accessibility focus is still in another application."
        case unsafe = "An editable control, menu or dialog inside the presentation has focus."
        case ancestry = "The focused accessibility element could not be linked to the audience window."
        case webPage = "The browser focus is outside the approved slideshow."
        case otherBrowserFocus = "The browser focus has not returned to the original slideshow tab."
    }

    private static func safeWindow(_ window: AXUIElement) -> Bool {
        text(window, kAXRoleAttribute) == kAXWindowRole && LiveAX.attribute(window, kAXModalAttribute) as? Bool != true
            && !SlidePlayer.unsafeFocus(role: kAXWindowRole, subrole: text(window, kAXSubroleAttribute), editable: false)
            && !LiveAX.children(window).contains(where: { text($0, kAXRoleAttribute) == kAXSheetRole })
    }

    private static func focus(in window: AXUIElement, app: AXUIElement, pid: pid_t, requireFrontmost: Bool = true,
                              native: Bool = false) -> Result<Focus, FocusDenial> {
        guard NSApp?.modalWindow == nil, safeWindow(window) else { return .failure(.modal) }
        if requireFrontmost {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.10)
            var actual: pid_t = 0
            guard let front = LiveAX.element(system, kAXFocusedApplicationAttribute),
                  AXUIElementGetPid(front, &actual) == .success, actual == pid else { return .failure(.systemFocus) }
        }
        var result = Focus()
        guard var node = LiveAX.element(app, kAXFocusedUIElementAttribute) else { return .success(result) }
        for _ in 0..<40 {
            let role = text(node, kAXRoleAttribute)
            guard !role.isEmpty else { return .failure(.ancestry) }
            guard !SlidePlayer.unsafeFocus(role: role, subrole: text(node, kAXSubroleAttribute),
                  editable: LiveAX.attribute(node, "AXEditable") as? Bool == true) else { return .failure(.unsafe) }
            if native, role == "AXLayoutArea", let owner = LiveAX.element(node, kAXWindowAttribute), CFEqual(owner, window) {
                return .success(result)
            }
            if role == "AXWebArea" {
                // Accept same-deck nested player frames. A slide iframe in an unrelated tab is not a grant.
                guard let page = googlePage(node) else { return .failure(.otherBrowserFocus) }
                if let inner = result.web, googlePage(inner)?.deckID != page.deckID { return .failure(.webPage) }
                if result.web == nil { result.web = node }
            }
            if CFEqual(node, window) { return .success(result) }
            guard let parent = LiveAX.element(node, kAXParentAttribute) else { return .failure(.ancestry) }
            node = parent
        }
        return .failure(.ancestry)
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

    private func isNativePlayer(frame: CGRect) -> Bool {
        guard let bundle = running.bundleIdentifier else { return false }
        let groups = LiveAX.children(window).filter { Self.text($0, kAXRoleAttribute) == kAXGroupRole }
        let markers = ([window] + groups).flatMap { node in
            [kAXIdentifierAttribute, kAXRoleDescriptionAttribute, kAXDescriptionAttribute].map { Self.text(node, $0) }
        }
        return SlidePlayer.native(bundle: bundle, title: title, frame: frame, display: display,
            hasDocument: Self.hasDocument(window), windowControls: LiveAX.element(window, kAXCloseButtonAttribute) != nil,
            editorUI: Self.editorChrome(window), markers: markers, playbackName: native?.name)
    }

    private static func editorChrome(_ window: AXUIElement) -> Bool {
        // Inspect window chrome, not the slide's content. A presented slide can itself contain tables and hundreds of shapes.
        let direct = LiveAX.children(window)
        let containers = direct.filter { Self.text($0, kAXRoleAttribute) == kAXGroupRole }
        let chrome = direct + containers.prefix(5).flatMap { LiveAX.children($0).prefix(20) }
        return chrome.contains { [kAXToolbarRole, kAXOutlineRole, kAXSplitGroupRole, kAXSheetRole, kAXRulerRole].contains(Self.text($0, kAXRoleAttribute)) }
    }

    private static func hasDocument(_ window: AXUIElement) -> Bool {
        let document = LiveAX.attribute(window, kAXDocumentAttribute)
        return (document as? URL) != nil || !(document as? String ?? "").isEmpty
    }

}
