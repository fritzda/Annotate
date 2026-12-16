import UIKit

/// Offscreen UIKit checks. Build with the iPad app sources as described in InkPaletteChecks.
@main @MainActor
enum AdaptiveToolbarChecks {
    static func main() {
        let defaults = UserDefaults.standard
        let paletteKey = "annotate.studio.inkPalette"
        let savedPalette = defaults.object(forKey: paletteKey)
        defer { defaults.set(savedPalette, forKey: paletteKey) }
        defaults.removeObject(forKey: paletteKey)
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!
        let original = studio.toolbarEdge
        defer { studio.setToolbarEdge(original) }
        for edge in LiveToolbarEdge.allCases {
            studio.setToolbarEdge(edge)
            for length in [320, 375, 480, 600, 768, 820, 900, 1366, 320] {
                let size = edge.horizontal ? CGSize(width: length, height: 650) : CGSize(width: 650, height: length)
                let mounted = measure(controller, size: size)
                let ids = mounted.compactMap(\.accessibilityIdentifier)
                precondition(ids.contains("studio.\(studio.tool.rawValue)") && ids.contains("studio.settings"))
                if length == 320 {
                    precondition(ids.contains("studio.moreTools") && ids.contains("studio.inkColors"))
                    precondition(!ids.contains("studio.filledRectangle") && !ids.contains("studio.temporaryArrow"))
                } else if length == 820 {
                    precondition(ids.contains("studio.laser") && ids.contains("studio.rectangle"),
                                 "A typical iPad rail should expose the laser and a drawing shape directly")
                } else if length == 900 {
                    precondition(ids.contains("studio.rectangle") && ids.contains("studio.ellipse") && ids.contains("studio.arrow"))
                    precondition(!ids.contains("studio.filledRectangle") && !ids.contains("studio.filledEllipse") && !ids.contains("studio.temporaryArrow"))
                } else if length == 1366 {
                    precondition(LiveStudioTool.allCases.allSatisfy { ids.contains("studio." + $0.rawValue) })
                    precondition(mounted.contains { $0.accessibilityLabel == "Ink color 5" } && !ids.contains("studio.moreTools"))
                }
            }
        }
        controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        controller.view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        controller.updateTraitsIfNeeded()
        controller.view.updateTraitsIfNeeded()
        for item in measure(controller, size: CGSize(width: 940, height: 780)) {
            precondition(item.bounds.width >= 44 && item.bounds.height >= 44)
        }
        controller.traitOverrides.preferredContentSizeCategory = .large
        controller.view.traitOverrides.preferredContentSizeCategory = .large
        controller.updateTraitsIfNeeded()
        controller.view.updateTraitsIfNeeded()
        checkToolAccess(controller)
        checkNativePopoverAnchors(controller)
        checkLongPalette(defaults: defaults, key: paletteKey)
        print("PASS all edges and eight window lengths, compact tools and swatches, accessibility-sized touch targets, grouped variants, mini toolbar, command and custom-palette access")
    }

    private static func checkNativePopoverAnchors(_ controller: LiveCanvasController) {
        let studio = controller.studio!
        studio.setToolbarEdge(.left)
        let wide = CGSize(width: 610, height: 1366)
        let compact = CGSize(width: 610, height: 420)
        let minimal = CGSize(width: 610, height: 208)
        let wideControls = measure(controller, size: wide)
        let add = wideControls.first { $0.accessibilityIdentifier == "studio.addInkColor" }!
        let swatch = wideControls.first { $0.accessibilityLabel == "Ink color 5" }!
        let clear = wideControls.first { $0.accessibilityLabel == "Clear annotations" }!
        let compactControls = measure(controller, size: compact)
        let colors = compactControls.first { $0.accessibilityIdentifier == "studio.inkColors" }!
        let more = compactControls.first { $0.accessibilityIdentifier == "studio.moreTools" }!
        for source in [add, swatch] {
            measure(controller, size: wide)
            let picker = UIColorPickerViewController()
            picker.modalPresentationStyle = .popover
            let popover = picker.popoverPresentationController!
            studio.toolbar.anchor(popover, to: source, fallback: colors)
            precondition(popover.sourceView === source)
            for (size, target) in [(compact, colors), (minimal, more), (compact, colors), (wide, source)] {
                measure(controller, size: size)
                precondition(popover.sourceView === target && target.isDescendant(of: studio.toolbar))
            }
        }
        let sheet = UIAlertController(title: "Clear annotations?", message: nil, preferredStyle: .actionSheet)
        // Catalyst can host an action sheet in its own window. Exercise its iPad popover presentation here.
        let popover = sheet.popoverPresentationController ?? UIPopoverPresentationController(presentedViewController: sheet, presenting: controller)
        studio.toolbar.anchor(popover, to: clear)
        measure(controller, size: compact)
        precondition(popover.sourceView === more)
        measure(controller, size: wide)
        precondition(popover.sourceView === clear)
    }

    @discardableResult private static func measure(_ controller: LiveCanvasController, size: CGSize) -> [UIButton] {
        let studio = controller.studio!
        controller.view.frame = CGRect(origin: .zero, size: size)
        // Exercise the connected toolbar hierarchy without opening a network session.
        controller.positionSettings(in: studio.toolbar)
        let scroll = studio.toolbar.superview as! UIScrollView
        scroll.isHidden = false
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let box = studio.surface.convert(studio.surface.bounds, to: scroll.superview)
        precondition(box.contains(scroll.frame), "Dock outside the canvas at \(size), \(studio.toolbarEdge)")
        precondition(scroll.contentSize.width <= scroll.bounds.width + 0.5 && scroll.contentSize.height <= scroll.bounds.height + 0.5,
                     "Required toolbar controls overflow the window at \(size), \(studio.toolbarEdge)")
        func controls(in stack: UIStackView) -> [UIButton] {
            stack.arrangedSubviews.flatMap { view -> [UIButton] in
                if let group = view as? UIStackView { return controls(in: group) }
                return [view as! UIButton]
            }
        }
        let mounted = controls(in: studio.toolbar)
        let accessible = controller.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if !accessible {
            let horizontal = studio.toolbarEdge.horizontal
            precondition((horizontal ? scroll.bounds.height : scroll.bounds.width) == 38)
            let length = horizontal ? scroll.bounds.width : scroll.bounds.height
            let available = horizontal ? box.width : box.height
            if available > 250 { precondition(length <= available * 0.78) }
        }
        var ends: [CGFloat] = []
        for button in mounted {
            let rect = button.convert(button.bounds, to: scroll)
            let isInk = button.isDescendant(of: studio.feature(StudioInkPalettes.self)!.toolbarGroup())
            let expected: CGFloat = accessible ? 44 : isInk ? 28 : 34
            precondition(rect.width == expected && rect.height == expected && scroll.bounds.contains(rect),
                         "\(button.accessibilityLabel ?? "Unnamed control") at \(rect) exceeds \(scroll.bounds)")
            let horizontal = studio.toolbarEdge.horizontal
            let start = horizontal ? rect.minX : rect.minY
            if let end = ends.last { precondition((-0.5...2.5).contains(start - end), "Unexpected gap or overlap in dock") }
            ends.append(horizontal ? rect.maxX : rect.maxY)
        }
        return mounted
    }

    private static func checkToolAccess(_ controller: LiveCanvasController) {
        let studio = controller.studio!
        studio.setToolbarEdge(.left)
        for height in [320, 900] {
            let size = CGSize(width: 610, height: height)
            _ = measure(controller, size: size)
            for tool in LiveStudioTool.allCases {
                let menus = studio.toolbar.overflowMenu()
                let menuActions = actions(in: menus)
                let choice = menuActions.first { $0.title == tool.title }!
                UIControl().sendAction(choice)
                let mounted = measure(controller, size: size)
                let button = mounted.first { $0.accessibilityIdentifier == "studio." + tool.rawValue } as! StudioToolButton
                precondition(studio.tool == tool && button.accessibilityTraits.contains(.selected))
                precondition(button.inspect != nil && studio.toolbar.anchor(for: button) === button)
                let gestures = button.gestureRecognizers ?? []
                precondition(gestures.contains { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 })
                precondition(gestures.contains { $0 is UILongPressGestureRecognizer })
                let reachable = Set(menuActions.map(\.title) + mounted.compactMap(\.accessibilityLabel))
                for label in ["Undo", "Redo", "Clear annotations", "Hide annotations", "Drawings and screenshots", "Settings", "Toolbar position"] {
                    precondition(reachable.contains(label), "\(label) missing at \(size)")
                }
            }
        }
        studio.select(.filledRectangle)
        studio.select(.pen)
        let mounted = measure(controller, size: CGSize(width: 610, height: 900))
        let rectangle = mounted.first { $0.accessibilityIdentifier == "studio.filledRectangle" }!
        rectangle.sendActions(for: .touchUpInside)
        precondition(studio.tool == .filledRectangle, "Tapping the family must retain its last-used variant")
        let toolMenu = studio.toolbar.overflowMenu().children.first as! UIMenu
        let families = toolMenu.children.compactMap { $0 as? UIMenu }
        for (title, variants) in [("Rectangles", ["Rectangle", "Filled rectangle"]), ("Ellipses", ["Ellipse", "Filled ellipse"]),
                                  ("Arrows", ["Arrow", "Temporary arrow"])] {
            precondition(families.first { $0.title == title }.map { actions(in: $0).map(\.title) } == variants)
        }
    }

    private static func checkLongPalette(defaults: UserDefaults, key: String) {
        var book = StudioPaletteBook()
        for rgb: UInt32 in 0..<20 { book.add(0x225500 + rgb) }
        precondition(book.saveAs("Workshop"))
        defaults.set(try! JSONEncoder().encode(book), forKey: key)
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!
        let inks = studio.feature(StudioInkPalettes.self)!
        studio.setToolbarEdge(.right)
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 18, left: 7, bottom: 16, right: 7)
        for height in [320, 650, 900] {
            let size = CGSize(width: 450, height: height)
            let mounted = measure(controller, size: size)
            let menu = inks.inkMenu()
            let colors = actions(in: menu.children.first as! UIMenu)
            precondition(colors.count == 25 && actions(in: menu).contains { $0.title == "Add ink color…" })
            let picker = mounted.first { $0.accessibilityIdentifier == "studio.inkColors" }!
            precondition(picker.showsMenuAsPrimaryAction && picker.accessibilityValue?.contains("Workshop") == true)
            UIControl().sendAction(colors.last!)
            precondition(inks.toolbarButtons().last?.isSelected == true && studio.color.isEqual(inks.swatch(24)))
            precondition(picker.image(for: .normal) == nil, "A hidden ink color must be shown on the chooser")
            UIControl().sendAction(colors.first!)
            let firstInk = inks.toolbarButtons().first!
            precondition(firstInk.isSelected)
            precondition((picker.image(for: .normal) != nil) == mounted.contains(firstInk),
                         "Show the palette symbol when a separate swatch already shows the current ink")
        }
    }

    private static func actions(in menu: UIMenu) -> [UIAction] {
        menu.children.flatMap { element -> [UIAction] in
            if let submenu = element as? UIMenu { return actions(in: submenu) }
            return [element as! UIAction]
        }
    }
}
