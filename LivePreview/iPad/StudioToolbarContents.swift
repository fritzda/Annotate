import UIKit

/// Keeps the tools, ink colors and commands on the dock within the current window's usable edge.
@MainActor
final class StudioToolbarContents: UIStackView {
    static let endPadding: CGFloat = 3

    static func targetSize(in traits: UITraitCollection, swatch: Bool = false) -> CGFloat {
        if traits.preferredContentSizeCategory.isAccessibilityCategory { return 44 }
        return swatch ? 28 : 34
    }

    var thickness: CGFloat { Self.targetSize(in: studio.controller.traitCollection) + 4 }
    private unowned let studio: LiveStudioPad
    let grip = UIButton(type: .system)
    private let files = UIButton(type: .system)
    private let more = UIButton(type: .system)
    private var tools: [LiveStudioTool] = []
    private var buttons: [LiveStudioTool: StudioToolButton] = [:]
    private var history: [UIButton] = []
    private var commands: [UIButton] = []
    private weak var inks: StudioInkPalettes?
    private let selectionMark = UIView()
    private var markedEdge: LiveToolbarEdge?
    private var markConstraints: [NSLayoutConstraint] = []
    private weak var anchoredPopover: UIPopoverPresentationController?
    private weak var anchoredController: UIViewController?
    private weak var requestedSource: UIView?
    private weak var compactSource: UIView?

    private static let families: [(name: String, tools: [LiveStudioTool])] = [
        ("Rectangles", [.rectangle, .filledRectangle]),
        ("Ellipses", [.ellipse, .filledEllipse]),
        ("Arrows", [.arrow, .temporaryArrow])
    ]
    private var lastVariant: [LiveStudioTool: LiveStudioTool] = [:]

    init(studio: LiveStudioPad) {
        self.studio = studio
        super.init(frame: .zero)
        alignment = .center
        spacing = 1
        selectionMark.backgroundColor = StudioRailStyle.mint
        selectionMark.isAccessibilityElement = false
        selectionMark.isUserInteractionEnabled = false
        selectionMark.layer.cornerRadius = 1.5
        selectionMark.translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    func install(features: [any LiveStudioFeature]) {
        tools = [.pen, .marker, .eraser] + features.flatMap(\.tools)
        for item in tools {
            let button = StudioToolButton(type: .system)
            button.inspect = { [weak studio] in studio?.showToolInspector(item) }
            button.setImage(UIImage(systemName: item.symbol) ?? UIImage(systemName: "pencil.tip"), for: .normal)
            button.accessibilityLabel = item.title
            button.accessibilityIdentifier = "studio." + item.rawValue
            button.accessibilityHint = "Touch and hold or tap twice for quick tool controls."
            if item == .laser {
                button.accessibilityHint = "Touch and hold or tap twice to choose a pointer color."
                button.accessibilityCustomActions?.first?.name = "Choose laser color"
            }
            button.layer.cornerRadius = 9
            button.layer.cornerCurve = .continuous
            button.addAction(UIAction { [weak studio] _ in studio?.select(item) }, for: .touchUpInside)
            buttons[item] = button
        }
        for feature in features {
            if let palette = feature as? StudioInkPalettes { inks = palette }
            else if feature is StudioEditHistory { history = feature.toolbarButtons() }
            else { commands += feature.toolbarButtons() }
        }
        files.setImage(UIImage(systemName: "folder"), for: .normal)
        files.accessibilityIdentifier = "studio.files"
        files.accessibilityLabel = "Drawings and screenshots"
        files.isPointerInteractionEnabled = true
        files.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            studio.showSettings(.files, from: anchor(for: files))
        }, for: .touchUpInside)
        more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        more.accessibilityIdentifier = "studio.moreTools"
        more.accessibilityLabel = "More tools and actions"
        more.isPointerInteractionEnabled = true
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            complete(self?.overflowMenu().children ?? [])
        }])
        for button in Array(buttons.values) + history + commands + [grip, files, more] {
            button.setPreferredSymbolConfiguration(StudioRailStyle.symbol, forImageIn: .normal)
            Self.sizeTarget(button)
        }
        grip.tintColor = StudioRailStyle.secondary
        fit()
    }

    static func sizeTarget(_ view: UIView, swatch: Bool = false) {
        let size = targetSize(in: view.traitCollection, swatch: swatch)
        let width = view.widthAnchor.constraint(equalToConstant: size)
        let height = view.heightAnchor.constraint(equalToConstant: size)
        width.identifier = "studio.railButtonSize"
        height.identifier = "studio.railButtonSize"
        NSLayoutConstraint.activate([width, height])
    }

    private static func resizeTarget(_ view: UIView, to size: CGFloat) {
        for constraint in view.constraints where constraint.identifier == "studio.railButtonSize" && constraint.constant != size {
            constraint.constant = size
        }
    }

    func selected(_ item: LiveStudioTool) {
        if let family = Self.families.first(where: { $0.tools.contains(item) }) {
            lastVariant[family.tools[0]] = item
        }
        for (tool, button) in buttons {
            let active = tool == item
            button.isSelected = active
            button.tintColor = active ? StudioRailStyle.mint : StudioRailStyle.glyph
            button.backgroundColor = active ? StudioRailStyle.selection : .clear
            button.accessibilityTraits = active ? [.button, .selected] : .button
            if tool == .laser { button.accessibilityValue = studio.color.accessibilityName }
        }
        fit()
    }

    func button(for item: LiveStudioTool) -> UIButton? { buttons[item] }

    private func positionSelectionMark(at edge: LiveToolbarEdge) {
        guard let button = buttons[studio.tool], selectionMark.superview !== button || markedEdge != edge else { return }
        NSLayoutConstraint.deactivate(markConstraints)
        selectionMark.removeFromSuperview()
        button.addSubview(selectionMark)
        if edge.horizontal {
            markConstraints = [
                selectionMark.widthAnchor.constraint(equalToConstant: 16),
                selectionMark.heightAnchor.constraint(equalToConstant: 3),
                selectionMark.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                edge == .top ? selectionMark.topAnchor.constraint(equalTo: button.topAnchor, constant: 2)
                             : selectionMark.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -2)
            ]
        } else {
            markConstraints = [
                selectionMark.widthAnchor.constraint(equalToConstant: 3),
                selectionMark.heightAnchor.constraint(equalToConstant: 16),
                selectionMark.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                edge == .left ? selectionMark.leftAnchor.constraint(equalTo: button.leftAnchor, constant: 2)
                              : selectionMark.rightAnchor.constraint(equalTo: button.rightAnchor, constant: -2)
            ]
        }
        markedEdge = edge
        NSLayoutConstraint.activate(markConstraints)
    }

    func anchor(for source: UIView) -> UIView {
        if source.isDescendant(of: self) || source.window != nil { return source }
        return more.superview === self ? more : self
    }

    /// Native presentations outlive individual dock buttons when a multitasking window changes size.
    func anchor(_ popover: UIPopoverPresentationController, to source: UIView, fallback: UIView? = nil) {
        anchoredPopover = popover
        anchoredController = popover.presentedViewController
        requestedSource = source
        compactSource = fallback
        updatePopoverAnchor()
    }

    private func updatePopoverAnchor() {
        // UIKit can replace the configured presentation controller when showing or adapting the popover.
        guard let popover = anchoredController?.popoverPresentationController ?? anchoredPopover else { return }
        let anchor: UIView
        if let requestedSource, requestedSource.isDescendant(of: self) { anchor = requestedSource }
        else if let compactSource, compactSource.isDescendant(of: self) { anchor = compactSource }
        else { anchor = more.superview === self ? more : self }
        if popover.sourceView !== anchor {
            popover.sourceView = anchor
            // UIKit tracks the button's frame even if it hasn't been laid out in its new slot yet.
            popover.sourceRect = .null
        }
    }

    func fit() {
        guard let inks else { return }
        let edge = studio.toolbarEdge
        let length = edge.horizontal ? studio.surface.bounds.width : studio.surface.bounds.height
        // Leave canvas at both ends instead of filling the whole edge with secondary commands.
        let target = Self.targetSize(in: studio.controller.traitCollection)
        let usable = max(0, length * 0.74 - 4 * Self.endPadding)
        let slots = length > 0 ? Int((usable + spacing) / (target + spacing)) : Int.max
        let gear = studio.controller.settingsButton
        let settings = gear.superview === self ? [gear] : []
        let fullCount = 1 + tools.count + history.count + inks.fullSlotCount + commands.count + 1 + settings.count
        let visible: [UIView]
        if slots >= fullCount {
            visible = [grip] + tools.compactMap { buttons[$0] } + history
                + [inks.toolbarGroup(slots: inks.fullSlotCount)] + commands + [files] + settings
        } else {
            visible = compact(slots: slots, inks: inks, settings: settings)
        }
        let swatches = inks.toolbarGroup()
        for view in visible {
            if view === swatches {
                let size = Self.targetSize(in: studio.controller.traitCollection, swatch: true)
                for swatch in swatches.arrangedSubviews { Self.resizeTarget(swatch, to: size) }
            } else {
                Self.resizeTarget(view, to: target)
            }
        }
        replaceToolbarItems(with: visible)
        positionSelectionMark(at: edge)
        updatePopoverAnchor()
    }

    private func compact(slots: Int, inks: StudioInkPalettes, settings: [UIButton]) -> [UIView] {
        let tail = [more] + settings
        let alternatives = Self.families.flatMap { family in
            family.tools.filter { $0 != (lastVariant[family.tools[0]] ?? family.tools[0]) }
        }
        let grouped = tools.filter { !alternatives.contains($0) }.compactMap { buttons[$0] }
        let fixed = 1 + grouped.count + history.count + tail.count
        if slots >= fixed + 1 {
            let inkSlots = min(slots - fixed, inks.fullSlotCount)
            let extra = Array(([files] + commands).prefix(slots - fixed - inkSlots))
            let drawingControls: [UIView] = [grip] + grouped + history
            return drawingControls + [inks.toolbarGroup(slots: inkSlots)] + extra + tail
        }

        guard let active = buttons[studio.tool] else { return tail }
        guard slots >= tail.count + 2 else { return [active] + tail }
        let handle = slots >= tail.count + 3 ? [grip] : []
        let available = slots - handle.count - tail.count - 1  // one slot for ink
        let directHistory = Array(history.prefix(available - 1))
        // Keep the pointer and recent shape variants under the hand before using extra slots for swatches.
        let primary = [LiveStudioTool.pen, .marker, .eraser, .cursor, .laser,
                       lastVariant[.rectangle] ?? .rectangle, lastVariant[.arrow] ?? .arrow].filter { $0 != studio.tool }
        let choices = ([studio.tool] + primary).prefix(available - directHistory.count)
        let directTools = tools.filter(choices.contains).compactMap { buttons[$0] }
        let inkSlots = 1 + available - directTools.count - directHistory.count
        return handle + directTools + directHistory + [inks.toolbarGroup(slots: inkSlots)] + tail
    }

    func overflowMenu() -> UIMenu {
        func choose(_ item: LiveStudioTool) -> UIAction {
            UIAction(title: item.title, image: UIImage(systemName: item.symbol), state: studio.tool == item ? .on : .off) { [weak studio] _ in
                studio?.select(item)
            }
        }
        var entries: [UIMenuElement] = []
        for tool in tools {
            if let family = Self.families.first(where: { $0.tools.contains(tool) }) {
                if tool == family.tools[0] {
                    entries.append(UIMenu(title: family.name, image: UIImage(systemName: tool.symbol), children: family.tools.map(choose)))
                }
            } else { entries.append(choose(tool)) }
        }
        var menus: [UIMenuElement] = [UIMenu(title: "Drawing tools", options: .displayInline, children: entries)]
        if let inks, !inks.toolbarGroup().isDescendant(of: self) { menus.append(inks.inkMenu()) }
        let actions = (history + commands + [files]).filter { $0.superview !== self }.map { button in
            UIAction(title: button.accessibilityLabel ?? "", image: button.image(for: .normal),
                     attributes: button.isEnabled ? [] : .disabled) { [weak button] _ in button?.sendActions(for: .touchUpInside) }
        }
        if !actions.isEmpty { menus.append(UIMenu(title: "", options: .displayInline, children: actions)) }
        if grip.superview !== self, let position = grip.menu { menus.append(position) }
        return UIMenu(children: menus)
    }
}

extension UIStackView {
    /// Keep existing views and their gestures or open popovers anchored whenever their slot survives a resize.
    func replaceToolbarItems(with views: [UIView]) {
        guard views != arrangedSubviews else { return }
        for old in arrangedSubviews where !views.contains(old) { old.removeFromSuperview() }
        for (index, view) in views.enumerated() {
            if arrangedSubviews.indices.contains(index), arrangedSubviews[index] === view { continue }
            if view.superview === self { removeArrangedSubview(view) }
            insertArrangedSubview(view, at: index)
        }
    }
}
