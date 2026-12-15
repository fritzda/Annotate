import AppKit
import ApplicationServices
import Security

@MainActor
final class StudioMacTrackpad: NSObject, LiveStudioMacFeature, NSMenuItemValidation {
    struct Permissions {
        var trusted: () -> Bool = { AXIsProcessTrusted() }
        var mayPost: () -> Bool = { CGPreflightPostEventAccess() }
        var requestTrust: () -> Void = {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        var requestPost: () -> Void = { _ = CGRequestPostEventAccess() }
        var permitted: Bool { trusted() && mayPost() }
    }

    typealias PresentApproval = @MainActor (NSAlert, NSWindow, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void
    unowned let studio: LiveStudioMac
    private let permissions: Permissions
    private let presentApproval: PresentApproval
    private var session = TrackpadSession()
    private var target: (any TrackpadTarget)?
    private var activeScope: Int?
    private var requestEpoch: UUID?
    private var declinedEpoch: UUID?
    private var requestSheet: NSAlert?
    private var accessStatus: TrackpadAccessStatus = .off
    private var waitingForPermission = false
    private var watch: Task<Void, Never>?
    private var lease: Task<Void, Never>?
    private(set) lazy var displayButton: NSButton = {
        let button = NSButton(checkboxWithTitle: "Allow iPad cursor on this display", target: self,
                              action: #selector(toggleSharedDisplay))
        button.isEnabled = false
        return button
    }()

    convenience init(studio: LiveStudioMac) {
        self.init(studio: studio, permissions: Permissions()) { alert, window, reply in
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderFront(nil)
            alert.beginSheetModal(for: window, completionHandler: reply)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    init(studio: LiveStudioMac, permissions: Permissions, presentApproval: @escaping PresentApproval) {
        self.studio = studio
        self.permissions = permissions
        self.presentApproval = presentApproval
    }

    func menuItems() -> [NSMenuItem] {
        ["Allow iPad Cursor on Shared Display", "Allow iPad Cursor in Frontmost Window"].enumerated().map { index, title in
            let item = NSMenuItem(title: title, action: #selector(toggle(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            return item
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let pending = item.tag == 0 ? requestSheet : nil
        item.representedObject = pending
        let active = activeScope == item.tag || waitingForPermission && item.tag == 0
        if pending != nil { item.title = TrackpadAccessStatus.reviewMenuTitle }
        else if waitingForPermission && item.tag == 0 { item.title = "Cancel iPad Cursor Request" }
        else if active { item.title = "Stop iPad Cursor in " + (target?.name ?? "") }
        else { item.title = item.tag == 0 ? "Allow iPad Cursor on Shared Display" : "Allow iPad Cursor in Frontmost Window" }
        item.state = active ? .on : .off
        return studio.link != nil && studio.host.cursorDisplayEpoch != nil
    }

    @objc private func toggleSharedDisplay() { toggleScope(0) }
    @objc private func toggle(_ sender: NSMenuItem) {
        // A menu opened for Review can outlive the sheet, even within the same display epoch.
        if let reviewed = sender.representedObject as? NSAlert, reviewed !== requestSheet { return }
        toggleScope(sender.tag)
    }

    private func toggleScope(_ scope: Int) {
        if scope == 0, requestSheet != nil {
            guard studio.link != nil, let epoch = studio.host.cursorDisplayEpoch, requestEpoch == epoch else { return }
            studio.host.reveal()
            return
        }
        let ending = activeScope == scope || scope == 0 && waitingForPermission
        dismissRequest()
        disarm()
        guard !ending, let epoch = studio.host.cursorDisplayEpoch, studio.link != nil, displayBounds != nil else { return }
        declinedEpoch = nil
        guard permissions.permitted else {
            if Self.sandboxed {
                report(.directHost)
                explain("Use the directly distributed Annotate Live host for Mac cursor control.")
                return
            }
            report(.accessibility)
            let accessibilityTrusted = permissions.trusted()
            if scope == 0 {
                // The Mac user just approved this exact display. Keep that choice while Settings opens.
                waitingForPermission = true
                displayButton.state = .on
                displayButton.title = "Waiting for Accessibility · Cancel cursor request"
                watch = Task { [weak self] in
                    var requestedPostAccess = accessibilityTrusted
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        guard let self, waitingForPermission else { return }
                        guard studio.host.cursorDisplayEpoch == epoch, studio.link != nil, displayBounds != nil else {
                            disarm()
                            return
                        }
                        if permissions.permitted {
                            waitingForPermission = false
                            arm(0, epoch: epoch)
                            return
                        }
                        if !requestedPostAccess, permissions.trusted() {
                            requestedPostAccess = true
                            permissions.requestPost()
                        }
                    }
                }
            }
            if accessibilityTrusted { permissions.requestPost() }
            else { permissions.requestTrust() }
            if scope != 0 {
                explain("Allow Annotate Live in System Settings → Privacy & Security → Accessibility, then bring the document forward and choose the window command again.")
            }
            return
        }
        arm(scope, epoch: epoch)
    }

    private func arm(_ scope: Int, epoch: UUID) {
        guard studio.host.cursorDisplayEpoch == epoch, studio.link != nil, let bounds = displayBounds else { disarm(); return }
        let chosen: any TrackpadTarget
        if scope == 0, let screen = studio.host.activeScreen {
            chosen = TrackpadDisplay(name: screen.localizedName, bounds: bounds)
        } else if let window = TrackpadWindow.capture(in: bounds) {
            chosen = window
        } else {
            explain("Bring a Safari, Preview, Finder or TextEdit window onto the shared display. Keep it frontmost and choose the window command from the menu bar status icon.")
            return
        }
        activeScope = scope
        accessStatus = .off
        displayButton.title = "Allow iPad cursor on this display"
        displayButton.state = scope == 0 ? .on : .off
        let id = UUID()
        session.arm(id, epoch: epoch)
        target = chosen
        sendGrant(id, name: chosen.name)
        if scope == 0, let window = displayButton.window, let screen = studio.host.activeScreen,
           window.frame.intersects(screen.frame) {
            // Capture excludes this window, but WindowServer still hits it until it is put away.
            // orderOut keeps sharing alive. The menu bar retains both Show and Stop.
            window.orderOut(nil)
        }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self else { return }
                let permitted = permissions.permitted
                if !permitted || studio.host.cursorDisplayEpoch != epoch || target?.focused != true || displayBounds == nil {
                    disarm(status: permitted ? .off : .accessibility)
                    return
                }
            }
        }
    }

    func displayChanged() {
        let frozen = studio.link != nil && studio.host.activeDisplayEpoch != nil && studio.host.cursorDisplayEpoch == nil
        if declinedEpoch != studio.host.activeDisplayEpoch { declinedEpoch = nil }
        let hadSheet = requestSheet != nil
        dismissRequest()
        requestEpoch = nil
        disarm(status: frozen ? .resumeVideo : .off)
        if hadSheet && frozen { report(.resumeVideo) }
        displayButton.isEnabled = studio.link != nil && studio.host.cursorDisplayEpoch != nil
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        if command.kind == "studio.trackpadRequest" {
            requestControl(for: command.epoch)
            return true
        }
        guard command.kind == "studio.trackpad" else { return false }
        guard let payload = command.payload, let input = TrackpadInput.read(payload),
              input.grant == session.grant, let target, studio.link != nil,
              studio.host.cursorDisplayEpoch == command.epoch else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        let permitted = permissions.permitted
        guard !session.dragExpired(at: now), permitted, let bounds = displayBounds, target.focused else {
            disarm(status: permitted ? .off : .accessibility)
            return true
        }
        guard let point = TrackpadInput.point(input.u, input.v, in: bounds) else { return true }
        if input.action != .cancel && !target.permits(input.action, at: point) {
            if session.dragging { disarm() }
            return true
        }
        guard session.accept(input, epoch: command.epoch, now: now) else { return true }
        target.deliver(input, at: point)
        switch input.action {
        case .dragBegin, .dragMove, .hold:
            lease?.cancel()
            lease = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, session.dragExpired(at: ProcessInfo.processInfo.systemUptime) else { return }
                disarm()
            }
        case .dragEnd, .cancel: lease?.cancel(); lease = nil
        default: break
        }
        return true
    }

    private func requestControl(for epoch: UUID) {
        guard studio.host.activeDisplayEpoch == epoch, studio.link != nil, let screen = studio.host.activeScreen else { return }
        guard studio.host.cursorDisplayEpoch == epoch else { report(.resumeVideo); return }
        if let id = session.grant, let target {
            sendGrant(id, name: target.name)
            return
        }
        if declinedEpoch == epoch { report(.declined); return }
        guard !waitingForPermission, requestEpoch != epoch else { report(accessStatus); return }
        if Self.sandboxed { report(.directHost); return }
        guard let window = displayButton.window, window.attachedSheet == nil else { report(.off); return }
        let peer = studio.host.cursorPeerName ?? "this iPad"
        let alert = Self.approvalSheet(peer: peer, display: screen.localizedName)
        requestEpoch = epoch
        requestSheet = alert
        report(.awaitingApproval)
        presentApproval(alert, window) { [weak self, weak alert] response in
            guard let self, let alert, requestSheet === alert, studio.host.cursorDisplayEpoch == epoch,
                  studio.link != nil else { return }
            requestSheet = nil
            if response == .alertSecondButtonReturn { toggleScope(0) }
            else {
                declinedEpoch = epoch
                report(.declined)
            }
        }
    }

    static func approvalSheet(peer: String, display: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Allow iPad cursor control?"
        alert.informativeText = "The iPad can move the pointer, click, drag, and scroll on this display. You can turn control off from the Annotate Live menu."
        let scope = NSTextField(wrappingLabelWithString: "iPad: \(peer)\nDisplay: \(display)")
        scope.setAccessibilityIdentifier("cursorApprovalScope")
        scope.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        scope.maximumNumberOfLines = 0
        // NSAlert reserves the accessory's frame when it lays out the button row.
        let width: CGFloat = 300
        scope.preferredMaxLayoutWidth = width
        let measured = scope.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        scope.setFrameSize(CGSize(width: width, height: ceil(measured.height)))
        alert.accessoryView = scope
        let keepOff = alert.addButton(withTitle: "Keep Off")
        let allow = alert.addButton(withTitle: "Allow on This Display")
        keepOff.keyEquivalent = "\r"
        allow.keyEquivalent = ""
        return alert
    }

    private func dismissRequest() {
        guard let alert = requestSheet else { return }
        requestSheet = nil
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }

    private func sendGrant(_ id: UUID, name: String) {
        studio.send("trackpadGrant", flag: true, payload: try? JSONEncoder().encode(TrackpadGrant(id: id, app: name)))
    }

    private func report(_ status: TrackpadAccessStatus) {
        accessStatus = status
        studio.send("trackpadGrant", flag: false, payload: try? JSONEncoder().encode(status))
    }

    private static var sandboxed: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true
    }

    private var displayBounds: CGRect? {
        guard let screen = studio.host.activeScreen, let display = HostDisplayGrant.screenID(screen) else { return nil }
        return CGDisplayBounds(display)
    }

    private func disarm(status: TrackpadAccessStatus = .off) {
        let shouldNotify = session.grant != nil || waitingForPermission
        waitingForPermission = false
        accessStatus = .off
        watch?.cancel()
        lease?.cancel()
        watch = nil
        lease = nil
        target?.release()
        target = nil
        activeScope = nil
        displayButton.title = "Allow iPad cursor on this display"
        displayButton.state = .off
        session.disarm()
        if shouldNotify { report(status) }
    }

    private func explain(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "iPad cursor control"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
