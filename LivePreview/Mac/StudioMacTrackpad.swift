import AppKit
import ApplicationServices
import Security

@MainActor
final class StudioMacTrackpad: NSObject, LiveStudioMacFeature, NSMenuItemValidation {
    struct Permissions {
        var trusted: () -> Bool = { AXIsProcessTrusted() }
        var mayPost: () -> Bool = { CGPreflightPostEventAccess() }
        var requestTrust: () -> Void
        var requestPost: () -> Void = { _ = CGRequestPostEventAccess() }
        var permitted: Bool { trusted() && mayPost() }
    }

    typealias PresentApproval = @MainActor (NSAlert, NSWindow, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void
    private struct Display: Equatable {
        let epoch: UUID
        let id: CGDirectDisplayID
        let name: String
        let bounds: CGRect
        let pairedShare: UUID?
    }
    private enum LocalAction {
        case start(Display), stop(Display), review(Display, NSAlert)
    }
    unowned let studio: LiveStudioMac
    private let directHost: Bool
    private let permissions: Permissions
    private let makeDisplayTarget: @MainActor (String, CGRect) -> any TrackpadTarget
    private let captureWindow: @MainActor (CGRect) -> (any TrackpadTarget)?
    private let presentApproval: PresentApproval
    private var session = TrackpadSession()
    private var target: (any TrackpadTarget)?
    private var activeScope: Int?
    private var approvedDisplay: Display?
    private var requestEpoch: UUID?
    private var declinedEpoch: UUID?
    private var stoppedShare: UUID?
    private var postRequestedFor: UUID?
    private var requestSheet: NSAlert?
    private var waitingForPermission = false
    private var watch: Task<Void, Never>?
    private var lease: Task<Void, Never>?
    private(set) lazy var displayButton: NSButton = {
        let button = NSButton(checkboxWithTitle: "Start cursor on this display", target: self,
                              action: #selector(toggleSharedDisplay))
        button.isEnabled = false
        return button
    }()

    convenience init(studio: LiveStudioMac) {
        let direct = Bundle.main.object(forInfoDictionaryKey: "AnnotateDirectCableHost") as? Bool == true && !Self.sandboxed
        let permissions = Permissions(requestTrust: { [weak host = studio.host] in host?.requestControlAccessibility() })
        self.init(studio: studio, permissions: permissions, directHost: direct) { alert, window, reply in
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderFront(nil)
            alert.beginSheetModal(for: window, completionHandler: reply)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    init(studio: LiveStudioMac, permissions: Permissions, directHost: Bool,
         makeDisplayTarget: @escaping @MainActor (String, CGRect) -> any TrackpadTarget = { TrackpadDisplay(name: $0, bounds: $1) },
         captureWindow: @escaping @MainActor (CGRect) -> (any TrackpadTarget)? = TrackpadWindow.capture(in:),
         presentApproval: @escaping PresentApproval) {
        self.studio = studio
        self.directHost = directHost
        self.permissions = permissions
        self.makeDisplayTarget = makeDisplayTarget
        self.captureWindow = captureWindow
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
        let action = currentDisplay.map { localAction(for: item.tag, on: $0) }
        item.representedObject = action
        item.state = .off
        switch action {
        case .review: item.title = TrackpadAccessStatus.reviewMenuTitle
        case .stop:
            item.title = waitingForPermission ? "Cancel iPad Cursor Request" : "Stop iPad Cursor in " + (target?.name ?? "")
            item.state = .on
        default:
            let verb = needsLocalApproval ? "Allow" : "Start"
            item.title = verb + (item.tag == 0 ? " iPad Cursor on Shared Display" : " iPad Cursor in Frontmost Window")
        }
        return action != nil
    }

    private func localAction(for scope: Int, on display: Display) -> LocalAction {
        if scope == 0, display.pairedShare == nil, requestEpoch == display.epoch, let requestSheet { return .review(display, requestSheet) }
        if approvedDisplay == display, activeScope == scope || scope == 0 && waitingForPermission { return .stop(display) }
        return .start(display)
    }

    @objc private func toggleSharedDisplay() {
        guard let display = currentDisplay else { updateDisplayButton(); return }
        perform(localAction(for: 0, on: display), scope: 0)
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? LocalAction else { return }
        perform(action, scope: sender.tag)
    }

    private func perform(_ action: LocalAction, scope: Int) {
        switch action {
        case .review(let display, let sheet):
            guard currentDisplay == display, requestSheet === sheet else { return }
            updateDisplayButton()
            studio.host.reveal()
        case .stop(let display):
            if let share = display.pairedShare {
                // The same Mac share can outlive the iPad connection.
                guard studio.host.pairedControlShareID == share, studio.host.pairedCursorAllowed != false else { return }
                stoppedShare = share
            } else {
                guard studio.link != nil, studio.host.pairedCursorAllowed == nil,
                      studio.host.activeDisplayEpoch == display.epoch else { return }
                declinedEpoch = display.epoch
            }
            dismissRequest()
            disarm(status: .declined, notify: true)
        case .start(let display):
            // A displayed Start may arrive after the iPad started control or a legacy approval sheet opened.
            guard currentDisplay == display, case .start = localAction(for: scope, on: display) else { return }
            dismissRequest()
            disarm()
            guard directHost else {
                report(.directHost)
                explain("Use the directly distributed Annotate Live host for Mac cursor control.")
                return
            }
            declinedEpoch = nil
            // A local window-only choice must not turn into display-wide access if capture fails or focus changes.
            stoppedShare = scope == 1 ? display.pairedShare : nil
            start(scope, on: display)
        }
    }

    private func start(_ scope: Int, on display: Display) {
        guard permissions.permitted else {
            report(.accessibility)
            if scope == 0 {
                approvedDisplay = display
                waitingForPermission = true
                updateDisplayButton()
                watch = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        guard let self, waitingForPermission, approvedDisplay == display else { return }
                        guard currentDisplay == display else {
                            disarm(status: unavailableStatus)
                            return
                        }
                        if permissions.permitted {
                            arm(0, on: display)
                            return
                        }
                        if permissions.trusted() { requestPostOnce(on: display) }
                    }
                }
            }
            if permissions.trusted() { requestPostOnce(on: display) }
            else { permissions.requestTrust() }
            if scope != 0 {
                explain("Allow Annotate Live in System Settings → Privacy & Security → Accessibility, then bring the document forward and choose the window command again.")
            }
            return
        }
        arm(scope, on: display)
    }

    private func requestPostOnce(on display: Display) {
        let request = display.pairedShare ?? display.epoch
        guard postRequestedFor != request else { return }
        postRequestedFor = request
        permissions.requestPost()
    }

    private func arm(_ scope: Int, on display: Display) {
        guard currentDisplay == display else { disarm(status: unavailableStatus); return }
        let chosen: any TrackpadTarget
        if scope == 0 {
            chosen = makeDisplayTarget(display.name, display.bounds)
        } else if let window = captureWindow(display.bounds) {
            chosen = window
        } else {
            explain("Bring a Safari, Preview, Finder or TextEdit window onto the shared display. Keep it frontmost and choose the window command from the menu bar status icon.")
            return
        }
        guard chosen.focused else { disarm(status: unavailableStatus, notify: true); return }
        waitingForPermission = false
        postRequestedFor = nil
        approvedDisplay = display
        activeScope = scope
        updateDisplayButton()
        let id = UUID()
        session.arm(id, epoch: display.epoch)
        target = chosen
        sendGrant(id, name: chosen.name)
        watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self else { return }
                let permitted = permissions.permitted
                if !permitted || currentDisplay != display || target?.focused != true {
                    disarm(status: permitted ? unavailableStatus : .accessibility)
                    return
                }
            }
        }
    }

    func displayChanged() {
        if declinedEpoch != studio.host.activeDisplayEpoch { declinedEpoch = nil }
        let hadSheet = requestSheet != nil
        dismissRequest()
        disarm(status: unavailableStatus, notify: hadSheet)
    }

    func pairedAccessChanged() {
        if studio.host.pairedCursorAllowed == true { stoppedShare = nil }
        dismissRequest()
        disarm(status: unavailableStatus, notify: true)
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        if command.kind == "studio.trackpadRequest" {
            requestControl(for: command.epoch)
            return true
        }
        guard command.kind == "studio.trackpad" else { return false }
        guard let payload = command.payload, let input = TrackpadInput.read(payload),
              input.grant == session.grant, let target, let display = approvedDisplay,
              display.epoch == command.epoch else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        let permitted = permissions.permitted
        guard !session.dragExpired(at: now), permitted, currentDisplay == display, target.focused else {
            disarm(status: permitted ? unavailableStatus : .accessibility)
            return true
        }
        guard let point = TrackpadInput.point(input.u, input.v, in: display.bounds) else { return true }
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
        guard studio.host.activeDisplayEpoch == epoch, studio.link != nil else { return }
        guard let display = currentDisplay else {
            dismissRequest()
            disarm(status: unavailableStatus, notify: true)
            return
        }
        guard directHost else { report(.directHost); return }
        if let approvedDisplay, approvedDisplay != display { disarm() }
        if let id = session.grant, let target {
            guard target.focused, !session.dragExpired(at: ProcessInfo.processInfo.systemUptime) else {
                disarm(status: unavailableStatus)
                return
            }
            guard permissions.permitted else {
                let resume = activeScope == 0 && display.pairedShare != nil
                disarm(status: resume ? nil : .accessibility)
                if resume { start(0, on: display) }
                return
            }
            sendGrant(id, name: target.name)
            return
        }
        if declinedEpoch == epoch || stoppedShare != nil && stoppedShare == display.pairedShare { report(.declined); return }
        if waitingForPermission { report(.accessibility); return }
        if display.pairedShare != nil {
            dismissRequest()
            start(0, on: display)
            return
        }
        if requestSheet != nil { report(.awaitingApproval); return }
        guard let window = displayButton.window, window.attachedSheet == nil else { report(.off); return }
        let peer = studio.host.cursorPeerName ?? "this iPad"
        let alert = Self.approvalSheet(peer: peer, display: display.name)
        requestEpoch = epoch
        requestSheet = alert
        report(.awaitingApproval)
        presentApproval(alert, window) { [weak self, weak alert] response in
            guard let self, let alert, requestSheet === alert else { return }
            requestSheet = nil
            requestEpoch = nil
            guard currentDisplay == display else { return }
            if response == .alertSecondButtonReturn { perform(.start(display), scope: 0) }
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
        requestEpoch = nil
        guard let alert = requestSheet else { return }
        requestSheet = nil
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }

    private func sendGrant(_ id: UUID, name: String) {
        studio.send("trackpadGrant", flag: true, payload: try? JSONEncoder().encode(TrackpadGrant(id: id, app: name)))
    }

    private func report(_ status: TrackpadAccessStatus) {
        studio.send("trackpadGrant", flag: false, payload: try? JSONEncoder().encode(status))
    }

    private static var sandboxed: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return true }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true
    }

    private var currentDisplay: Display? {
        guard studio.link != nil, let epoch = studio.host.cursorDisplayEpoch, epoch == studio.host.activeDisplayEpoch,
              let screen = studio.host.activeScreen, let id = HostDisplayGrant.screenID(screen) else { return nil }
        let allowed = studio.host.pairedCursorAllowed
        guard allowed != false else { return nil }
        let share = allowed == true ? studio.host.pairedControlShareID : nil
        guard allowed != true || share != nil else { return nil }
        return Display(epoch: epoch, id: id, name: screen.localizedName, bounds: CGDisplayBounds(id), pairedShare: share)
    }

    private var unavailableStatus: TrackpadAccessStatus {
        if studio.host.pairedCursorAllowed == false { return .disabled }
        if studio.link != nil, studio.host.activeDisplayEpoch != nil, studio.host.cursorDisplayEpoch == nil { return .resumeVideo }
        if let stoppedShare, stoppedShare == studio.host.pairedControlShareID, studio.host.pairedCursorAllowed == true { return .declined }
        return .off
    }

    private var needsLocalApproval: Bool {
        studio.link != nil && studio.host.activeDisplayEpoch != nil && studio.host.pairedCursorAllowed == nil
    }

    private func updateDisplayButton() {
        displayButton.isEnabled = currentDisplay != nil
        displayButton.state = activeScope == 0 || waitingForPermission ? .on : .off
        if waitingForPermission { displayButton.title = "Waiting for Accessibility · Cancel cursor request" }
        else if needsLocalApproval { displayButton.title = "Allow iPad cursor on this display" }
        else { displayButton.title = activeScope == 0 ? "Stop cursor for this share" : "Start cursor on this display" }
    }

    private func disarm(status: TrackpadAccessStatus? = .off, notify: Bool = false) {
        let shouldNotify = notify || session.grant != nil || waitingForPermission
        waitingForPermission = false
        watch?.cancel()
        lease?.cancel()
        watch = nil
        lease = nil
        target?.release()
        target = nil
        activeScope = nil
        approvedDisplay = nil
        updateDisplayButton()
        session.disarm()
        if shouldNotify, let status { report(status) }
    }

    private func explain(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "iPad cursor control"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
