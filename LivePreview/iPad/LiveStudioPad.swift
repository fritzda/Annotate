import PencilKit
import SwiftUI
import UIKit

@MainActor
final class LiveStudioPad: ObservableObject {
    unowned let controller: LiveCanvasController
    let surface: LiveCanvasSurface
    let input: LiveCanvasInput
    let overlay = StudioInkView()
    let touchView = StudioTouchView()
    private let paperTint = UIView()
    private(set) lazy var toolbar = StudioToolbarContents(studio: self)
    private let scroll = UIScrollView()
    private weak var panel: UIViewController?
    private let edgePreference = StudioPreference("toolbarEdge", default: LiveToolbarEdge.left)
    private var grip: UIButton { toolbar.grip }
    private let dockPreview = UIView()
    private var dockConstraints: [NSLayoutConstraint] = []
    var toolbarEdge: LiveToolbarEdge { surface.toolbarEdge }
    private var features: [any LiveStudioFeature] = []
    private(set) var tool: LiveStudioTool = .pen
    private(set) var vectors: [LiveInkStroke] = []
    private(set) var draft: LiveInkStroke?
    private var macDraft: LiveInkStroke?
    private var announcedMacInkEpoch: UUID?
    private var epoch: UUID?
    private var anchor: LiveInkPoint?
    private var lastDraftSent = -Double.infinity
    var color: UIColor = .systemRed
    var onPickerInkColor: ((UIColor) -> Void)?
    var onPickerInkStyle: ((LiveStudioTool, CGFloat, CGFloat) -> Void)?
    private var updatingPicker = false
    var style: ((LiveStudioTool) -> (width: CGFloat, opacity: CGFloat))?
    var cursorDiameter: ((LiveStudioTool) -> CGFloat)?
    var shapes: [LiveStudioTool: LiveInkShape] = [:]
    var visible = true {
        didSet {
            if !visible { cancelDraft() }
            applyVisibility()
        }
    }
    var showsDesktop = true { didSet { applyBackdrop() } }
    var canvasColor = UIColor.white { didSet { applyBackdrop() } }
    var canvasOpacity: CGFloat = 1 { didSet { applyBackdrop() } }
    var canvas: PKCanvasView { surface.canvas }
    var hasUnfinishedGesture: Bool { anchor != nil || input.hasUnfinishedGesture }
    var hasSlideMarks: Bool { !input.committed.isEmpty || !vectors.isEmpty || hasUnfinishedGesture }
    var replayingHistory: Bool { feature(StudioEditHistory.self)?.isReplaying == true }
    private(set) var slideInkHeld = false
    var ready: Bool { controller.activeDisplayEpoch != nil && canvas.isUserInteractionEnabled }
    var currentStyle: (width: CGFloat, opacity: CGFloat) {
        style?(tool) ?? (tool == .marker ? 18 : 4, tool == .marker ? 0.45 : 1)
    }

    init(controller: LiveCanvasController, surface: LiveCanvasSurface, input: LiveCanvasInput) {
        self.controller = controller
        self.surface = surface
        self.input = input
        let board = surface.canvas.superview!
        paperTint.isUserInteractionEnabled = false
        paperTint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        paperTint.frame = surface.backdrop.bounds
        surface.backdrop.addSubview(paperTint)
        applyBackdrop()
        for layer in [overlay as UIView, touchView] {
            board.addSubview(layer)
            layer.frame = board.bounds
            layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        overlay.isUserInteractionEnabled = false
        touchView.isOpaque = false
        touchView.backgroundColor = .clear
        touchView.isMultipleTouchEnabled = true
        touchView.changed = { [weak self] phase, location, type in
            guard let self else { return }
            if tool == .laser { feature(StudioLaser.self)?.track(phase, at: location, type: type) }
            else { trackShape(phase: phase, location: location, type: type) }
        }
        controller.onVectorRestore = { [weak self] in self?.restoreVectors($0) }
        input.additionalStrokes = { [weak self] in self?.vectors ?? [] }
        controller.onAdditionalControl = { [weak self] data in
            guard let self, let command = LiveStudioCommand.read(data, epoch: self.controller.activeDisplayEpoch) else { return }
            _ = self.features.contains { $0.receive(command) }
        }
        configureToolbar()
        features = LiveStudioFeatures.types.map { $0.init(studio: self) }
        toolbar.install(features: features)
        feature(StudioInkPalettes.self)?.setToolbarAxis(toolbar.axis)
        select(.pen)
    }

    func select(_ next: LiveStudioTool) {
        if tool != next {
            touchView.cancelContact()
            cancelDraft()
        }
        tool = next
        if next == .cursor { feature(StudioTrackpad.self)?.cursorSelected() }
        if !tool.isPencilKit { controller.dismissNativePicker() }
        applyTool()
        refresh()
    }

    func feature<T: LiveStudioFeature>(_ type: T.Type) -> T? {
        features.compactMap { $0 as? T }.first
    }

    func applyTool() {
        let style = currentStyle
        let inkColor = color.withAlphaComponent(style.opacity)
        switch tool {
        case .pen, .marker:
            setPencilTool(PKInkingTool(tool == .pen ? .pen : .marker, color: inkColor, width: style.width))
        case .eraser: setPencilTool(PKEraserTool(.vector))
        default: break
        }
        applyVisibility()
    }

    private func setPencilTool(_ value: any PKTool) {
        // Selecting an item by identifier alone leaves its existing color and width in the picker.
        updatingPicker = true
        controller.picker.selectedTool = value
        canvas.tool = value
        updatingPicker = false
    }

    func acceptPickerTool(_ value: any PKTool) {
        guard !updatingPicker, tool.isPencilKit else { return }
        if var ink = value as? PKInkingTool {
            let next: LiveStudioTool = ink.inkType == .marker ? .marker : .pen
            if tool == next {
                onPickerInkStyle?(next, ink.width, ink.color.cgColor.alpha)
                color = ink.color.withAlphaComponent(1)
                onPickerInkColor?(color)
            } else {
                tool = next
                ink.color = color.withAlphaComponent(currentStyle.opacity)
                ink.width = currentStyle.width
                setPencilTool(ink)
            }
        } else if value is PKEraserTool {
            tool = .eraser
        } else {
            return
        }
        refresh()
    }

    func setInkColor(_ value: UIColor) {
        color = value
        applyTool()
        refresh()
    }

    func send(_ kind: String, flag: Bool? = nil, stroke: LiveInkStroke? = nil, payload: Data? = nil) {
        guard let epoch = controller.activeDisplayEpoch,
              let bytes = try? JSONEncoder().encode(LiveStudioCommand(kind: "studio." + kind, epoch: epoch,
                                                                      flag: flag, stroke: stroke, payload: payload)) else { return }
        controller.sendFeatureControl(bytes)
    }

    func restoreVectors(_ strokes: [LiveInkStroke]) {
        vectors = strokes
        anchor = nil
        draft = nil
        macDraft = nil
        displayVectors()
    }

    func receiveMacInk(_ command: LiveStudioCommand) -> Bool {
        switch command.kind {
        case "studio.macDraft":
            macDraft = command.stroke
        case "studio.macInk":
            guard let mark = command.stroke, mark.shape != nil, let id = mark.macID else { return false }
            macDraft = nil
            if !vectors.contains(where: { $0.macID == id }) {
                let next = LiveInk(strokes: input.committed + vectors + [mark])
                if ready, (try? LiveDisplayInkUpdate.encode(next, isPreview: false)) != nil {
                    vectors.append(mark)
                    input.synchronizeMacVector()
                } else {
                    send("macInkDeclined", payload: try? JSONEncoder().encode(id))
                }
            }
        default: return false
        }
        displayVectors()
        return true
    }

    func replaceVectors(_ strokes: [LiveInkStroke]) {
        restoreVectors(strokes)
        input.synchronize(force: true)
        refresh()
    }

    func refresh() {
        if epoch != controller.activeDisplayEpoch || !ready {
            anchor = nil
            draft = nil
            macDraft = nil
            displayVectors()
            epoch = controller.activeDisplayEpoch
        }
        if ready, let epoch = controller.activeDisplayEpoch, announcedMacInkEpoch != epoch {
            send("macInkReady")
            announcedMacInkEpoch = epoch
        }
        controller.positionSettings(in: ready ? toolbar : nil)
        scroll.isHidden = !ready
        surface.toolbarInset = ready ? toolbar.thickness + 6 : 0
        applyVisibility()
        toolbar.selected(tool)
        for feature in features { feature.refresh() }
        objectWillChange.send()
    }

    func present<V: View>(_ view: V) {
        dismissPanel { [weak self] in
            guard let self, controller.presentedViewController == nil else { return }
            let sheet = UIHostingController(rootView: view)
            sheet.modalPresentationStyle = .pageSheet
            sheet.overrideUserInterfaceStyle = controller.overrideUserInterfaceStyle
            sheet.preferredContentSize = CGSize(width: 510, height: 480)
            controller.present(sheet, animated: true)
        }
    }

    func showSettings(_ tab: StudioSettingsTab = .general, from source: UIView? = nil) {
        let content = StudioSettingsPanel(studio: self, tab: tab)
        showPanel(content, from: source ?? controller.settingsButton, size: CGSize(width: 668, height: 530))
    }

    func showToolInspector(_ item: LiveStudioTool) {
        if tool != item { select(item) }
        guard let button = toolbar.button(for: item) else { return }
        controller.dismissNativePicker()
        let content = StudioToolInspector(studio: self, tool: item) { [weak self, weak button] in
            self?.dismissPanel {
                guard let self, let button else { return }
                let settings = StudioSettingsPanel(studio: self, tab: .general, detailsFor: item)
                self.showPanel(settings, from: self.toolbar.anchor(for: button), size: CGSize(width: 668, height: 530))
            }
        }
        let anchor = toolbar.anchor(for: button)
        let direction = toolbarEdge.quickToolArrow(from: anchor.convert(anchor.bounds, to: controller.view),
                                                   in: controller.view.safeAreaLayoutGuide.layoutFrame, panel: content.preferredSize)
        showPanel(content, from: anchor, size: content.preferredSize, quickArrow: direction)
    }

    private func showPanel<V: View>(_ content: V, from source: UIView, size: CGSize, quickArrow: UIPopoverArrowDirection? = nil) {
        guard source.window != nil, controller.presentedViewController == nil else { return }
        let host = StudioPanelHost(rootView: content)
        host.modalPresentationStyle = .popover
        host.overrideUserInterfaceStyle = quickArrow == nil ? controller.overrideUserInterfaceStyle : .dark
        // The popover constrains this ideal size to the current window as Split View or Stage Manager resizes.
        host.preferredContentSize = size
        if let popover = host.popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = source.bounds
            popover.permittedArrowDirections = quickArrow ?? .any
            if quickArrow != nil { popover.backgroundColor = StudioRailStyle.graphite }
            popover.delegate = host
        }
        panel = host
        controller.present(host, animated: true)
    }

    func dismissPanel(then perform: @escaping @MainActor () -> Void) {
        if let panel, controller.presentedViewController === panel {
            panel.dismiss(animated: true, completion: perform)
        } else if controller.presentedViewController == nil {
            perform()
        }
    }

    private func applyVisibility() {
        canvas.alpha = visible ? 1 : 0
        overlay.isHidden = !visible
        let acceptsTouch = ready && !replayingHistory && ((!slideInkHeld && !tool.isPencilKit && visible) || tool == .cursor || tool == .laser)
        if !acceptsTouch { touchView.cancelContact() }
        touchView.isUserInteractionEnabled = acceptsTouch
        canvas.drawingGestureRecognizer.isEnabled = visible && tool.isPencilKit && !replayingHistory && !slideInkHeld
    }

    func setSlideInkHeld(_ held: Bool) {
        guard held != slideInkHeld else { return }
        slideInkHeld = held
        applyVisibility()
        if held {
            cancelDraft()
            // The ordered slide request follows any last PencilKit commit on this display.
            input.synchronize()
        }
    }

    private func applyBackdrop() {
        // Keep an opaque paper under the tint so a blank canvas never reveals desktop pixels.
        surface.backdrop.backgroundColor = showsDesktop ? .clear : .systemBackground
        paperTint.backgroundColor = showsDesktop ? .clear : canvasColor.withAlphaComponent(max(0, min(1, canvasOpacity)))
    }

    private func displayVectors() {
        overlay.strokes = vectors + [draft, macDraft].compactMap { $0 }
    }

    private func cancelDraft() {
        if draft != nil { send("draft") }
        draft = nil
        anchor = nil
        displayVectors()
    }

    private func trackShape(phase: UITouch.Phase, location: CGPoint, type: UITouch.TouchType) {
        guard phase != .cancelled, ready, visible, !slideInkHeld, let shape = shapes[tool],
              type == .pencil || canvas.drawingPolicy == .anyInput else {
            cancelDraft()
            return
        }
        let size = canvas.bounds.size
        guard size.width > 0, size.height > 0 else {
            cancelDraft()
            return
        }
        let p = CanvasInk.point(location, in: size)
        if phase == .began { anchor = p; lastDraftSent = -.infinity }
        guard let anchor else { return }
        let style = feature(StudioMarkupStyles.self)?.values(tool) ?? .initial(tool)
        let stroke = style.stroke(from: anchor, to: p, shape: shape, ink: color, in: size)
        if phase == .ended {
            cancelDraft()
            if tool != .temporaryArrow, anchor != p, vectors.count + canvas.drawing.strokes.count < LiveInk.maximumStrokes {
                replaceVectors(vectors + [stroke])
            }
            return
        }
        draft = stroke
        displayVectors()
        let now = CACurrentMediaTime()
        if now - lastDraftSent >= 1 / 20 {
            send("draft", stroke: stroke)
            lastDraftSent = now
        }
    }

    private func configureToolbar() {
        let parent = controller.view!
        scroll.showsHorizontalScrollIndicator = false
        StudioRailStyle.apply(to: scroll)
        scroll.accessibilityIdentifier = "studioToolbar"
        scroll.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(scroll)
        dockPreview.backgroundColor = StudioRailStyle.mint
        dockPreview.layer.cornerRadius = 2
        dockPreview.isHidden = true
        dockPreview.isUserInteractionEnabled = false
        dockPreview.isAccessibilityElement = false
        parent.addSubview(dockPreview)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(toolbar)
        scroll.showsVerticalScrollIndicator = false
        grip.accessibilityLabel = "Toolbar position"
        grip.accessibilityHint = "Choose an edge or drag the handle to an edge of the canvas."
        grip.accessibilityIdentifier = "studio.toolbarPosition"
        grip.setImage(UIImage(systemName: "circle.grid.3x3.fill"), for: .normal)
        grip.showsMenuAsPrimaryAction = true
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragToolbar(_:)))
        grip.addGestureRecognizer(drag)
        scroll.panGestureRecognizer.require(toFail: drag)
        parent.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: UIView, _) in
            guard let self else { return }
            layoutToolbar(at: toolbarEdge)
            refresh()
        }
        surface.onSizeChange = { [weak self] in self?.fitToolbar() }
        layoutToolbar(at: edgePreference.value)
    }

    private func fitToolbar() {
        toolbar.fit()
        if let popover = panel?.popoverPresentationController, let source = popover.sourceView, source.window == nil {
            let anchor = toolbar.anchor(for: source)
            popover.sourceView = anchor
            popover.sourceRect = anchor.bounds
        }
    }

    func setToolbarEdge(_ edge: LiveToolbarEdge) {
        objectWillChange.send()
        edgePreference.value = edge
        layoutToolbar(at: edge)
    }

    @objc private func dragToolbar(_ gesture: UIPanGestureRecognizer) {
        let edge = LiveToolbarEdge.nearest(to: gesture.location(in: surface), in: surface.bounds)
        switch gesture.state {
        case .began, .changed:
            let area = surface.convert(surface.bounds, to: dockPreview.superview).insetBy(dx: 5, dy: 5)
            switch edge {
            case .left, .right:
                dockPreview.frame = CGRect(x: edge == .left ? area.minX : area.maxX - 4, y: area.midY - 32, width: 4, height: 64)
            case .top, .bottom:
                dockPreview.frame = CGRect(x: area.midX - 32, y: edge == .top ? area.minY : area.maxY - 4, width: 64, height: 4)
            }
            dockPreview.isHidden = false
        case .ended:
            dockPreview.isHidden = true
            setToolbarEdge(edge)
            UISelectionFeedbackGenerator().selectionChanged()
        default: dockPreview.isHidden = true
        }
    }

    private func layoutToolbar(at edge: LiveToolbarEdge) {
        surface.toolbarEdge = edge
        grip.accessibilityValue = edge.title
        grip.menu = UIMenu(title: "Toolbar position", children: LiveToolbarEdge.allCases.map { item in
            UIAction(title: item.title, image: UIImage(systemName: item.symbol), state: item == edge ? .on : .off) { [weak self] _ in
                self?.setToolbarEdge(item)
            }
        })
        NSLayoutConstraint.deactivate(dockConstraints)
        let horizontal = edge.horizontal
        toolbar.axis = horizontal ? .horizontal : .vertical
        feature(StudioInkPalettes.self)?.setToolbarAxis(toolbar.axis)
        let content = scroll.contentLayoutGuide
        let frame = scroll.frameLayoutGuide
        let inset = StudioToolbarContents.endPadding
        let length = horizontal ? scroll.widthAnchor.constraint(equalTo: toolbar.widthAnchor, constant: 2 * inset)
                                : scroll.heightAnchor.constraint(equalTo: toolbar.heightAnchor, constant: 2 * inset)
        length.priority = .defaultHigh
        dockConstraints = [
            length,
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: horizontal ? inset : 0),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: horizontal ? -inset : 0),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: horizontal ? 0 : inset),
            toolbar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: horizontal ? 0 : -inset)
        ]
        if horizontal {
            dockConstraints += [
                scroll.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
                scroll.widthAnchor.constraint(lessThanOrEqualTo: surface.widthAnchor, constant: -2 * inset),
                scroll.heightAnchor.constraint(equalToConstant: toolbar.thickness), toolbar.heightAnchor.constraint(equalTo: frame.heightAnchor),
                edge == .top ? scroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 3)
                             : scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -3)
            ]
        } else {
            dockConstraints += [
                scroll.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
                scroll.heightAnchor.constraint(lessThanOrEqualTo: surface.heightAnchor, constant: -2 * inset),
                scroll.widthAnchor.constraint(equalToConstant: toolbar.thickness), toolbar.widthAnchor.constraint(equalTo: frame.widthAnchor),
                edge == .left ? scroll.leftAnchor.constraint(equalTo: surface.leftAnchor, constant: 3)
                              : scroll.rightAnchor.constraint(equalTo: surface.rightAnchor, constant: -3)
            ]
        }
        NSLayoutConstraint.activate(dockConstraints)
        fitToolbar()
        scroll.setContentOffset(.zero, animated: false)
    }
}

@MainActor
final class StudioInkView: UIView {
    var strokes: [LiveInkStroke] = [] { didSet { setNeedsDisplay() } }
    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        LiveInkRenderer.draw(strokes, in: context, size: bounds.size)
    }
}

@MainActor
final class StudioTouchView: UIView {
    var changed: ((UITouch.Phase, CGPoint, UITouch.TouchType) -> Void)?
    var laserDot: LiveLaserDot? {
        didSet {
            guard oldValue != laserDot else { return }
            for point in [oldValue?.point, laserDot?.point].compactMap({ $0 }) {
                setNeedsDisplay(LiveInkRenderer.laserBounds(at: point, size: bounds.size).insetBy(dx: -1, dy: -1))
            }
        }
    }
    override func draw(_ rect: CGRect) {
        guard let laserDot, let context = UIGraphicsGetCurrentContext() else { return }
        LiveInkRenderer.drawLaser(laserDot, in: context, size: bounds.size)
    }

    private var primary: UITouch?
    func cancelContact() {
        guard let touch = primary else { return }
        primary = nil
        changed?(.cancelled, touch.location(in: self), touch.type)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard primary == nil, let first = touches.first else { return }
        primary = first
        changed?(.began, first.location(in: self), first.type)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { deliver(touches, .moved) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { deliver(touches, .ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { deliver(touches, .cancelled) }
    private func deliver(_ touches: Set<UITouch>, _ phase: UITouch.Phase) {
        guard let touch = primary, touches.contains(touch) else { return }
        changed?(phase, touch.location(in: self), touch.type)
        if phase == .ended || phase == .cancelled { primary = nil }
    }
}
