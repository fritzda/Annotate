import AppKit

/// A focused Google web area supplies its own URL. Slide positions in queries/fragments do not change deck identity.
struct GoogleSlidePage {
    let deckID: String
    let playerRoute: Bool

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == "docs.google.com", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        var path = parts.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)[...]
        if path.last == "" { path = path.dropLast() }
        if path.first == "a", path.count > 2, !path.dropFirst().first!.isEmpty { path = path.dropFirst(2) }
        guard path.popFirst() == "presentation" else { return nil }
        if path.first == "u" {
            path = path.dropFirst()
            guard let account = path.popFirst(), !account.isEmpty, account.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        }
        guard path.popFirst() == "d" else { return nil }
        let published = path.first == "e"
        if published { path = path.dropFirst() }
        guard path.count == 2, let id = path.first, !id.isEmpty, id.count <= 256,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let mode = path.last else { return nil }
        switch mode {
        case "embed", "pub", "pubembed": playerRoute = true
        case "present" where !published, "preview" where !published: playerRoute = true
        case "edit" where !published: playerRoute = false
        default: return nil
        }
        deckID = String(id)
    }

    static func isPagePicker(role: String, classes: [String]) -> Bool {
        role == kAXListRole && classes.contains("punch-viewer-navbar-page")
    }

    static func isCurrentCaption(role: String?, classes: [String], selected: Bool?, value: String?, position: Int?) -> Bool {
        guard let position else { return false }
        return role == kAXStaticTextRole && classes.contains("docs-material-menu-button-flat-default-caption")
            && selected == true && value == String(position)
    }

    static func closedPicker(classes: [String], expanded: Bool?, currentCaption: Bool) -> Bool {
        // Chromium's Mac AXList omits AXExpanded. Its class changes while a separate menu highlights candidate slides.
        guard !classes.contains("docs-material-menu-button-flat-default-open") else { return false }
        return expanded == false || expanded == nil && currentCaption && classes.contains("docs-material-menu-button-flat-default")
    }

    /// The closed audience picker reports one selected option even when the launch URL never changes.
    func currentPosition(approvedDeck: String, pickerRole: String, classes: [String], expanded: Bool?,
                         selections: [(position: Int?, count: Int?)], currentCaption: Bool) -> String? {
        guard playerRoute, deckID == approvedDeck, Self.isPagePicker(role: pickerRole, classes: classes),
              Self.closedPicker(classes: classes, expanded: expanded, currentCaption: currentCaption),
              selections.count == 1, let index = selections[0].position, let count = selections[0].count,
              index > 0, index <= count else { return nil }
        return String(index)
    }
}

/// These retained AX references and the picker cache are used only by SlidePositionReader's serial worker.
/// Every sample proves that the picker still belongs to the approved audience web area.
final class GoogleSlidePosition: @unchecked Sendable {
    private let web: AXUIElement
    private let deck: String
    private var picker: AXUIElement?

    init(web: AXUIElement, deck: String) { self.web = web; self.deck = deck }

    @MainActor func sample() async -> String? {
        await SlidePositionReader.sample { [self] in read() }
    }

    private func read() -> String? {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        guard let url = slideAttributes([kAXURLAttribute], of: web)?.first,
              let url = (url as? URL) ?? (url as? String).flatMap(URL.init(string:)),
              let page = GoogleSlidePage(url: url), page.playerRoute, page.deckID == deck else { return nil }
        if let picker, !belongsToWeb(picker, until: deadline) { self.picker = nil }
        if picker == nil { picker = findPicker(until: deadline) }
        guard let picker, ContinuousClock.now < deadline,
              let list = slideAttributes([kAXRoleAttribute, "AXDOMClassList", kAXExpandedAttribute, kAXSelectedChildrenAttribute,
                                     kAXChildrenAttribute], of: picker),
              let role = list[0] as? String, let classes = list[1] as? [String],
              GoogleSlidePage.isPagePicker(role: role, classes: classes) else { self.picker = nil; return nil }
        // Prefer the list's selected children. Some providers expose selection only on the direct option.
        let selected = list[3] as? [AXUIElement]
        guard let options = selected ?? (list[4] as? [AXUIElement]), options.count == 1, ContinuousClock.now < deadline,
              let option = slideAttributes([kAXParentAttribute, kAXSelectedAttribute, "AXARIAPosInSet", "AXARIASetSize",
                                       kAXRoleAttribute, "AXDOMClassList", kAXValueAttribute], of: options[0]),
              let parent = slideElement(option[0]), CFEqual(parent, picker),
              option[1] as? Bool != false, selected != nil || option[1] as? Bool == true,
              belongsToWeb(picker, until: deadline), ContinuousClock.now < deadline,
              let final = slideAttributes([kAXRoleAttribute, "AXDOMClassList", kAXExpandedAttribute], of: picker),
              let finalRole = final[0] as? String, let finalClasses = final[1] as? [String],
              GoogleSlidePage.isPagePicker(role: finalRole, classes: finalClasses) else { return nil }
        let position = option[2] as? Int
        let caption = GoogleSlidePage.isCurrentCaption(role: option[4] as? String, classes: option[5] as? [String] ?? [],
                                                      selected: option[1] as? Bool, value: option[6] as? String, position: position)
        guard GoogleSlidePage.closedPicker(classes: finalClasses, expanded: final[2] as? Bool, currentCaption: caption) else { return nil }
        return page.currentPosition(approvedDeck: deck, pickerRole: role, classes: classes, expanded: list[2] as? Bool,
                                    selections: [(position, option[3] as? Int)], currentCaption: caption)
    }

    private func belongsToWeb(_ picker: AXUIElement, until deadline: ContinuousClock.Instant) -> Bool {
        var node = picker
        for _ in 0..<24 {
            if CFEqual(node, web) { return true }
            guard ContinuousClock.now < deadline,
                  let info = slideAttributes([kAXRoleAttribute, "AXDOMClassList", kAXParentAttribute], of: node),
                  info[0] as? String != "AXWebArea", !Self.isNotes(info[1]),
                  let parent = slideElement(info[2]) else { return false }
            node = parent
        }
        return false
    }

    private func findPicker(until deadline: ContinuousClock.Instant) -> AXUIElement? {
        var queue = [web], next = 0
        while next < queue.count, next < 200, ContinuousClock.now < deadline {
            let node = queue[next]
            next += 1
            guard let info = slideAttributes([kAXRoleAttribute, "AXDOMClassList", kAXChildrenAttribute], of: node),
                  let role = info[0] as? String, !Self.isNotes(info[1]) else { continue }
            if GoogleSlidePage.isPagePicker(role: role, classes: info[1] as? [String] ?? []) { return node }
            if role == "AXWebArea" && !CFEqual(node, web) { continue }
            if [kAXStaticTextRole, kAXImageRole, "AXHeading", "AXLink", "AXCanvas"].contains(role) { continue }
            if let children = info[2] as? [AXUIElement] {
                // The player's navbar follows the artwork. Inspect its siblings before the slide's content.
                queue.append(contentsOf: children.reversed().prefix(max(0, 260 - queue.count)))
            }
        }
        return nil
    }

    private static func isNotes(_ value: AnyObject) -> Bool {
        (value as? [String])?.contains { $0.lowercased().contains("speakernotes") } == true
    }

}

/// Read-only AX handles. The caller samples the retained window on the serial position worker.
struct PowerPointAudienceLayout: @unchecked Sendable {
    private let app: AXUIElement
    private let window: AXUIElement

    init?(bundle: String?, title: String, app: AXUIElement, window: AXUIElement) {
        guard bundle == "com.microsoft.Powerpoint", NativeSlideShow.powerPointDeck(in: title) != nil else { return nil }
        self.app = app
        self.window = window
    }

    func ordinal(read: ([String], AXUIElement) -> [AnyObject]? = slideAttributes) -> Int32? {
        guard let focus = read([kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute], app),
              let focusedWindow = slideElement(focus[0]), CFEqual(focusedWindow, window), let layout = slideElement(focus[1]),
              let kind = read([kAXRoleAttribute, kAXWindowAttribute], layout), kind[0] as? String == "AXLayoutArea",
              let owner = slideElement(kind[1]), CFEqual(owner, window),
              let labels = read([kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute], layout) else { return nil }
        var result: Int32?
        for case let label as String in labels where label.hasPrefix("Slide ") {
            let rest = label.dropFirst(6), digits = rest.prefix { $0.isASCII && $0.isNumber }
            let suffix = rest.dropFirst(digits.count)
            guard digits.first != "0", let number = Int32(digits), number > 0,
                  suffix.hasPrefix(" – "), !suffix.dropFirst(3).isEmpty, result == nil || result == number else { return nil }
            result = number
        }
        return result
    }
}

private func slideElement(_ value: AnyObject) -> AXUIElement? {
    guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

private func slideAttributes(_ keys: [String], of node: AXUIElement) -> [AnyObject]? {
    AXUIElementSetMessagingTimeout(node, 0.08)
    var values: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &values)
    if status == .success, let items = values as? [AnyObject], items.count == keys.count { return items }
    guard status != .cannotComplete, status != .invalidUIElement else { return nil }
    // Some providers implement only individual reads. Keep missing attributes in their requested positions.
    var items = [AnyObject]()
    for key in keys {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(node, key as CFString, &value) {
        case .success: items.append(value ?? NSNull())
        case .attributeUnsupported, .noValue: items.append(NSNull())
        default: return nil
        }
    }
    return items
}

enum SlidePlayer {
    static let nativeBundles: Set<String> = ["com.apple.Keynote", "com.apple.iWork.Keynote", "com.microsoft.Powerpoint"]
    static let browserBundles: Set<String> = ["com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac",
        "org.mozilla.firefox", "com.brave.Browser", "org.chromium.Chromium", "company.thebrowser.Browser", "com.vivaldi.Vivaldi"]

    static func allowsForeground(_ pid: pid_t, player: pid_t, host: pid_t, initialHostHandoff: inout Bool) -> Bool {
        if initialHostHandoff, pid == host { return true }
        initialHostHandoff = false
        return pid == player
    }

    static func native(bundle: String, title: String, frame: CGRect, display: CGRect, hasDocument: Bool,
                       windowControls: Bool, editorUI: Bool, markers: [String], playbackName: String? = nil) -> Bool {
        guard nativeBundles.contains(bundle), frame.width >= 120, frame.height >= 100,
              display.insetBy(dx: -1, dy: -1).contains(frame), !editorUI else { return false }
        if bundle == "com.microsoft.Powerpoint", NativeSlideShow.powerPointDeck(in: title) != nil { return true }
        guard !hasDocument else { return false }
        let title = title.lowercased()
        guard !title.contains("presenter display"), !title.contains("presenter view"),
              !title.contains("speaker notes"), !title.hasPrefix("rehears") else { return false }
        let names = (markers + [title]).map { $0.lowercased() }
        if names.contains(where: { ["slideshow", "slide show", "keynote slideshow"].contains($0) }) ||
            [" — slideshow", " – slideshow", " - slideshow"].contains(where: title.hasSuffix) { return true }
        if let playbackName, NativeSlideShow.sameName(title, playbackName.lowercased()) { return true }
        // Fullscreen editors retain their document or editing controls. The detached audience window can be untitled.
        return !windowControls && abs(display.width - frame.width) <= 2 && abs(display.height - frame.height) <= 2
    }

    static func presenter(bundle: String, title: String, audienceTitle: String) -> Bool {
        if bundle == "com.microsoft.Powerpoint" {
            guard let deck = NativeSlideShow.powerPointDeck(in: audienceTitle),
                  let presenterDeck = NativeSlideShow.powerPointDeck(in: title, player: "powerpoint presenter view") else { return false }
            return NativeSlideShow.sameName(deck, presenterDeck)
        }
        return ["com.apple.Keynote", "com.apple.iWork.Keynote"].contains(bundle)
            && ["presenter display", "presenter view"].contains(title.lowercased())
    }

    static func unsafeFocus(role: String, subrole: String, editable: Bool) -> Bool {
        editable || ["AXTextField", "AXTextArea", "AXComboBox", "AXSheet", "AXDialog", "AXMenu", "AXMenuItem",
                     "AXPopUpButton", "AXSlider", "AXSpinButton"].contains(role) ||
            ["AXSecureTextField", "AXSearchField", "AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(subrole)
    }

    static func isGooglePlayerMarker(_ labels: [String]) -> Bool {
        labels.contains { label in
            let name = label.lowercased()
            return name.hasPrefix("punch-viewer-") && !name.contains("speakernotes") ||
                ["slideshow", "slide show", "slide presentation"].contains(name)
        }
    }

    static func navigationDirection(labels: [String], playerRoute: Bool, playerAncestor: Bool) -> SlideDirection? {
        guard let direction = browserButton(labels: labels) else { return nil }
        let googleClass = direction == .previous ? "punch-viewer-navbar-prev" : "punch-viewer-navbar-next"
        return playerRoute || playerAncestor || labels.contains(googleClass) ? direction : nil
    }

    static func browserButton(labels: [String]) -> SlideDirection? {
        var found = Set<SlideDirection>()
        for label in labels {
            let name = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            for direction in [SlideDirection.previous, .next] {
                let word = direction.rawValue
                if name == word || name == word + " slide" || name.hasPrefix(word + " (") ||
                    name.hasPrefix(word + " slide (") || name == "go to " + word + " slide" ||
                    name == (direction == .previous ? "punch-viewer-navbar-prev" : "punch-viewer-navbar-next") ||
                    name.hasSuffix(direction == .previous ? "(←)" : "(→)") {
                    found.insert(direction)
                }
            }
        }
        return found.count == 1 ? found.first : nil
    }

}
