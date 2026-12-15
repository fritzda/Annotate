import AppKit
import ApplicationServices

@MainActor
final class StudioMacSlides: NSObject, LiveStudioMacFeature, NSMenuItemValidation {
    private unowned let studio: LiveStudioMac
    private let directHost: () -> Bool
    private let permitted: () -> Bool
    private let requestPermission: () -> Void
    private let capture: (CGRect) async throws -> (any SlideControllingWindow)?
    private var session = SlideSession()
    private var target: (any SlideControllingWindow)?
    private var status: SlideAccess = .awaitingMac
    private var arming: Task<Void, Never>?
    private var armID: UUID?
    private var watch: Task<Void, Never>?

    convenience init(studio: LiveStudioMac) {
        self.init(studio: studio, directHost: { Bundle.main.object(forInfoDictionaryKey: "AnnotateDirectCableHost") as? Bool == true },
                  permitted: { AXIsProcessTrusted() }, requestPermission: {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }, capture: SlideWindow.capture(in:))
    }

    init(studio: LiveStudioMac, directHost: @escaping () -> Bool, permitted: @escaping () -> Bool,
         requestPermission: @escaping () -> Void, capture: @escaping (CGRect) async throws -> (any SlideControllingWindow)?) {
        self.studio = studio
        self.directHost = directHost
        self.permitted = permitted
        self.requestPermission = requestPermission
        self.capture = capture
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Allow iPad Slide Control", action: #selector(toggle), keyEquivalent: "")
        item.target = self
        return [item]
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.state = session.grant == nil ? .off : .on
        item.title = session.grant == nil ? "Allow iPad Slide Control" : "Stop iPad Slide Control"
        return studio.link != nil && studio.host.cursorDisplayEpoch != nil
    }

    /// Only a local menu action may ask for system permission or bind a new foreground player.
    @objc private func toggle() {
        if session.grant != nil || arming != nil { disarm(.stopped); return }
        guard studio.link != nil, let epoch = studio.host.cursorDisplayEpoch else { disarm(.resumeVideo); return }
        guard directHost() else { disarm(.directHost); return }
        guard permitted() else { disarm(.accessibility); requestPermission(); return }
        let attempt = UUID()
        armID = attempt
        arming = Task { [weak self] in
            // Let AppKit dismiss the status menu and return keyboard focus to the locally selected window.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self else { return }
            guard studio.link != nil, studio.host.cursorDisplayEpoch == epoch, let bounds else { disarm(.resumeVideo); return }
            let captured: (any SlideControllingWindow)?
            do { captured = try await capture(bounds) }
            catch {
                guard armID == attempt else { return }
                disarm(error as? NativeSlideShow.Failure == .authorization ? .automation : .unsupported)
                return
            }
            guard armID == attempt, studio.link != nil, studio.host.cursorDisplayEpoch == epoch,
                  self.bounds == bounds else { return }
            arming = nil
            armID = nil
            guard let target = captured, target.focused else { disarm(.unsupported); return }
            self.target = target
            session.arm(UUID(), epoch: epoch)
            report(.ready)
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                    guard let self else { return }
                    if let failure = invalidTarget(epoch: epoch) { disarm(failure); return }
                }
            }
        }
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        switch command.kind {
        case "studio.slideRequest":
            guard studio.link != nil, studio.host.activeDisplayEpoch == command.epoch else { return true }
            if studio.host.cursorDisplayEpoch == nil { disarm(.resumeVideo) }
            else if !directHost() { disarm(.directHost) }
            else if session.grant != nil, let failure = invalidTarget(epoch: command.epoch) { disarm(failure) }
            else { report(session.grant == nil && status == .resumeVideo ? .awaitingMac : status) }
        case "studio.slideLeave":
            if studio.host.activeDisplayEpoch == command.epoch { disarm(.awaitingMac) }
        case "studio.slideStep":
            guard let payload = command.payload, let step = SlideStep.read(payload), session.grant == step.grant,
                  studio.host.activeDisplayEpoch == command.epoch, let target else { return true }
            guard session.accept(step, epoch: command.epoch, now: ProcessInfo.processInfo.systemUptime) else { return true }
            if let failure = invalidTarget(epoch: command.epoch) { disarm(failure); return true }
            let outcome = target.step(step.direction)
            if [.focusChanged, .automation, .uncertain, .unsupported].contains(outcome) { disarm(outcome) }
            else { report(outcome) }
        default: return false
        }
        return true
    }

    func displayChanged() {
        disarm(studio.host.activeDisplayEpoch != nil && studio.host.cursorDisplayEpoch == nil ? .resumeVideo : .awaitingMac)
    }

    private var bounds: CGRect? {
        guard let screen = studio.host.activeScreen, let display = HostDisplayGrant.screenID(screen) else { return nil }
        return CGDisplayBounds(display)
    }

    private func invalidTarget(epoch: UUID) -> SlideAccess? {
        if studio.link == nil || studio.host.cursorDisplayEpoch != epoch || bounds == nil { return .resumeVideo }
        if !permitted() { return .accessibility }
        return target?.focused == true ? nil : .focusChanged
    }

    private func disarm(_ reason: SlideAccess) {
        arming?.cancel()
        arming = nil
        armID = nil
        watch?.cancel()
        watch = nil
        target = nil
        session.disarm()
        report(reason)
    }

    private func report(_ result: SlideAccess) {
        status = result
        let reply = SlideAccessReply(status: result, grant: session.grant)
        studio.send("slideStatus", payload: try? JSONEncoder().encode(reply))
    }
}
