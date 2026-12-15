import AppKit

@MainActor
final class StudioMacToolbar: NSObject, LiveStudioMacFeature, NSWindowDelegate {
    private unowned let studio: LiveStudioMac
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
                                backing: .buffered, defer: false)
    private let mode = NSButton(checkboxWithTitle: "Draw on Mac", target: nil, action: nil)
    private let tool = NSPopUpButton(frame: .zero, pullsDown: false)
    private let color = NSColorWell(frame: .zero)
    private let width = NSSlider(value: 4, minValue: 1, maxValue: 32, target: nil, action: nil)
    private weak var surface: LiveMacInk?
    private var epoch: UUID?
    private var peerInkEpoch: UUID?
    private var lastPreview = -Double.infinity
    private var points: [LiveInkPoint] = []
    private var open = false
    private let shapes: [LiveInkShape] = [.polyline,.line,.arrow,.rectangle,.filledRectangle,.ellipse,.filledEllipse]

    required init(studio: LiveStudioMac) {
        self.studio = studio
        super.init()
        panel.title = "Annotation tools"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        mode.target = self
        mode.action = #selector(changeMode)
        tool.addItems(withTitles: ["Pen","Line","Arrow","Rectangle","Filled rectangle","Ellipse","Filled ellipse"])
        tool.setAccessibilityLabel("Mac annotation tool")
        color.color = .systemRed
        color.setAccessibilityLabel("Mac ink color")
        width.setAccessibilityLabel("Mac line width")
        width.widthAnchor.constraint(equalToConstant: 78).isActive = true
        let controls = NSStackView(views: [mode,tool,color,NSTextField(labelWithString: "Width"),width] + studio.historyControls)
        controls.edgeInsets = .init(top: 9, left: 12, bottom: 9, right: 12)
        controls.spacing = 8
        panel.contentView = controls
        panel.setContentSize(controls.fittingSize)
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Annotation Toolbar…", action: #selector(show), keyEquivalent: "")
        item.target = self
        return [item]
    }
    @objc private func show() {
        open = true
        if let s = studio.host.activeScreen ?? NSScreen.main {
            panel.setFrameTopLeftPoint(CGPoint(x: s.visibleFrame.minX + 20, y: s.visibleFrame.maxY - 20))
        }
        panel.orderFrontRegardless()
        displayChanged()
    }
    func windowWillClose(_ notification: Notification) {
        open = false
        mode.state = .off
        displayChanged()
    }
    @objc private func changeMode() { displayChanged() }

    func receive(_ command: LiveStudioCommand) -> Bool {
        switch command.kind {
        case "studio.macInkReady":
            peerInkEpoch = command.epoch
        case "studio.macInkDeclined":
            if let data = command.payload, let id = try? JSONDecoder().decode(UUID.self, from: data) {
                studio.host.rejectMacStroke(id, epoch: command.epoch)
            }
        default: return false
        }
        return true
    }

    func displayChanged() {
        surface?.setEditor(nil)
        points.removeAll()
        surface = nil
        epoch = nil
        mode.isEnabled = studio.link != nil && studio.host.activeDisplayEpoch != nil
        guard mode.isEnabled, open, mode.state == .on, let current = studio.host.activeDisplayEpoch,
              let overlay = studio.host.activeOverlay else { return }
        epoch = current
        surface = overlay
        overlay.setEditor { [weak self] phase, point in self?.draw(phase, at: point) }
    }
    private func draw(_ phase: LiveMacInk.EditPhase, at point: LiveInkPoint) {
        guard phase != .cancelled, let epoch, studio.host.activeDisplayEpoch == epoch,
              let current = studio.host.activeDrawing, current.strokes.count < LiveInk.maximumStrokes,
              let surface, let screen = studio.host.activeScreen,
              let tint = color.color.usingColorSpace(.sRGB) else {
            surface?.showLocalDraft(nil)
            if let epoch, !points.isEmpty { sendDraft(nil, epoch: epoch) }
            points.removeAll()
            return
        }
        if phase == .began {
            points.removeAll(keepingCapacity: true)
            lastPreview = -.infinity
        }
        let index = tool.indexOfSelectedItem
        guard shapes.indices.contains(index) else { return }
        let shape = shapes[index]
        if shape == .polyline {
            if points.count >= 1024 { points = stride(from: 0, to: points.count, by: 2).map { points[$0] } }
            if points.last != point { points.append(point) }
        } else { points = [points.first ?? point,point] }
        var mark = LiveInkStroke(points: points, width: width.doubleValue / max(1,screen.frame.width),
                                 color: [tint.redComponent,tint.greenComponent,tint.blueComponent,tint.alphaComponent], shape: shape)
        if phase == .ended {
            defer { points.removeAll(keepingCapacity: true) }
            surface.showLocalDraft(nil)
            if peerInkEpoch == epoch, let link = studio.link {
                mark.macID = UUID()
                let command = LiveStudioCommand(kind: "studio.macInk", epoch: epoch, stroke: mark)
                if let bytes = try? JSONEncoder().encode(command), studio.host.addMacStroke(mark, epoch: epoch) {
                    link.sendControl(bytes)
                } else { sendDraft(nil, epoch: epoch) }
            } else {
                // Older iPads understand a fresh display baseline.
                let next = LiveInk(strokes: current.strokes + [mark], nativeRevision: current.nativeRevision)
                if (try? LiveDisplayInkUpdate.encode(next, isPreview: false)) != nil { studio.host.replaceActiveDrawing(next) }
            }
        } else {
            surface.showLocalDraft(mark)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastPreview >= 1.0 / 15 {
                lastPreview = now
                if mark.points.count > 24 {
                    let step = (mark.points.count + 22) / 23
                    var sample = stride(from: 0, to: mark.points.count - 1, by: step).map { mark.points[$0] }
                    sample.append(point)
                    mark = LiveInkStroke(points: sample, width: mark.width, color: mark.color, shape: shape)
                }
                sendDraft(mark, epoch: epoch)
            }
        }
    }

    private func sendDraft(_ stroke: LiveInkStroke?, epoch: UUID) {
        guard peerInkEpoch == epoch, let link = studio.link else { return }
        let command = LiveStudioCommand(kind: "studio.macDraft", epoch: epoch, stroke: stroke)
        if let bytes = try? JSONEncoder().encode(command) { link.sendMacInkPreview(bytes) }
    }
}
