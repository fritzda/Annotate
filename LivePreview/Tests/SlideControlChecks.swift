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
        checkGooglePositions()
        checkNativePlayers()
        checkCommands()
        try checkHostPlayback()
        checkNativePositions()
        checkPowerPointAudienceLayout()
        checkPowerPointBoundObservation()
        await checkPositionWorker()
        try await checkAutomationConsent()
        print("PASS slide grants, player-scoped Google and native slide positions, bounded observation, and document-addressed navigation")
    }

    private static func checkPositionWorker() async {
        let started = AsyncStream<Void>.makeStream()
        let finish = DispatchSemaphore(value: 0)
        let oldGrant = Task {
            await SlidePositionReader.sample {
                precondition(!Thread.isMainThread, "An unresponsive player must leave the Mac UI responsive")
                started.continuation.yield()
                precondition(finish.wait(timeout: .now() + 5) == .success)
                return "old"
            }
        }
        for await _ in started.stream { break }
        let overlapping: String? = await SlidePositionReader.sample { preconditionFailure("Do not queue reads from a replaced grant") }
        precondition(overlapping == nil)
        oldGrant.cancel()
        finish.signal()
        let stale = await oldGrant.value
        let current = await SlidePositionReader.sample { "current" }
        precondition(stale == nil && current == "current")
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

    private static func checkGooglePositions() {
        let player = GoogleSlidePage(url: URL(string: "https://docs.google.com/presentation/d/Deck/present?slide=id.launch")!)!
        let editor = GoogleSlidePage(url: URL(string: "https://docs.google.com/presentation/d/Deck/edit#slide=id.new")!)!
        func sample(_ selected: [(Int?, Int?)], page: GoogleSlidePage = player, deck: String = "Deck",
                    role: String = "AXList", classes: [String] = ["punch-viewer-navbar-page", "docs-material-menu-button-flat-default"], expanded: Bool? = false,
                    currentCaption: Bool = false) -> String? {
            page.currentPosition(approvedDeck: deck, pickerRole: role, classes: classes, expanded: expanded,
                                 selections: selected, currentCaption: currentCaption)
        }
        // The public /present and /pub viewers exposed this closed listbox and selected option.
        for page in [1, 1, 2, 1] {
            precondition(sample([(page, 5)]) == String(page), "The audience picker tracks the displayed page on the same launch URL")
        }
        precondition(sample([]) == nil && sample([(nil, 5)]) == nil)
        precondition(sample([(1, 5), (2, 5)]) == nil)
        precondition(sample([(2, 5)], expanded: true) == nil && sample([(2, 5)], expanded: nil) == nil)
        let captionClass = ["goog-inline-block", "docs-material-menu-button-flat-default-caption"]
        func caption(_ role: String = "AXStaticText", classes: [String] = captionClass, selected: Bool? = true, value: String = "2") -> Bool {
            GoogleSlidePage.isCurrentCaption(role: role, classes: classes, selected: selected, value: value, position: 2)
        }
        precondition(sample([(2, 5)], expanded: nil, currentCaption: caption()) == "2", "Chrome omits AXExpanded on its real current-page caption")
        precondition(sample([(2, 5)], expanded: true, currentCaption: caption()) == nil)
        let open = ["punch-viewer-navbar-page", "docs-material-menu-button-flat-default", "docs-material-menu-button-flat-default-open"]
        precondition(sample([(2, 5)], classes: open, expanded: nil, currentCaption: caption()) == nil)
        precondition(!caption("AXMenuItem") && !caption(classes: ["goog-menuitem-highlight"]) && !caption(selected: false))
        precondition(!caption(value: "1") && !caption(value: "Slide 2"))
        precondition(sample([(0, 5)]) == nil && sample([(6, 5)]) == nil && sample([(1, nil)]) == nil)
        precondition(sample([(1, 5)], deck: "Other") == nil && sample([(2, 5)], page: editor) == nil)
        precondition(sample([(1, 5)], role: "AXStaticText") == nil && sample([(1, 5)], classes: ["Open the slide picker"]) == nil)
        precondition(sample([(1, 5)], classes: ["punch-viewer-speakernotes-page-control-panel"]) == nil)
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

    private static func checkNativePositions() {
        let deck = NativeSlideShow.object("docu", form: formUniqueID, key: NSAppleEventDescriptor(string: "fixture"))
        let slideOwner = NativeSlideShow.object("pptP", form: formName, key: NSAppleEventDescriptor(string: "displayed slide's deck"))
        let displayed = NativeSlideShow.object("pSLD", form: formAbsolutePosition, key: NSAppleEventDescriptor(int32: 1), of: slideOwner)
        func property(_ specifier: NSAppleEventDescriptor, _ code: String) -> NSAppleEventDescriptor? {
            guard specifier.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == NativeSlideShow.code(code) else { return nil }
            return specifier.forKeyword(AEKeyword(keyAEContainer))
        }
        for player in [NativeSlideShow.Player.keynote, .powerPoint] {
            var value = NSAppleEventDescriptor(int32: 21)
            var playing = true, replaced = false, changesDuringRead = false, embedded = false, ownerChanges = false
            var showPosition: Int32 = 1
            var noSlideReference = false, malformedReference = false
            func sample(hostHandoff: Bool = false, layoutOrdinal: Int32? = nil) -> String? {
                var sawPosition = false
                func get(_ term: String, _ owner: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
                    switch (player, term) {
                    case (.powerPoint, "Actv"):
                        precondition(property(owner, "pSSw")?.data == deck.data)
                        return NSAppleEventDescriptor(boolean: playing)
                    case (.powerPoint, "ScSp"):
                        // Playback permission behind the host can depend on show position. It is not a page ID.
                        if layoutOrdinal != nil { sawPosition = true }
                        return NSAppleEventDescriptor(int32: showPosition)
                    case (.powerPoint, "fNam"):
                        if owner.data == slideOwner.data {
                            return NSAppleEventDescriptor(string: embedded || ownerChanges && sawPosition ? "embedded" : "fixture")
                        }
                        if owner.data != deck.data {
                            let firstShow = property(owner, "pptP")
                            precondition(firstShow?.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue == NativeSlideShow.code("pSSw"))
                            precondition(firstShow?.forKeyword(AEKeyword(keyAEKeyData))?.int32Value == 1)
                        }
                    case (.keynote, "Plng"):
                        precondition(owner.descriptorType == typeNull)
                        return NSAppleEventDescriptor(boolean: playing)
                    case (.keynote, "ID  "):
                        precondition(owner.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue == NativeSlideShow.code("docu"))
                        precondition(owner.forKeyword(AEKeyword(keyAEKeyData))?.int32Value == 1)
                    case (.powerPoint, "pSLD"):
                        precondition(property(owner, "PSSv").flatMap { property($0, "pSSw") }?.data == deck.data)
                        if noSlideReference { throw NativeSlideShow.Failure.system(-1728) }
                        if malformedReference { return NSAppleEventDescriptor(string: "slide") }
                        return displayed
                    case (.powerPoint, "SlID"):
                        precondition(owner.data == displayed.data)
                        sawPosition = true
                        return value
                    case (.keynote, "KSdN"):
                        precondition(property(owner, "crsl")?.data == deck.data)
                        sawPosition = true
                        return value
                    default: preconditionFailure("Unexpected player property \(term)")
                    }
                    return NSAppleEventDescriptor(string: replaced || changesDuringRead && sawPosition ? "other" : "fixture")
                }
                if let layoutOrdinal {
                    return NativeSlideShow.powerPointPosition(NativeSlidePositionSource(), document: deck, identity: "fixture",
                                                              hostHandoff: hostHandoff, audienceOrdinal: { layoutOrdinal }, get: get)?.position
                }
                return try? NativeSlideShow.readPosition(player, document: deck, identity: "fixture", hostHandoff: hostHandoff, get: get)
            }
            precondition(sample() == "21", "The playing slide in the approved document supplies its position")
            showPosition = 2
            precondition(sample() == "21", "An animation/build stays on its slide")
            value = NSAppleEventDescriptor(int32: 39)
            precondition(sample() == "39")
            value = NSAppleEventDescriptor(int32: 21)
            precondition(sample() == "21", "Going back reports the original slide")
            replaced = true
            precondition(sample() == nil, "Slide IDs and numbers repeat across decks")
            replaced = false
            changesDuringRead = true
            precondition(sample() == nil, "Discard a reply if the playing document changed during a read")
            changesDuringRead = false
            if player == .powerPoint {
                precondition(sample(layoutOrdinal: 2) == "2" && sample(layoutOrdinal: 1) == nil)
                noSlideReference = true
                precondition(sample(layoutOrdinal: 2) == "2" && sample() == nil)
                noSlideReference = false
                malformedReference = true
                precondition(sample(layoutOrdinal: 2) == "2" && sample() == nil, "An opaque scripting reference does not override a bound AX ordinal")
                malformedReference = false
                embedded = true
                precondition(sample() == nil && sample(layoutOrdinal: 2) == nil, "An embedded slideshow can reuse the approved deck's numbers")
                embedded = false
                ownerChanges = true
                precondition(sample() == nil, "The displayed slide's own document can change while the same window is playing")
                ownerChanges = false
                changesDuringRead = true
                precondition(sample(layoutOrdinal: 2) == nil)
                changesDuringRead = false
            }
            playing = false
            precondition(sample() == nil, "A selected slide in an editor is not a playing slide")
            if player == .powerPoint {
                precondition(sample(hostHandoff: true) == "21")
                showPosition = 3
                precondition(sample(hostHandoff: true) == "21")
            }
            playing = true
            for invalid in [NSAppleEventDescriptor(int32: 0), NSAppleEventDescriptor(int32: -1),
                            NSAppleEventDescriptor(boolean: true), NSAppleEventDescriptor(string: "39"), .null()] {
                value = invalid
                precondition(sample() == nil, "A missing or malformed player property is unobservable")
            }
        }
    }

    private static func checkPowerPointAudienceLayout() {
        let app = AXUIElementCreateApplication(41_001), window = AXUIElementCreateApplication(41_002)
        let layout = AXUIElementCreateApplication(41_003), other = AXUIElementCreateApplication(41_004)
        let title = "PowerPoint Slide Show – [Workshop]"
        let reader = PowerPointAudienceLayout(bundle: "com.microsoft.Powerpoint", title: title, app: app, window: window)!
        precondition(PowerPointAudienceLayout(bundle: "com.microsoft.Powerpoint", title: "Workshop – PowerPoint", app: app, window: window) == nil)
        precondition(PowerPointAudienceLayout(bundle: "com.apple.iWork.Keynote", title: title, app: app, window: window) == nil)
        func ordinal(_ labels: [String], role: String = "AXLayoutArea", focus: AXUIElement = window, owner: AXUIElement = window) -> Int32? {
            reader.ordinal { keys, node in
                if CFEqual(app, node) { return [focus, layout] }
                precondition(CFEqual(layout, node))
                if keys.contains(kAXRoleAttribute) { return [role as NSString, owner] }
                precondition(CFEqual(focus, window) && CFEqual(owner, window) && role == "AXLayoutArea",
                             "Read labels only from the focused layout owned by this audience window")
                return labels.map { $0 as NSString }
            }
        }
        let one = "Slide 1 – One — slide control fixture", two = "Slide 2 – Two — slide control fixture"
        precondition(ordinal([one, "", ""]) == 1 && ordinal(["", two, ""]) == 2 && ordinal(["", "", one]) == 1)
        precondition(ordinal(["Slide 1 – Changed title during an animation", "", ""]) == 1)
        precondition(ordinal([one, one, ""]) == 1 && ordinal([one, two, ""]) == nil)
        for label in ["Slide Editor Pane, Slide 1 of 2 Slides", "Next Slide 1 – One", "Slide 0 – One", "Slide 01 – One",
                      "Slide 3 of 5", "Slide 99999999999 – One", "Slide 3 – ", "Slide 1.2 – Build", ""] {
            precondition(ordinal([label, "", ""]) == nil)
        }
        precondition(ordinal([one, "", ""], role: "AXTextArea") == nil)
        precondition(ordinal([one, "", ""], focus: other) == nil && ordinal([one, "", ""], owner: other) == nil)
        var source = NativeSlidePositionSource()
        func choose(_ ordinal: String?, _ id: String?) -> String? { source.accept(source.read(layout: { ordinal }, scripted: { id })) }
        precondition(choose(nil, nil) == nil && choose("1", "256") == "1")
        precondition(choose(nil, "256") == nil && choose("2", "880") == "2" && choose("1", "256") == "1")
        source = NativeSlidePositionSource()
        precondition(choose(nil, "256") == "256" && choose("1", nil) == nil && choose("2", "880") == "880")
    }

    private static func checkPowerPointBoundObservation() {
        // The physical .ppsx had slide IDs 256/257. Its approved layout area showed ordinals 1/2/1.
        let pinned = NativeSlideShow.object("pptP", form: formName, key: NSAppleEventDescriptor(string: "fixture.ppsx"))
        let slideOwner = NativeSlideShow.object("pptP", form: formName, key: NSAppleEventDescriptor(string: "displayed-owner"))
        let slide = NativeSlideShow.object("pSLD", form: formAbsolutePosition, key: NSAppleEventDescriptor(int32: 1), of: slideOwner)
        var layout: Int32? = 1, position: Int32? = 1
        var automation = false, pinnedPath = "fixture", firstShowPath = "fixture", slidePath: String?, stale = false
        var malformedFirstShowPath = false
        var source = NativeSlidePositionSource()
        func sample() -> String? {
            var reads = 0
            let observation = NativeSlideShow.powerPointPosition(source, document: pinned, identity: "fixture", hostHandoff: false) {
                reads += 1
                return stale && reads > 1 ? 2 : layout
            } get: { term, owner in
                guard automation else { throw NativeSlideShow.Failure.uncertain }
                if term == "fNam" {
                    if owner.data == pinned.data { return NSAppleEventDescriptor(string: pinnedPath) }
                    if owner.data == slideOwner.data, let slidePath { return NSAppleEventDescriptor(string: slidePath) }
                    let show = owner.forKeyword(AEKeyword(keyAEContainer))
                    if owner.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == NativeSlideShow.code("pptP"),
                       show?.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue == NativeSlideShow.code("pSSw"),
                       show?.forKeyword(AEKeyword(keyAEKeyData))?.int32Value == 1 {
                        return malformedFirstShowPath ? NSAppleEventDescriptor(int32: 8) : NSAppleEventDescriptor(string: firstShowPath)
                    }
                    throw NativeSlideShow.Failure.system(-1728)
                }
                if term == "Actv" { return NSAppleEventDescriptor(boolean: true) }
                if term == "ScSp", let position { return NSAppleEventDescriptor(int32: position) }
                if term == "pSLD", slidePath != nil { return slide }
                throw NativeSlideShow.Failure.system(-1728)
            }
            return source.accept(observation)
        }
        precondition(sample() == "1", "A bound audience label remains evidence when optional Apple events time out")
        layout = 0
        precondition(sample() == nil, "No physical slide has a zero ordinal")
        layout = 2
        precondition(sample() == "2")
        layout = 1
        precondition(sample() == "1")
        stale = true
        precondition(sample() == nil, "The same physical layout ordinal must bracket the read")
        stale = false
        automation = true
        position = 2
        precondition(sample() == nil, "Two known, disagreeing positions cannot clear ink")
        position = 1
        precondition(sample() == "1", "Speculative nested getters are unnecessary for a bound ordinal")
        malformedFirstShowPath = true
        precondition(sample() == "1", "A coerced integer cannot identify a foreign document")
        malformedFirstShowPath = false
        for sourceOfConflict in 0...2 {
            pinnedPath = sourceOfConflict == 0 ? "other" : "fixture"
            firstShowPath = sourceOfConflict == 1 ? "other" : "fixture"
            slidePath = sourceOfConflict == 2 ? "embedded" : nil
            precondition(sample() == nil)
        }
        pinnedPath = "fixture"
        firstShowPath = "fixture"
        slidePath = nil
        layout = nil
        precondition(sample() == nil, "A grant that selected the layout keeps that source")
        source = NativeSlidePositionSource()
        precondition(sample() == "1", "A verified active show supplies its own position when the audience label is absent")
        position = 2
        precondition(sample() == "2")
        automation = false
        layout = 1
        precondition(sample() == nil, "A grant using the show position keeps its source through an outage")
    }
}
