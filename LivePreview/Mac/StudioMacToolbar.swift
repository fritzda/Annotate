import AppKit

@MainActor
final class StudioMacToolbar: NSObject, LiveStudioMacFeature, NSWindowDelegate {
    private unowned let studio: LiveStudioMac
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
                                backing: .buffered, defer: false)
    private let mode = NSButton(checkboxWithTitle: "Draw on Mac", target: nil, action: nil)
    private let tool = NSPopUpButton(frame: .zero, pullsDown: false)
    private let color = NSColorWell(frame: .zero)
    private let controls = NSStackView()
    private let position = NSPopUpButton(frame: .zero, pullsDown: false)
    private static let edgeKey = "annotate.studio.macToolbarEdge"
    private var edge = LiveToolbarEdge(rawValue: UserDefaults.standard.string(forKey: edgeKey) ?? "") ?? .top
    private var dragCompletion: Task<Void, Never>?
    private var placedFrame = CGRect.null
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
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = StudioChrome.graphite
        mode.contentTintColor = StudioChrome.mint
        width.trackFillColor = StudioChrome.mint
        for button in studio.historyControls { button.contentTintColor = StudioChrome.mint }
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
        width.widthAnchor.constraint(equalToConstant: 62).isActive = true
        position.addItems(withTitles: LiveToolbarEdge.allCases.map(\.title))
        position.setAccessibilityLabel("Toolbar position")
        position.toolTip = "Dock the annotation toolbar"
        position.target = self
        position.action = #selector(changePosition)
        let widthLabel = NSTextField(labelWithString: "Width")
        widthLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let strokeSize = NSStackView(views: [widthLabel, width])
        strokeSize.spacing = 3
        for control in [mode as NSControl, tool, color, width, position] { control.controlSize = .small }
        let items: [NSView] = [mode, tool, color, strokeSize]
        (items + studio.historyControls + [position]).forEach(controls.addArrangedSubview)
        controls.edgeInsets = .init(top: 4, left: 5, bottom: 4, right: 5)
        controls.spacing = 3
        panel.contentView = controls
        orientControls()
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Annotation Toolbar…", action: #selector(show), keyEquivalent: "")
        item.target = self
        return [item]
    }
    @objc private func show() {
        open = true
        dockPanel()
        panel.makeKeyAndOrderFront(nil)
        displayChanged()
    }
    func windowWillClose(_ notification: Notification) {
        dragCompletion?.cancel()
        dragCompletion = nil
        open = false
        mode.state = .off
        displayChanged()
    }
    @objc private func changeMode() { displayChanged() }

    @objc private func changePosition() {
        guard let name = position.titleOfSelectedItem, let selected = LiveToolbarEdge.allCases.first(where: { $0.title == name }) else { return }
        setEdge(selected)
    }

    private func setEdge(_ selected: LiveToolbarEdge) {
        edge = selected
        UserDefaults.standard.set(edge.rawValue, forKey: Self.edgeKey)
        orientControls()
        dockPanel()
    }

    private func orientControls() {
        position.selectItem(withTitle: edge.title)
        controls.orientation = edge.horizontal ? .horizontal : .vertical
        controls.alignment = edge.horizontal ? .centerY : .centerX
        controls.layoutSubtreeIfNeeded()
        panel.setContentSize(controls.fittingSize)
    }

    private func dockPanel() {
        guard open, dragCompletion == nil, let screen = studio.host.activeScreen ?? panel.screen ?? NSScreen.main else { return }
        let origin = edge.panelOrigin(size: panel.frame.size, in: screen.visibleFrame)
        placedFrame = CGRect(origin: origin, size: panel.frame.size)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    func windowDidMove(_ notification: Notification) {
        guard open, panel.frame != placedFrame, NSEvent.pressedMouseButtons & 1 != 0, dragCompletion == nil else { return }
        dragCompletion = Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            }
            guard let self else { return }
            dragCompletion = nil
            guard let screen = studio.host.activeScreen ?? panel.screen else { return }
            let box = screen.visibleFrame
            let center = CGPoint(x: panel.frame.midX - box.minX, y: box.maxY - panel.frame.midY)
            setEdge(.nearest(to: center, in: CGRect(origin: .zero, size: box.size)))
        }
    }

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
        dockPanel()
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
        if let bytes = try? JSONEncoder().encode(command) { link.sendControlPreview(bytes) }
    }
}
