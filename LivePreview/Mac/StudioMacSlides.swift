import AppKit
import ApplicationServices

@MainActor
final class StudioMacSlides: NSObject, LiveStudioMacFeature, NSMenuItemValidation {
    private unowned let studio: LiveStudioMac
    private let directHost: () -> Bool
    private let permitted: () -> Bool
    private let requestPermission: () -> Void
    private let supportedFrontmost: @MainActor () -> Bool
    private let displayBounds: @MainActor () -> CGRect?
    private let capture: @MainActor (CGRect) async throws -> (any SlideControllingWindow)?
    private let choices: @MainActor (CGRect) -> [SlideApprovalChoice]
    private let presentChoices: @MainActor (NSButton, NSMenu) -> Void
    private var requestedEpoch: UUID?
    private var stoppedShare: UUID?
    private var waitingForForeground: Scope?
    private var foregroundRetry: Task<Void, Never>?
    private var choiceID: UUID?
    private var session = SlideSession()
    private struct Scope: Equatable {
        let share: UUID?
        let epoch: UUID
        let display: CGRect
    }
    private struct Approval {
        let window: any SlideControllingWindow
        let scope: Scope
        let paired: Bool
    }
    private var approval: Approval?
    private var status: SlideAccess = .awaitingMac
    private var statusDetail: String?
    private var arming: Task<Void, Never>?
    private var armID: UUID?
    private var watch: Task<Void, Never>?
    private(set) lazy var approvalButton: NSButton = {
        let button = NSButton(title: "Allow iPad Slide Control…", target: self, action: #selector(pickSlideshow))
        button.identifier = NSUserInterfaceItemIdentifier("studio.slideApproval")
        button.isHidden = true
        return button
    }()

    private struct LocalChoice {
        let id: UUID
        let scope: Scope
        let option: SlideApprovalChoice
    }

    private enum Source {
        case paired, localMenu, localChoice(SlideApprovalChoice)
        var isPaired: Bool { if case .paired = self { true } else { false } }
    }

    convenience init(studio: LiveStudioMac) {
        self.init(studio: studio, directHost: { Bundle.main.object(forInfoDictionaryKey: "AnnotateDirectCableHost") as? Bool == true },
                  permitted: { AXIsProcessTrusted() }, requestPermission: { [weak studio] in studio?.host.requestControlAccessibility() },
                  capture: SlideWindow.capture(in:))
    }

    init(studio: LiveStudioMac, directHost: @escaping () -> Bool, permitted: @escaping () -> Bool,
         requestPermission: @escaping () -> Void, capture: @escaping @MainActor (CGRect) async throws -> (any SlideControllingWindow)?,
         supportedFrontmost: @escaping @MainActor () -> Bool = SlideWindow.hasSupportedFrontmost,
         displayBounds: (@MainActor () -> CGRect?)? = nil,
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
         choices: @escaping @MainActor (CGRect) -> [SlideApprovalChoice] = SlideWindow.choices(in:),
         presentChoices: @escaping @MainActor (NSButton, NSMenu) -> Void = { button, menu in
             menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.maxY + 4), in: button)
         }) {
        self.studio = studio
        self.directHost = directHost
        self.permitted = permitted
        self.requestPermission = requestPermission
        self.supportedFrontmost = supportedFrontmost
        self.displayBounds = displayBounds ?? { [weak studio] in
            guard let screen = studio?.host.activeScreen, let display = HostDisplayGrant.screenID(screen) else { return nil }
            return CGDisplayBounds(display)
        }
        self.capture = capture
        self.choices = choices
        self.presentChoices = presentChoices
        super.init()
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Allow iPad Slide Control", action: #selector(toggle), keyEquivalent: "")
        item.target = self
        return [item]
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let choice = item.representedObject as? LocalChoice {
            return choice.id == choiceID && liveScope == choice.scope && studio.host.pairedSlidesAllowed != false
        }
        item.state = canStop ? .on : .off
        item.title = canStop ? "Stop iPad Slide Control" : "Allow iPad Slide Control"
        return studio.link != nil && studio.host.cursorDisplayEpoch != nil && studio.host.pairedSlidesAllowed != false
    }

    private var canStop: Bool { approval != nil || arming != nil || waitingForForeground != nil }
    private var stoppedLocally: Bool { stoppedShare != nil && stoppedShare == studio.host.pairedControlShareID }

    /// Only the Mac user can choose among windows or resume a share they stopped locally.
    private func localScope() -> Scope? {
        if canStop {
            stoppedShare = studio.host.pairedControlShareID
            disarm(.stopped)
            return nil
        }
        guard let scope = liveScope else { disarm(.resumeVideo); return nil }
        guard studio.host.pairedSlidesAllowed != false else { disarm(.stopped); return nil }
        guard directHost() else { disarm(.directHost); return nil }
        guard permitted() else { disarm(.accessibility); requestPermission(); return nil }
        stoppedShare = nil
        return scope
    }

    @objc private func pickSlideshow() {
        guard let scope = localScope() else { return }
        showChoices(in: scope)
    }

    private func showChoices(in scope: Scope) {
        let options = choices(scope.display)
        guard !options.isEmpty else { disarm(.unsupported); return }
        let menu = NSMenu()
        let id = UUID()
        choiceID = id
        for option in options {
            let item = menu.addItem(withTitle: option.title, action: #selector(selectSlideshow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LocalChoice(id: id, scope: scope, option: option)
        }
        report(.awaitingMac)
        presentChoices(approvalButton, menu)
    }

    @objc private func selectSlideshow(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? LocalChoice, choice.id == choiceID,
              liveScope == choice.scope, permitted(), studio.host.pairedSlidesAllowed != false else { return }
        choiceID = nil
        arm(choice.scope, source: .localChoice(choice.option))
    }

    @objc private func toggle() {
        guard let scope = localScope() else { return }
        // Clicking the app menu from the sharing window should offer the same local picker as its button.
        if NSApp.isActive, approvalButton.window?.isVisible == true {
            showChoices(in: scope)
        } else {
            arm(scope, source: .localMenu)
        }
    }

    private func arm(_ scope: Scope, source: Source) {
        let attempt = UUID()
        armID = attempt
        waitingForForeground = nil
        let valid: @MainActor () -> Bool = { [weak self] in
            guard let self, armID == attempt, liveScope == scope, studio.host.pairedSlidesAllowed != false else { return false }
            return !source.isPaired || (requestedEpoch == scope.epoch && studio.host.pairedSlidesAllowed == true && !stoppedLocally)
        }
        let acquire: @MainActor () async throws -> (any SlideControllingWindow)?
        if case .localChoice(let choice) = source {
            let selection = SlideLocalSelection(initialFrontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier, isCurrent: valid) { [weak self] status in
                guard valid() else { return }
                self?.report(status)
            }
            acquire = { try await choice.select(selection) }
        } else {
            acquire = { [capture] in try await capture(scope.display) }
        }
        arming = Task { [weak self] in
            // Let a local menu dismiss or a new foreground window settle. Concurrent requests share this attempt.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, armID == attempt else { return }
            guard valid() else { disarm(.resumeVideo); return }
            guard permitted() else { disarm(.accessibility); return }
            let captured: (any SlideControllingWindow)?
            do { captured = try await acquire() }
            catch {
                guard armID == attempt else { return }
                if let failure = error as? SlideApprovalFailure {
                    disarm(failure.status, stage: failure.stage, awaitForeground: source.isPaired && valid())
                } else {
                    let reason: SlideAccess = switch error as? NativeSlideShow.Failure {
                    case .authorization: .automation
                    case .unavailable: .nativeInactive
                    default: .nativeQuery
                    }
                    disarm(reason, awaitForeground: source.isPaired && valid())
                }
                return
            }
            guard armID == attempt else { return }
            guard valid() else { disarm(.resumeVideo); return }
            guard permitted() else { disarm(.accessibility); return }
            arming = nil
            armID = nil
            guard let target = captured else { disarm(.unsupported, awaitForeground: source.isPaired); return }
            guard target.focused else {
                disarm(.activateWindow, stage: "Focus changed immediately before granting slide control.", awaitForeground: source.isPaired); return
            }
            approval = Approval(window: target, scope: scope, paired: source.isPaired)
            session.arm(UUID(), epoch: scope.epoch)
            report(.ready)
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                    guard let self else { return }
                    refreshApproval()
                }
            }
        }
        report(.opening)
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        switch command.kind {
        case "studio.slideRequest":
            guard studio.link != nil, studio.host.activeDisplayEpoch == command.epoch else { return true }
            requestedEpoch = command.epoch
            requestAccess(epoch: command.epoch)
        case "studio.slideLeave":
            if studio.host.activeDisplayEpoch == command.epoch { requestedEpoch = nil; disarm(.awaitingMac) }
        case "studio.slideStep":
            guard let payload = command.payload, let step = SlideStep.read(payload), session.grant == step.grant,
                  studio.host.activeDisplayEpoch == command.epoch, let approval, approval.scope.epoch == command.epoch else { return true }
            refreshApproval()
            guard session.accept(step, epoch: command.epoch, now: ProcessInfo.processInfo.systemUptime) else { return true }
            let outcome = approval.window.step(step.direction)
            if outcome.keepsGrant { report(outcome) }
            else if outcome == .focusChanged { pause("Focus moved before the approved window could receive the step.") }
            else { disarm(outcome) }
        default: return false
        }
        return true
    }

    private func requestAccess(epoch: UUID) {
        guard let scope = liveScope, scope.epoch == epoch else { disarm(.resumeVideo); return }
        guard directHost() else { disarm(.directHost); return }
        guard studio.host.pairedSlidesAllowed != false, !stoppedLocally else { disarm(.stopped); return }
        if approval != nil { refreshApproval(respond: true); return }
        if arming != nil {
            if permitted() { report(status) } else { disarm(.accessibility) }
            return
        }
        guard studio.host.pairedSlidesAllowed == true, scope.share != nil else {
            report(status == .resumeVideo ? .awaitingMac : status)
            return
        }
        guard supportedFrontmost() else { disarm(.unsupported, awaitForeground: true); return }
        guard permitted() else {
            let alreadyWaiting = waitingForForeground == scope && status == .accessibility
            disarm(.accessibility, awaitForeground: true)
            if !alreadyWaiting { requestPermission() }
            return
        }
        arm(scope, source: .paired)
    }

    func pairedAccessChanged() {
        let allowed = studio.host.pairedSlidesAllowed
        if allowed == nil { requestedEpoch = nil }
        disarm(allowed == false ? .stopped : .awaitingMac)
        if allowed == true {
            // A local opt-in also resumes a share that the Mac user stopped earlier.
            stoppedShare = nil
            if let requestedEpoch { requestAccess(epoch: requestedEpoch) }
        }
    }

    func displayChanged() {
        requestedEpoch = nil
        disarm(studio.host.activeDisplayEpoch != nil && studio.host.cursorDisplayEpoch == nil ? .resumeVideo : .awaitingMac)
    }

    private var liveScope: Scope? {
        guard studio.link != nil, let epoch = studio.host.cursorDisplayEpoch, let bounds = displayBounds() else { return nil }
        return Scope(share: studio.host.pairedControlShareID, epoch: epoch, display: bounds)
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        if let approval {
            // A quick app switch can fall entirely between checks of the retained window.
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               !approval.window.allowsForeground(app.processIdentifier) {
                if session.grant != nil { pause("Another application became frontmost.") }
            } else {
                refreshApproval()
            }
        } else if let waiting = waitingForForeground {
            // Activation and Spaces notifications can arrive before the focused window changes.
            // Retry once after they settle. An idle request does no AX or WindowServer polling.
            foregroundRetry?.cancel()
            foregroundRetry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, waitingForForeground == waiting else { return }
                guard liveScope == waiting, requestedEpoch == waiting.epoch else { disarm(.resumeVideo); return }
                if supportedFrontmost() { requestAccess(epoch: waiting.epoch) }
            }
        }
    }

    private func refreshApproval(respond: Bool = false) {
        guard let approval else { return }
        guard liveScope == approval.scope else { disarm(.resumeVideo); return }
        guard studio.host.pairedSlidesAllowed != false, !approval.paired || studio.host.pairedSlidesAllowed == true else {
            disarm(.stopped); return
        }
        guard permitted() else { disarm(.accessibility); return }
        switch approval.window.availability(resuming: session.grant == nil) {
        case .ready:
            if session.grant == nil {
                // A queued step from before the switch cannot use this new grant or sequence space.
                session.arm(UUID(), epoch: approval.scope.epoch)
                report(.ready)
            } else if respond { report(status) }
        case .paused(let detail):
            if session.grant != nil || respond { pause(detail) }
            else if detail != statusDetail {
                statusDetail = detail
                updateHelp()
            }
        case .ended(let failure):
            disarm(failure.status, stage: failure.stage)
        }
    }

    private func pause(_ detail: String) {
        guard approval != nil else { return }
        let wasActive = session.grant != nil
        session.disarm()
        // The first release disables both arrows on focusChanged. Newer iPads can also explain resumption.
        if wasActive { send(.focusChanged, grant: nil) }
        report(.waitingForAudience, stage: detail)
    }

    private func disarm(_ reason: SlideAccess, stage: String? = nil, awaitForeground: Bool = false) {
        let hadApproval = approval != nil
        if !awaitForeground, (hadApproval || arming != nil), (reason == .accessibility || reason == .automation),
           studio.host.pairedSlidesAllowed == true {
            requestedEpoch = nil
        }
        arming?.cancel()
        arming = nil
        armID = nil
        choiceID = nil
        watch?.cancel()
        watch = nil
        foregroundRetry?.cancel()
        foregroundRetry = nil
        waitingForForeground = awaitForeground ? liveScope : nil
        approval = nil
        session.disarm()
        if hadApproval, [.windowMoved, .nativeInactive, .nativeIdentity, .nativeQuery].contains(reason) {
            send(.stopped, grant: nil)
        }
        report(reason, stage: stage)
    }

    private func report(_ result: SlideAccess, stage: String? = nil) {
        if result != status || stage != nil { statusDetail = stage }
        status = result
        approvalButton.isHidden = requestedEpoch == nil && approval == nil && arming == nil && choiceID == nil
        approvalButton.isEnabled = studio.link != nil && studio.host.cursorDisplayEpoch != nil && directHost() && studio.host.pairedSlidesAllowed != false
        if approval != nil {
            approvalButton.title = session.grant == nil ? "Slide control paused · Stop" : "Stop iPad Slide Control"
        } else if waitingForForeground != nil {
            approvalButton.title = "Waiting for slideshow · Stop"
        } else {
            approvalButton.title = switch result {
            case .opening: "Opening slideshow · Cancel"
            case .waitingForAudience: "Bring the chosen slideshow forward · Cancel"
            case .unsupported: "No slideshow on this display · Retry…"
            case .windowMoved: "Slideshow closed or moved · Choose again…"
            case .offscreen: "Switch to the slideshow’s Space · Retry…"
            case .activateWindow: "Bring the audience window forward · Retry…"
            case .afterConsent: "Return to the slideshow after permission · Retry…"
            case .nativeInactive: "Restart the slideshow · Choose again…"
            case .nativeIdentity: "Choose the playing deck…"
            case .nativeQuery: "Check the presentation app · Retry…"
            case .accessibility: "Allow Accessibility · Retry slide control…"
            case .automation: "Allow Automation · Retry slide control…"
            case .focusChanged: "Slideshow lost focus · Choose again…"
            default: "Allow iPad Slide Control…"
            }
        }
        updateHelp()
        send(result, grant: session.grant)
    }

    private func send(_ result: SlideAccess, grant: UUID?) {
        let reply = SlideAccessReply(status: result, grant: grant, paired: studio.host.pairedSlidesAllowed == nil ? nil : true)
        studio.send("slideStatus", payload: try? JSONEncoder().encode(reply))
    }

    private func updateHelp() {
        let guidance = status.guidance(forPaired: studio.host.pairedSlidesAllowed != nil)
        let help = statusDetail.map { guidance + " " + $0 } ?? guidance
        approvalButton.toolTip = help
        approvalButton.setAccessibilityHelp(help)
    }
}
