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
    let toolbar = UIStackView()
    private let scroll = UIScrollView()
    private let filesButton = UIButton(type: .system)
    private weak var panel: UIViewController?
    var toolbarSettings: ((LiveStudioPad) -> AnyView)?
    private var toolButtons: [LiveStudioTool: UIButton] = [:]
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
        touchView.isMultipleTouchEnabled = true
        touchView.changed = { [weak self] phase, location, type in
            self?.trackShape(phase: phase, location: location, type: type)
        }
        controller.onVectorRestore = { [weak self] in self?.restoreVectors($0) }
        input.additionalStrokes = { [weak self] in self?.vectors ?? [] }
        controller.onAdditionalControl = { [weak self] data in
            guard let self, let command = LiveStudioCommand.read(data, epoch: self.controller.activeDisplayEpoch) else { return }
            _ = self.features.contains { $0.receive(command) }
        }
        configureToolbar()
        features = LiveStudioFeatures.types.map { $0.init(studio: self) }
        rebuildToolbar()
        select(.pen)
    }

    func select(_ next: LiveStudioTool) {
        if tool != next { cancelDraft() }
        tool = next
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
        surface.toolbarInset = ready ? 54 : 0
        applyVisibility()
        for (item, button) in toolButtons {
            button.isSelected = item == tool
            button.tintColor = item == tool ? .white : .label
            button.backgroundColor = item == tool ? .systemBlue : .clear
            button.accessibilityTraits = item == tool ? [.button, .selected] : .button
        }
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
        guard let button = toolButtons[item] else { return }
        if tool != item { select(item) }
        controller.dismissNativePicker()
        let content = StudioToolInspector(studio: self, tool: item)
        let height: CGFloat = switch item {
        case .cursor: 490
        case .eraser: 200
        case .filledRectangle, .filledEllipse: 316
        default: 420
        }
        showPanel(content, from: button, size: CGSize(width: 360, height: height))
    }

    private func showPanel<V: View>(_ content: V, from source: UIView, size: CGSize) {
        guard source.window != nil, controller.presentedViewController == nil else { return }
        let host = StudioPanelHost(rootView: content)
        host.modalPresentationStyle = .popover
        host.overrideUserInterfaceStyle = controller.overrideUserInterfaceStyle
        // The popover constrains this ideal size to the current window as Split View or Stage Manager resizes.
        host.preferredContentSize = size
        if let popover = host.popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = source.bounds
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
        touchView.isUserInteractionEnabled = ready && ((!tool.isPencilKit && visible) || tool == .cursor)
        canvas.drawingGestureRecognizer.isEnabled = visible && tool.isPencilKit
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
        guard phase != .cancelled, ready, visible, let shape = shapes[tool],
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
        let stroke = LiveInkStroke(points: [anchor, p], width: CanvasInk.width(currentStyle.width, in: size),
                                   color: CanvasInk.color(color, opacity: currentStyle.opacity), shape: shape)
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
        scroll.backgroundColor = .secondarySystemBackground
        scroll.layer.cornerRadius = 17
        scroll.layer.cornerCurve = .continuous
        scroll.accessibilityIdentifier = "studioToolbar"
        scroll.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(scroll)
        toolbar.spacing = 2
        toolbar.alignment = .center
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(toolbar)
        let safe = parent.safeAreaLayoutGuide
        let width = scroll.widthAnchor.constraint(equalTo: toolbar.widthAnchor, constant: 12)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -3),
            scroll.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -12),
            width, scroll.heightAnchor.constraint(equalToConstant: 48),
            toolbar.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 6),
            toolbar.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            toolbar.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            toolbar.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            toolbar.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])
    }

    private func rebuildToolbar() {
        for item in [.pen, .marker, .eraser] + features.flatMap(\.tools) where toolButtons[item] == nil {
            let button = StudioToolButton(type: .system)
            button.inspect = { [weak self] in self?.showToolInspector(item) }
            button.setImage(UIImage(systemName: item.symbol) ?? UIImage(systemName: "pencil.tip"), for: .normal)
            button.accessibilityLabel = item.title
            button.accessibilityIdentifier = "studio." + item.rawValue
            button.accessibilityHint = "Touch and hold or tap twice for tool settings."
            button.layer.cornerRadius = 10
            button.addAction(UIAction { [weak self] _ in self?.select(item) }, for: .touchUpInside)
            toolButtons[item] = button
            addButton(button)
        }
        for feature in features {
            if let palettes = feature as? StudioInkPalettes { toolbar.addArrangedSubview(palettes.toolbarGroup()) }
            else { for button in feature.toolbarButtons() { addButton(button) } }
        }
        filesButton.setImage(UIImage(systemName: "folder"), for: .normal)
        filesButton.accessibilityIdentifier = "studio.files"
        filesButton.accessibilityLabel = "Drawings and screenshots"
        filesButton.isPointerInteractionEnabled = true
        filesButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            showSettings(.files, from: filesButton)
        }, for: .touchUpInside)
        addButton(filesButton)
    }

    private func addButton(_ button: UIButton) {
        toolbar.addArrangedSubview(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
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
    private var primary: UITouch?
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
