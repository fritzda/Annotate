import AppKit
import Carbon

@main @MainActor
enum SlideControlChecks {
    static func main() async throws {
        let epoch = UUID(), grant = UUID()
        var session = SlideSession()
        let first = SlideStep(grant: grant, sequence: 1, direction: .next)
        let bytes = try JSONEncoder().encode(first)
        precondition(SlideStep.read(bytes) == first)
        for value in ["right", "command", "escape", "next,next"] {
            precondition(SlideStep.read(Data(String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: "next", with: value).utf8)) == nil)
        }
        precondition(SlideStep.read(bytes + Data(repeating: 32, count: 512)) == nil)
        precondition(!session.accept(first, epoch: epoch, now: 10))
        session.arm(grant, epoch: epoch)
        precondition(!session.accept(first, epoch: UUID(), now: 10))
        precondition(!session.accept(SlideStep(grant: UUID(), sequence: 1, direction: .next), epoch: epoch, now: 10))
        precondition(session.accept(first, epoch: epoch, now: 10))
        precondition(!session.accept(first, epoch: epoch, now: 10))
        for seq in 2...8 {
            precondition(session.accept(SlideStep(grant: grant, sequence: UInt64(seq), direction: .previous), epoch: epoch, now: 10))
        }
        let excess = SlideStep(grant: grant, sequence: 9, direction: .previous)
        precondition(!session.accept(excess, epoch: epoch, now: 10) && !session.accept(excess, epoch: epoch, now: 11))
        session.disarm()
        precondition(!session.accept(SlideStep(grant: grant, sequence: 10, direction: .next), epoch: epoch, now: 11))
        try checkGooglePlayers()
        checkNativePlayers()
        checkCommands()
        try checkHostPlayback()
        try await checkAutomationConsent()
        print("PASS slide grant, epoch, replay and rate bounds; Google Slides URLs and focused player controls; native player windows and document-addressed previous/next Apple events")
    }

    private static func checkAutomationConsent() async throws {
        let consent = SlideAutomationConsent()
        @MainActor final class Settings {
            var prompts = 0
            var allowed = false
            var resultAfterPrompt = false
            func determine(_ prompt: Bool) async -> OSStatus {
                if prompt {
                    prompts += 1
                    try? await Task.sleep(for: .milliseconds(40))
                    allowed = resultAfterPrompt
                }
                return allowed ? noErr : OSStatus(errAEEventWouldRequireUserConsent)
            }
        }
        let settings = Settings()
        func allowedToControl(_ bundle: String) async -> Bool {
            do { try await consent.authorize(bundle, determine: settings.determine); return true }
            catch { return false }
        }
        async let first = allowedToControl("com.microsoft.Powerpoint")
        async let second = allowedToControl("com.microsoft.Powerpoint")
        let outcomes = await [first, second]
        precondition(outcomes == [false, false] && settings.prompts == 1, "Overlapping requests must share a single permission prompt")
        let again = await allowedToControl("com.microsoft.Powerpoint")
        precondition(!again && settings.prompts == 1, "Retry must not keep prompting after refusal")
        settings.allowed = true
        let restored = await allowedToControl("com.microsoft.Powerpoint")
        precondition(restored && settings.prompts == 1, "A change in System Settings must take effect without another prompt")
        settings.allowed = false
        settings.resultAfterPrompt = true
        async let keynote = allowedToControl("com.apple.iWork.Keynote")
        async let concurrentKeynote = allowedToControl("com.apple.iWork.Keynote")
        let permitted = await [keynote, concurrentKeynote]
        precondition(permitted == [true, true] && settings.prompts == 2, "Each native presentation app has its own permission")
    }

    private static func checkGooglePlayers() throws {
        let base = "https://docs.google.com"
        let regular = ["d/Deck_123/present?slide=id.g7", "d/Deck_123/preview#slide=id.p",
                       "u/0/d/Deck_123/present", "d/Deck_123/embed?start=false",
                       "d/Deck_123/pub?delayms=3000", "d/e/Deck_123/pubembed", "d/e/Deck_123/pub"]
        for path in regular {
            guard let page = GoogleSlidePage(url: URL(string: base + "/presentation/" + path)!) else {
                preconditionFailure("Missing Google Slides player route \(path)")
            }
            precondition(page.deckID == "Deck_123" && page.playerRoute)
        }
        let workspace = GoogleSlidePage(url: URL(string: base + "/a/example.org/presentation/d/Deck_123/present")!)
        precondition(workspace?.playerRoute == true)
        let editing = GoogleSlidePage(url: URL(string: base + "/presentation/d/Deck_123/edit#slide=id.g7")!)
        precondition(editing?.deckID == "Deck_123" && editing?.playerRoute == false)
        for url in ["https://docs.google.com.evil.example/presentation/d/Deck/present",
                    "https://docs.google.com@unrelated.example/presentation/d/Deck/present",
                    "https://example.com/?next=https://docs.google.com/presentation/d/Deck/present",
                    "http://docs.google.com/presentation/d/Deck/present", "https://docs.google.com:8080/presentation/d/Deck/present",
                    base + "/document/d/Deck/present", base + "/presentation/d/Deck/edit/extra",
                    base + "/presentation/d/Deck/copy", base + "/presentation/d//present",
                    base + "/presentation/d/Deck%2Fedit/present", base + "/presentation/d/e/Deck/edit"] {
            precondition(GoogleSlidePage(url: URL(string: url)!) == nil, url)
        }
        precondition(SlidePlayer.browserButton(labels: ["Previous (Left arrow)"]) == .previous)
        precondition(SlidePlayer.browserButton(labels: ["Next slide"]) == .next)
        precondition(SlidePlayer.browserButton(labels: ["Précédente (←)"]) == .previous)
        precondition(SlidePlayer.browserButton(labels: ["punch-viewer-navbar-next"]) == .next)
        precondition(SlidePlayer.browserButton(labels: ["punch-viewer-navbar-prev"]) == .previous)
        precondition(SlidePlayer.navigationDirection(labels: ["Précédente (←)"], playerRoute: true, playerAncestor: false) == .previous)
        precondition(SlidePlayer.navigationDirection(labels: ["Previous (Left arrow)"], playerRoute: true, playerAncestor: false) == .previous)
        precondition(SlidePlayer.navigationDirection(labels: ["Next slide"], playerRoute: false, playerAncestor: false) == nil)
        precondition(SlidePlayer.navigationDirection(labels: ["Next slide"], playerRoute: false, playerAncestor: true) == .next)
        precondition(SlidePlayer.browserButton(labels: ["Next tab"]) == nil)
        precondition(SlidePlayer.browserButton(labels: ["Previous slide", "Next slide"]) == nil)
        precondition(SlidePlayer.isGooglePlayerMarker(["punch-viewer-navbar"]))
        precondition(!SlidePlayer.isGooglePlayerMarker(["Slideshow button", "punch-editor-page"]))
    }

    private static func checkNativePlayers() {
        var initialHostControls = true
        precondition(SlidePlayer.allowsForeground(11, player: 12, host: 11, initialHostHandoff: &initialHostControls))
        precondition(SlidePlayer.allowsForeground(12, player: 12, host: 11, initialHostHandoff: &initialHostControls))
        precondition(!SlidePlayer.allowsForeground(11, player: 12, host: 11, initialHostHandoff: &initialHostControls))
        initialHostControls = true
        precondition(!SlidePlayer.allowsForeground(99, player: 12, host: 11, initialHostHandoff: &initialHostControls))
        precondition(!SlidePlayer.allowsForeground(11, player: 12, host: 11, initialHostHandoff: &initialHostControls))
        let display = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let window = display.insetBy(dx: 70, dy: 56)
        func native(_ bundle: String, _ title: String, frame: CGRect = window, document: Bool = false,
                    controls: Bool = true, editor: Bool = false, markers: [String] = []) -> Bool {
            SlidePlayer.native(bundle: bundle, title: title, frame: frame, display: display,
                               hasDocument: document, windowControls: controls, editorUI: editor, markers: markers)
        }
        let keynote = "com.apple.iWork.Keynote", ppt = "com.microsoft.Powerpoint"
        for dash in ["-", "–", "—"] {
            let title = "PowerPoint Slide Show \(dash) [Quarterly Workshop]"
            precondition(native(ppt, title))
            precondition(NativeSlideShow.powerPointDeck(in: title) == "Quarterly Workshop")
        }
        precondition(NativeSlideShow.powerPointDeck(in: "Quarterly Workshop – PowerPoint") == nil)
        precondition(NativeSlideShow.powerPointDeck(in: "PowerPoint Slide Show – []") == nil)
        let audience = "PowerPoint Slide Show – [Workshop]"
        precondition(native(ppt, audience, document: true))
        precondition(!native(ppt, audience, document: true, editor: true))
        precondition(SlidePlayer.presenter(bundle: ppt, title: "PowerPoint Presenter View – [Workshop.pptx]", audienceTitle: audience))
        precondition(!SlidePlayer.presenter(bundle: ppt, title: "PowerPoint Presenter View – [Other]", audienceTitle: audience))
        precondition(!SlidePlayer.presenter(bundle: ppt, title: "Workshop", audienceTitle: audience))
        precondition(SlidePlayer.presenter(bundle: keynote, title: "Presenter Display", audienceTitle: "Workshop"))
        precondition(!SlidePlayer.presenter(bundle: keynote, title: "Presenter Display Notes", audienceTitle: "Workshop"))
        precondition(native("com.apple.Keynote", "Quarterly Workshop", frame: display, controls: false))
        precondition(native(keynote, "Quarterly Workshop", frame: display, controls: false))
        precondition(native(keynote, "Quarterly Workshop", markers: ["Slideshow"]))
        precondition(!native(ppt, "Quarterly Workshop", document: true, editor: true))
        precondition(!native(keynote, "Quarterly Workshop", frame: display, document: true, editor: true))
        precondition(!native(keynote, "Presenter Display", frame: display, controls: false))
        precondition(!native(keynote, "Quarterly Workshop", frame: display, controls: false, editor: true))
        precondition(!native(keynote, "PowerPoint Slide Show - [Deck]", frame: window))
        precondition(!native(ppt, "PowerPoint Slide Show - [Deck]", frame: window.offsetBy(dx: 900, dy: 0)))
        precondition(!native("com.apple.TextEdit", "Slideshow", frame: display, controls: false))
        precondition(!native("com.apple.systempreferences", "Slideshow", frame: display, controls: false))
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSheet", "AXDialog", "AXMenu"] {
            precondition(SlidePlayer.unsafeFocus(role: role, subrole: "", editable: false), role)
        }
        precondition(SlidePlayer.unsafeFocus(role: "AXGroup", subrole: "AXSecureTextField", editable: false))
        precondition(SlidePlayer.unsafeFocus(role: "AXGroup", subrole: "", editable: true))
        precondition(!SlidePlayer.unsafeFocus(role: "AXWebArea", subrole: "", editable: false))
    }

    private static func checkHostPlayback() throws {
        let show = NativeSlideShow.object("pSSw", form: formAbsolutePosition, key: NSAppleEventDescriptor(int32: 1))
        for (active, handoff, position, accepts) in [(true, false, 0, true), (false, false, 2, false),
                                                     (false, true, 0, false), (false, true, 2, true)] {
            var askedPosition = false
            do {
                try NativeSlideShow.verifyPowerPointPlayback(show, namedHandoff: handoff) { term, object in
                    if term == "Actv" {
                        precondition(object.data == show.data)
                        return NSAppleEventDescriptor(boolean: active)
                    }
                    precondition(term == "ScSp" && object.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == NativeSlideShow.code("PSSv"))
                    precondition(object.forKeyword(AEKeyword(keyAEContainer))?.data == show.data)
                    askedPosition = true
                    return NSAppleEventDescriptor(int32: Int32(position))
                }
                precondition(accepts)
            } catch let refusal as SlideApprovalFailure {
                precondition(!accepts && refusal.status == .nativeInactive)
            }
            precondition(askedPosition == (!active && handoff))
        }
    }

    private static func checkCommands() {
        let deck = NativeSlideShow.object("docu", form: formUniqueID, key: NSAppleEventDescriptor(string: "fixture-deck"))
        for player in [NativeSlideShow.Player.keynote, .powerPoint] {
            for direction in [SlideDirection.previous, .next] {
                let event = NativeSlideShow.navigation(player, direction, pid: 423, document: deck)
                let next = direction == .next
                precondition(event.eventClass == NativeSlideShow.code(player == .keynote ? "Kntc" : "sPPT"))
                if player == .keynote {
                    precondition(event.eventID == NativeSlideShow.code(next ? "steF" : "steB"))
                    precondition(event.attributeDescriptor(forKeyword: AEKeyword(keySubjectAttr))?.data == deck.data)
                    precondition(event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) == nil)
                } else {
                    precondition(event.eventID == NativeSlideShow.code(next ? "SnxS" : "SpvS"))
                    let view = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
                    let window = view.forKeyword(AEKeyword(keyAEContainer))!
                    precondition(view.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == NativeSlideShow.code("PSSv"))
                    precondition(window.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == NativeSlideShow.code("pSSw"))
                    precondition(window.forKeyword(AEKeyword(keyAEContainer))?.data == deck.data)
                }
            }
        }
    }
}
