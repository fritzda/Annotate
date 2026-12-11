import AppKit
import ApplicationServices
import Security

@MainActor
final class StudioMacTrackpad: NSObject, LiveStudioMacFeature, NSMenuItemValidation {
    unowned let studio: LiveStudioMac
    private var session = TrackpadSession()
    private var target: (any TrackpadTarget)?
    private var activeScope: Int?
    private var watch: Task<Void, Never>?
    private var lease: Task<Void, Never>?
    private(set) lazy var displayButton: NSButton = {
        let button = NSButton(checkboxWithTitle: "Allow iPad cursor on this display", target: self,
                              action: #selector(toggleSharedDisplay))
        button.isEnabled = false
        return button
    }()

    init(studio: LiveStudioMac) {
        self.studio = studio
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
        let active = activeScope == item.tag
        item.title = active ? "Stop iPad Cursor in " + (target?.name ?? "") :
            (item.tag == 0 ? "Allow iPad Cursor on Shared Display" : "Allow iPad Cursor in Frontmost Window")
        item.state = active ? .on : .off
        return studio.link != nil && studio.host.activeDisplayEpoch != nil
    }

    @objc private func toggleSharedDisplay() { toggleScope(0) }
    @objc private func toggle(_ sender: NSMenuItem) { toggleScope(sender.tag) }

    private func toggleScope(_ scope: Int) {
        let ending = activeScope == scope
        disarm()
        if ending { return }
        guard let epoch = studio.host.activeDisplayEpoch, studio.link != nil, let bounds = displayBounds else { return }
        guard Self.permitted else {
            if let task = SecTaskCreateFromSelf(nil),
               SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true {
                explain("Use the directly distributed Annotate Live host for Mac cursor control. macOS restricts cross-app Accessibility in the sandboxed host.")
            } else {
                if !AXIsProcessTrusted() {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                } else if !CGPreflightPostEventAccess() {
                    _ = CGRequestPostEventAccess()
                }
                explain("Allow Annotate Live in System Settings → Privacy & Security → Accessibility, then enable the cursor again.")
            }
            return
        }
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
        displayButton.state = scope == 0 ? .on : .off
        let id = UUID()
        session.arm(id, epoch: epoch)
        target = chosen
        let grant = TrackpadGrant(id: id, app: chosen.name)
        studio.send("trackpadGrant", flag: true, payload: try? JSONEncoder().encode(grant))
        watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self else { return }
                if !Self.permitted || studio.host.activeDisplayEpoch != epoch || target?.focused != true || displayBounds == nil {
                    disarm()
                    return
                }
            }
        }
    }

    func displayChanged() {
        disarm()
        displayButton.isEnabled = studio.link != nil && studio.host.activeDisplayEpoch != nil
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.trackpad" else { return false }
        guard let payload = command.payload, let input = TrackpadInput.read(payload),
              input.grant == session.grant, let target, studio.link != nil,
              studio.host.activeDisplayEpoch == command.epoch else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard !session.dragExpired(at: now), Self.permitted, let bounds = displayBounds, target.focused else {
            disarm()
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

    private static var permitted: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

    private var displayBounds: CGRect? {
        guard let screen = studio.host.activeScreen, let display = HostDisplayGrant.screenID(screen) else { return nil }
        return CGDisplayBounds(display)
    }

    private func disarm() {
        let hadGrant = session.grant != nil
        watch?.cancel()
        lease?.cancel()
        watch = nil
        lease = nil
        target?.release()
        target = nil
        activeScope = nil
        displayButton.state = .off
        session.disarm()
        if hadGrant { studio.send("trackpadGrant", flag: false) }
    }

    private func explain(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "iPad cursor control"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
