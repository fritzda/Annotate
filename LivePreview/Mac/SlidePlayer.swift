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
