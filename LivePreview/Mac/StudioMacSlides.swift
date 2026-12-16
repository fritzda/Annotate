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
    private let presentChoices: @MainActor (NSButton, NSMenu) -> Bool
    private var requestedEpoch: UUID?
    private var stoppedShare: UUID?
    private var waitingForForeground: Scope?
    private var foregroundRetry: Task<Void, Never>?
    private var picker: Attempt?
    private var session = SlideSession()
    private struct Scope: Equatable {
        let share: UUID?
        let epoch: UUID
        let display: CGRect
    }
    private struct Attempt: Equatable {
        let id = UUID()
        let scope: Scope
    }
    private enum MenuAction {
        case start(Scope), stop(Scope)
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
    private var opening: Attempt?
    private var watch: Task<Void, Never>?
    private var inkMonitor: SlideInkMonitor?
    private(set) lazy var approvalButton: NSButton = {
        let button = NSButton(title: "Allow iPad Slide Control…", target: self, action: #selector(pickSlideshow))
        button.identifier = NSUserInterfaceItemIdentifier("studio.slideApproval")
        button.isHidden = true
        return button
    }()

    private struct LocalChoice {
        let picker: Attempt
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
         presentChoices: @escaping @MainActor (NSButton, NSMenu) -> Bool = { button, menu in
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
        let item = NSMenuItem(title: "Allow iPad Slide Control", action: #selector(menuAction(_:)), keyEquivalent: "")
        item.target = self
        return [item]
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let choice = item.representedObject as? LocalChoice {
            return picker == choice.picker && liveScope == choice.picker.scope && studio.host.pairedSlidesAllowed != false
        }
        let scope = studio.host.pairedSlidesAllowed == false ? nil : liveScope
        let stopping = scope != nil && scope == stoppableScope
        item.state = stopping ? .on : .off
        item.title = stopping ? "Stop iPad Slide Control" : "Allow iPad Slide Control"
        item.representedObject = scope.map { stopping ? MenuAction.stop($0) : .start($0) }
        return scope != nil
    }

    private var stoppableScope: Scope? { approval?.scope ?? opening?.scope ?? picker?.scope ?? waitingForForeground }
    private var stoppedLocally: Bool { stoppedShare != nil && stoppedShare == studio.host.pairedControlShareID }

    private func stop(in scope: Scope) {
        guard studio.host.pairedSlidesAllowed != false, studio.host.pairedControlShareID == scope.share else { return }
        if scope.share == nil, studio.link == nil || studio.host.activeDisplayEpoch != scope.epoch { return }
        stoppedShare = scope.share
        disarm(.stopped)
    }

    private func mayStartLocally(in scope: Scope) -> Bool {
        guard liveScope == scope, studio.host.pairedSlidesAllowed != false else { return false }
        if let stoppableScope, stoppableScope != scope { disarm(.awaitingMac) }
        guard directHost() else { disarm(.directHost); return false }
        guard permitted() else { disarm(.accessibility); requestPermission(); return false }
        return true
    }

    @objc private func pickSlideshow() {
        guard let scope = liveScope else { return }
        if approval?.scope == scope || opening?.scope == scope { stop(in: scope); return }
        guard picker?.scope != scope, mayStartLocally(in: scope) else { return }
        showChoices(in: scope)
    }

    private func showChoices(in scope: Scope) {
        let retryStatus = status.canRetry ? status : .unsupported
        func hasPairedRequest() -> Bool {
            requestedEpoch == scope.epoch && studio.host.pairedSlidesAllowed == true && liveScope == scope
        }
        let options = choices(scope.display)
        guard !options.isEmpty else { disarm(.unsupported, awaitForeground: hasPairedRequest() && !stoppedLocally); return }
        foregroundRetry?.cancel()
        foregroundRetry = nil
        waitingForForeground = nil
        let menu = NSMenu()
        let attempt = Attempt(scope: scope)
        picker = attempt
        for option in options {
            let item = menu.addItem(withTitle: option.title, action: #selector(selectSlideshow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LocalChoice(picker: attempt, option: option)
        }
        report(.awaitingMac)
        // A cancelled pop-up sends no item action. Restore Retry only if this picker still owns the request.
        if !presentChoices(approvalButton, menu), picker == attempt {
            if stoppedLocally || studio.host.pairedSlidesAllowed == false { disarm(.stopped) }
            else if hasPairedRequest() { disarm(retryStatus, awaitForeground: true) }
            else { disarm(.awaitingMac) }
        }
    }

    @objc private func selectSlideshow(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? LocalChoice, picker == choice.picker else { return }
        picker = nil
        guard liveScope == choice.picker.scope else { disarm(.resumeVideo); return }
        guard studio.host.pairedSlidesAllowed != false else { disarm(.stopped); return }
        guard permitted() else { disarm(.accessibility); return }
        stoppedShare = nil
        arm(choice.picker.scope, source: .localChoice(choice.option))
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MenuAction else { return }
        switch action {
        case .stop(let scope): stop(in: scope)
        case .start(let scope):
            guard stoppableScope != scope, mayStartLocally(in: scope) else { return }
            if NSApp.isActive, approvalButton.window?.isVisible == true {
                showChoices(in: scope)
            } else {
                stoppedShare = nil
                arm(scope, source: .localMenu)
            }
        }
    }

    private func arm(_ scope: Scope, source: Source) {
        let attempt = Attempt(scope: scope)
        opening = attempt
        waitingForForeground = nil
        let valid: @MainActor () -> Bool = { [weak self] in
            guard let self, opening == attempt, liveScope == scope, studio.host.pairedSlidesAllowed != false else { return false }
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
            guard let self, opening == attempt else { return }
            guard valid() else { disarm(.resumeVideo); return }
            guard permitted() else { disarm(.accessibility); return }
            let captured: (any SlideControllingWindow)?
            do { captured = try await acquire() }
            catch {
                guard opening == attempt else { return }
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
            guard opening == attempt else { return }
            guard valid() else { disarm(.resumeVideo); return }
            guard permitted() else { disarm(.accessibility); return }
            guard let target = captured else { disarm(.unsupported, awaitForeground: source.isPaired); return }
            let position = requestedEpoch == scope.epoch && target.focused ? await target.slidePosition() : nil
            guard opening == attempt else { return }
            guard valid() else { disarm(.resumeVideo); return }
            guard permitted() else { disarm(.accessibility); return }
            guard target.focused else {
                disarm(.activateWindow, stage: "Focus changed immediately before granting slide control.", awaitForeground: source.isPaired); return
            }
            arming = nil
            opening = nil
            approval = Approval(window: target, scope: scope, paired: source.isPaired)
            session.arm(UUID(), epoch: scope.epoch)
            startMonitoring(position: position)
            report(.ready)
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                    guard let self else { return }
                    refreshApproval()
                    inkMonitor?.poll()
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
            guard let payload = command.payload, let step = SlideStep.read(payload) else { return true }
            guard studio.host.activeDisplayEpoch == command.epoch, session.grant == step.grant,
                  let approval, approval.scope.epoch == command.epoch else {
                holdInk(false, for: step, epoch: command.epoch)
                return true
            }
            refreshApproval()
            // A replay of a still-running step shares its original hold and settlement.
            if session.grant == step.grant, step.sequence <= session.sequence { return true }
            guard session.accept(step, epoch: command.epoch, now: ProcessInfo.processInfo.systemUptime) else {
                holdInk(false, for: step, epoch: command.epoch)
                return true
            }
            holdInk(true, for: step, epoch: command.epoch)
            if let inkMonitor { inkMonitor.step(step) }
            else {
                let outcome = approval.window.step(step.direction)
                if session.grant == step.grant, liveScope == approval.scope { reportStep(outcome) }
                holdInk(false, for: step, epoch: command.epoch)
            }
        case "studio.slideInkChoice":
            guard let payload = command.payload, let choice = SlideInkChoice.read(payload) else { return true }
            let choiceID = choice.clear ? choice.choiceID : nil
            defer {
                // A retired or superseded choice still releases its own iPad hold. A successful
                // Clear queues its reset on this same reliable stream before the receipt.
                if let choiceID {
                    studio.host.setSlideInkHeld(false, epoch: command.epoch, grant: choice.grant,
                                                sequence: choice.sequence, choiceID: choiceID)
                }
            }
            guard requestedEpoch == command.epoch, session.grant == choice.grant else { return true }
            refreshApproval()
            guard session.grant == choice.grant, let inkMonitor, inkMonitor.question == choice.sequence else { return true }
            if let choiceID {
                studio.host.setSlideInkHeld(true, epoch: command.epoch, grant: choice.grant,
                                            sequence: choice.sequence, choiceID: choiceID)
            }
            inkMonitor.resolve(choice)
        default: return false
        }
        return true
    }

    private func holdInk(_ held: Bool, for step: SlideStep, epoch: UUID) {
        guard step.inkFence == true else { return }
        studio.host.setSlideInkHeld(held, epoch: epoch, grant: step.grant, sequence: step.sequence)
    }

    private func reportStep(_ outcome: SlideAccess) {
        if outcome.keepsGrant { report(outcome) }
        else if outcome == .focusChanged { pause("Focus moved before the approved window could receive the step.") }
        else { disarm(outcome) }
    }

    private func startMonitoring(position: String? = nil) {
        guard inkMonitor == nil, let approval, let grant = session.grant, requestedEpoch == approval.scope.epoch else { return }
        let scope = approval.scope
        inkMonitor = SlideInkMonitor(window: approval.window, position: position, isCurrent: { [weak self] in
            guard let self else { return false }
            return session.grant == grant && requestedEpoch == scope.epoch && liveScope == scope &&
                studio.host.pairedSlidesAllowed != false && permitted()
        }, reportStep: { [weak self] in self?.reportStep($0) }, settled: { [weak self] in
            self?.holdInk(false, for: $0, epoch: scope.epoch)
        }, clear: { [weak self] in
            self?.studio.host.clearInkForSlideChange(epoch: scope.epoch)
        }, questionChanged: { [weak self] in
            guard let self, session.grant == grant else { return }
            send(status, grant: grant)
        })
        if position == nil { inkMonitor?.poll() }
    }

    private func requestAccess(epoch: UUID) {
        guard let scope = liveScope, scope.epoch == epoch else { disarm(.resumeVideo); return }
        guard directHost() else { disarm(.directHost); return }
        guard studio.host.pairedSlidesAllowed != false else { disarm(.stopped); return }
        if let picker {
            if picker.scope == scope { report(.awaitingMac); return }
            disarm(.awaitingMac)
        }
        guard !stoppedLocally else { disarm(.stopped); return }
        if approval != nil { refreshApproval(respond: true); startMonitoring(); return }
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
        guard studio.link != nil, let epoch = studio.host.cursorDisplayEpoch, epoch == studio.host.activeDisplayEpoch,
              let bounds = displayBounds() else { return nil }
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
                startMonitoring()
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
        inkMonitor?.stop()
        inkMonitor = nil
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
        opening = nil
        picker = nil
        watch?.cancel()
        watch = nil
        inkMonitor?.stop()
        inkMonitor = nil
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
        approvalButton.isHidden = requestedEpoch == nil && approval == nil && arming == nil && picker == nil
        approvalButton.isEnabled = studio.link != nil && studio.host.cursorDisplayEpoch != nil && directHost() && studio.host.pairedSlidesAllowed != false
        if approval != nil {
            approvalButton.title = session.grant == nil ? "Slide control paused · Stop" : "Stop iPad Slide Control"
        } else if waitingForForeground != nil && result != .accessibility {
            approvalButton.title = "Choose slideshow…"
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
        let question = result.keepsGrant ? inkMonitor?.question : nil
        let reply = SlideAccessReply(status: result, grant: grant, paired: studio.host.pairedSlidesAllowed == nil ? nil : true,
                                     inkQuestion: question, inkFence: grant != nil && question == nil ? true : nil,
                                     choiceFence: question != nil && inkMonitor?.offersChoiceFence == true ? true : nil)
        studio.send("slideStatus", payload: try? JSONEncoder().encode(reply))
    }

    private func updateHelp() {
        let guidance = status.guidance(forPaired: studio.host.pairedSlidesAllowed != nil)
        let help = statusDetail.map { guidance + " " + $0 } ?? guidance
        approvalButton.toolTip = help
        approvalButton.setAccessibilityHelp(help)
    }
}
