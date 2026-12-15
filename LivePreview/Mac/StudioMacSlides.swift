import AppKit
import ApplicationServices

@MainActor
final class StudioMacSlides: NSObject, LiveStudioMacFeature, NSMenuItemValidation {
    private unowned let studio: LiveStudioMac
    private let directHost: () -> Bool
    private let permitted: () -> Bool
    private let requestPermission: () -> Void
    private let capture: (CGRect) async throws -> (any SlideControllingWindow)?
    private let choices: @MainActor (CGRect) -> [SlideApprovalChoice]
    private let presentChoices: @MainActor (NSButton, NSMenu) -> Void
    private var requested = false
    private var choiceID: UUID?
    private var session = SlideSession()
    private struct Approval {
        let window: any SlideControllingWindow
        let epoch: UUID
        let display: CGRect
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
        let epoch: UUID
        let option: SlideApprovalChoice
    }

    convenience init(studio: LiveStudioMac) {
        self.init(studio: studio, directHost: { Bundle.main.object(forInfoDictionaryKey: "AnnotateDirectCableHost") as? Bool == true },
                  permitted: { AXIsProcessTrusted() }, requestPermission: {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }, capture: SlideWindow.capture(in:))
    }

    init(studio: LiveStudioMac, directHost: @escaping () -> Bool, permitted: @escaping () -> Bool,
         requestPermission: @escaping () -> Void, capture: @escaping (CGRect) async throws -> (any SlideControllingWindow)?,
         choices: @escaping @MainActor (CGRect) -> [SlideApprovalChoice] = SlideWindow.choices(in:),
         presentChoices: @escaping @MainActor (NSButton, NSMenu) -> Void = { button, menu in
             menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.maxY + 4), in: button)
         }) {
        self.studio = studio
        self.directHost = directHost
        self.permitted = permitted
        self.requestPermission = requestPermission
        self.capture = capture
        self.choices = choices
        self.presentChoices = presentChoices
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Allow iPad Slide Control", action: #selector(toggle), keyEquivalent: "")
        item.target = self
        return [item]
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let choice = item.representedObject as? LocalChoice {
            return choice.id == choiceID && choice.epoch == studio.host.cursorDisplayEpoch && studio.link != nil
        }
        item.state = approval == nil ? .off : .on
        item.title = approval == nil ? "Allow iPad Slide Control" : "Stop iPad Slide Control"
        return studio.link != nil && studio.host.cursorDisplayEpoch != nil
    }

    /// Only a local action may ask for system permission or choose the slideshow.
    private func localEpoch() -> UUID? {
        if approval != nil || arming != nil { disarm(.stopped); return nil }
        guard studio.link != nil, let epoch = studio.host.cursorDisplayEpoch else { disarm(.resumeVideo); return nil }
        guard directHost() else { disarm(.directHost); return nil }
        guard permitted() else { disarm(.accessibility); requestPermission(); return nil }
        return epoch
    }

    @objc private func pickSlideshow() {
        guard let epoch = localEpoch(), let bounds else { return }
        let options = choices(bounds)
        guard !options.isEmpty else { disarm(.unsupported); return }
        let menu = NSMenu()
        let id = UUID()
        choiceID = id
        for option in options {
            let item = menu.addItem(withTitle: option.title, action: #selector(selectSlideshow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LocalChoice(id: id, epoch: epoch, option: option)
        }
        presentChoices(approvalButton, menu)
    }

    @objc private func selectSlideshow(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? LocalChoice, choice.id == choiceID,
              studio.link != nil, let epoch = studio.host.cursorDisplayEpoch, epoch == choice.epoch,
              permitted(), let bounds else { return }
        choiceID = nil
        arm(epoch: epoch, display: bounds, capture: choice.option.select)
    }

    @objc private func toggle() {
        guard let epoch = localEpoch(), let bounds else { return }
        // Clicking the app menu from the sharing window should offer the same local picker as its button.
        if NSApp.isActive, approvalButton.window?.isVisible == true {
            requested = true
            report(.awaitingMac)
            pickSlideshow()
        } else {
            arm(epoch: epoch, display: bounds) { [capture] _ in try await capture(bounds) }
        }
    }

    private func arm(epoch: UUID, display: CGRect, capture: @escaping (SlideLocalSelection) async throws -> (any SlideControllingWindow)?) {
        let attempt = UUID()
        armID = attempt
        let valid: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return armID == attempt && studio.link != nil && studio.host.cursorDisplayEpoch == epoch && bounds == display
        }
        let selection = SlideLocalSelection(initialFrontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            isCurrent: valid, report: { [weak self] status in
                guard valid() else { return }
                self?.report(status)
            })
        arming = Task { [weak self] in
            // Let AppKit dismiss the local menu before restoring the selected window.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self else { return }
            guard studio.link != nil, studio.host.cursorDisplayEpoch == epoch, self.bounds == display else { disarm(.resumeVideo); return }
            let captured: (any SlideControllingWindow)?
            do { captured = try await capture(selection) }
            catch {
                guard armID == attempt else { return }
                if let failure = error as? SlideApprovalFailure { disarm(failure.status, stage: failure.stage) }
                else { disarm(error as? NativeSlideShow.Failure == .authorization ? .automation : .nativeQuery) }
                return
            }
            guard armID == attempt, studio.link != nil, studio.host.cursorDisplayEpoch == epoch,
                  self.bounds == display else { return }
            arming = nil
            armID = nil
            guard let target = captured else { disarm(.unsupported); return }
            guard target.focused else { disarm(.activateWindow, stage: "Focus changed immediately before granting slide control."); return }
            approval = Approval(window: target, epoch: epoch, display: display)
            session.arm(UUID(), epoch: epoch)
            report(.ready)
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(foregroundChanged(_:)),
                name: NSWorkspace.didActivateApplicationNotification, object: nil)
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
            requested = true
            if studio.host.cursorDisplayEpoch == nil { disarm(.resumeVideo) }
            else if !directHost() { disarm(.directHost) }
            else if approval != nil { refreshApproval(respond: true) }
            else { report(status == .resumeVideo ? .awaitingMac : status) }
        case "studio.slideLeave":
            if studio.host.activeDisplayEpoch == command.epoch { requested = false; disarm(.awaitingMac) }
        case "studio.slideStep":
            guard let payload = command.payload, let step = SlideStep.read(payload), session.grant == step.grant,
                  studio.host.activeDisplayEpoch == command.epoch, let approval, approval.epoch == command.epoch else { return true }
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

    func displayChanged() {
        requested = false
        disarm(studio.host.activeDisplayEpoch != nil && studio.host.cursorDisplayEpoch == nil ? .resumeVideo : .awaitingMac)
    }

    private var bounds: CGRect? {
        guard let screen = studio.host.activeScreen, let display = HostDisplayGrant.screenID(screen) else { return nil }
        return CGDisplayBounds(display)
    }

    @objc private func foregroundChanged(_ notification: Notification) {
        guard let approval, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        // Read the actual activation notification: a quick app switch can fall entirely between polling ticks.
        if !approval.window.allowsForeground(app.processIdentifier) {
            if session.grant != nil { pause("Another application became frontmost.") }
        } else {
            refreshApproval()
        }
    }

    private func refreshApproval(respond: Bool = false) {
        guard let approval else { return }
        guard studio.link != nil, studio.host.cursorDisplayEpoch == approval.epoch, bounds == approval.display else {
            disarm(.resumeVideo); return
        }
        guard permitted() else { disarm(.accessibility); return }
        switch approval.window.availability(resuming: session.grant == nil) {
        case .ready:
            if session.grant == nil {
                // A queued step from before the switch cannot use this new grant or sequence space.
                session.arm(UUID(), epoch: approval.epoch)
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
        if wasActive { sendWithdrawal(.focusChanged) }
        report(.waitingForAudience, stage: detail)
    }

    private func disarm(_ reason: SlideAccess, stage: String? = nil) {
        let hadApproval = approval != nil
        arming?.cancel()
        arming = nil
        armID = nil
        choiceID = nil
        watch?.cancel()
        watch = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        approval = nil
        session.disarm()
        if hadApproval, [.windowMoved, .nativeInactive, .nativeIdentity, .nativeQuery].contains(reason) {
            sendWithdrawal(.stopped)
        }
        report(reason, stage: stage)
    }

    private func sendWithdrawal(_ reason: SlideAccess) {
        let reply = SlideAccessReply(status: reason, grant: nil)
        studio.send("slideStatus", payload: try? JSONEncoder().encode(reply))
    }

    private func report(_ result: SlideAccess, stage: String? = nil) {
        if result != status || stage != nil { statusDetail = stage }
        status = result
        approvalButton.isHidden = !requested && approval == nil && arming == nil
        approvalButton.isEnabled = studio.link != nil && studio.host.cursorDisplayEpoch != nil && directHost()
        if approval != nil {
            approvalButton.title = session.grant == nil ? "Slide control paused · Stop" : "Stop iPad Slide Control"
        }
        else {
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
        let reply = SlideAccessReply(status: result, grant: session.grant)
        studio.send("slideStatus", payload: try? JSONEncoder().encode(reply))
    }

    private func updateHelp() {
        let help = statusDetail.map { status.guidance + " " + $0 } ?? status.guidance
        approvalButton.toolTip = help
        approvalButton.setAccessibilityHelp(help)
    }
}
