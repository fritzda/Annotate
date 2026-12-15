import UIKit

@MainActor
final class StudioInkPalettes: NSObject, LiveStudioFeature, UIColorPickerViewControllerDelegate {
    static let presets = StudioPaletteBook.presets
    private unowned let studio: LiveStudioPad
    private let preference: StudioPreference<StudioPaletteBook>
    private var book: StudioPaletteBook
    private var buttons: [InkSwatchButton] = []
    private let group = UIStackView()
    private let add = UIButton(type: .system)
    private let chooser = UIButton(type: .system)
    private var groupSizes: [NSLayoutConstraint] = []
    private weak var editor: UIColorPickerViewController?
    private var editingPalette = ""
    private var editingSlot: Int?

    convenience init(studio: LiveStudioPad) { self.init(studio: studio, defaults: .standard) }
    init(studio: LiveStudioPad, defaults: UserDefaults) {
        self.studio = studio
        preference = StudioPreference("inkPalette", default: StudioPaletteBook(), defaults: defaults)
        book = preference.value
        book.normalize()
        super.init()
        studio.color = swatch(book.slot)
        studio.onPickerInkColor = { [weak self] in self?.rememberPickerColor($0) }
        group.spacing = 0
        group.alignment = .center
        group.accessibilityIdentifier = "studio.inkPalette"
        add.setImage(UIImage(systemName: "plus.circle.dashed"), for: .normal)
        add.accessibilityLabel = "Add ink color"
        add.accessibilityIdentifier = "studio.addInkColor"
        add.addAction(UIAction { [weak self] _ in self?.openColor(slot: nil) }, for: .touchUpInside)
        chooser.setImage(UIImage(systemName: "paintpalette"), for: .normal)
        chooser.accessibilityLabel = "Choose palette"
        chooser.accessibilityIdentifier = "studio.choosePalette"
        chooser.showsMenuAsPrimaryAction = true
        chooser.menu = deferredMenu(for: nil)
        group.addArrangedSubview(add)
        group.addArrangedSubview(chooser)
        updateButtons()
    }

    private static func color(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    private static func hex(_ value: UIColor) -> UInt32 {
        CanvasInk.color(value).prefix(3).reduce(UInt32(0)) { ($0 << 8) | UInt32(($1 * 255).rounded()) }
    }
    func swatch(_ index: Int) -> UIColor { Self.color(book.colors[index]) }
    func toolbarButtons() -> [UIButton] { buttons }
    func toolbarGroup() -> UIStackView { group }
    func setToolbarAxis(_ axis: NSLayoutConstraint.Axis) {
        group.axis = axis
        NSLayoutConstraint.deactivate(groupSizes)
        groupSizes = group.arrangedSubviews.flatMap { element in
            [element.widthAnchor.constraint(equalToConstant: axis == .horizontal ? 30 : 44),
             element.heightAnchor.constraint(equalToConstant: axis == .horizontal ? 44 : 30)]
        }
        NSLayoutConstraint.activate(groupSizes)
    }

    private func updateButtons() {
        let colors = book.colors
        let changedCount = colors.count != buttons.count
        while buttons.count > colors.count { buttons.removeLast().removeFromSuperview() }
        while buttons.count < colors.count {
            let index = buttons.count
            let control = InkSwatchButton(type: .custom)
            control.accessibilityLabel = "Ink color \(index + 1)"
            control.accessibilityHint = "Touch and hold for palette options."
            control.addAction(UIAction { [weak self] _ in self?.select(index) }, for: .touchUpInside)
            control.menu = deferredMenu(for: index)
            buttons.append(control)
            group.insertArrangedSubview(control, at: index)
        }
        for (index, control) in buttons.enumerated() {
            control.ink = Self.color(colors[index])
            control.isSelected = index == book.slot
            control.accessibilityTraits = control.isSelected ? [.button, .selected] : .button
            control.accessibilityValue = control.ink.accessibilityName
            control.setNeedsDisplay()
        }
        chooser.accessibilityValue = book.name
        if changedCount { setToolbarAxis(group.axis) }
    }
    private func apply() {
        preference.value = book
        updateButtons()
        studio.setInkColor(swatch(book.slot))
    }
    private func select(_ index: Int) {
        guard book.colors.indices.contains(index) else { return }
        book.slot = index
        apply()
    }
    func setSelectedColor(_ color: UIColor) {
        book.replaceColor(at: book.slot, with: Self.hex(color))
        apply()
    }
    private func rememberPickerColor(_ color: UIColor) {
        let rgb = Self.hex(color), colors = book.colors
        guard colors[book.slot] != rgb else { return }
        if let index = colors.firstIndex(of: rgb) { book.slot = index }
        else { book.replaceColor(at: book.slot, with: rgb) }
        preference.value = book
        updateButtons()
    }

    private func deferredMenu(for slot: Int?) -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            complete(self?.paletteMenu(editing: slot).children ?? [])
        }])
    }
    func paletteMenu(editing slot: Int? = nil) -> UIMenu {
        var items: [UIMenuElement] = Self.presets.indices.map { index in
            UIAction(title: Self.presets[index].name, image: Self.preview(book.presetColors(index)),
                     state: book.customID == nil && book.palette == index ? .on : .off) { [weak self] _ in
                guard let self else { return }
                book.choose(preset: index)
                apply()
            }
        }
        let saved = (book.saved ?? []).map { entry in
            UIAction(title: entry.name, image: Self.preview(entry.colors), state: book.customID == entry.id ? .on : .off) { [weak self] _ in
                guard let self else { return }
                book.choose(custom: entry.id)
                apply()
            }
        }
        if !saved.isEmpty { items.append(UIMenu(title: "My palettes", options: .displayInline, children: saved)) }
        let edit = UIAction(title: slot == nil ? "Edit selected color…" : "Edit this color…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
            guard let self else { return }
            openColor(slot: slot ?? book.slot)
        }
        let save = UIAction(title: "Save current palette as…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.namePalette() }
        var commands = [edit, save]
        if let id = book.customID {
            commands.append(UIAction(title: "Delete palette…", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.confirmDelete(id) })
        }
        items.append(UIMenu(title: "", options: .displayInline, children: commands))
        return UIMenu(title: "Ink palette", image: UIImage(systemName: "paintpalette"), children: items)
    }
    private static func preview(_ colors: [UInt32]) -> UIImage {
        let count = min(colors.count, 5)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8 * count + 1, height: 12)).image { _ in
            for (index, rgb) in colors.prefix(count).enumerated() {
                let circle = UIBezierPath(ovalIn: CGRect(x: 8 * index + 1, y: 2, width: 8, height: 8))
                Self.color(rgb).setFill(); circle.fill()
                UIColor.secondaryLabel.setStroke(); circle.lineWidth = 0.5; circle.stroke()
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private func openColor(slot: Int?) {
        let presenter = studio.controller.presentedViewController ?? studio.controller
        guard editor == nil, !(presenter is UIAlertController) else { return }
        let picker = UIColorPickerViewController()
        picker.selectedColor = slot.map(swatch) ?? studio.color
        picker.supportsAlpha = false
        picker.delegate = self
        picker.modalPresentationStyle = .popover
        let anchor = slot.flatMap { buttons.indices.contains($0) ? buttons[$0] : nil } ?? add
        if presenter === studio.controller, anchor.window != nil {
            picker.popoverPresentationController?.sourceView = anchor
            picker.popoverPresentationController?.sourceRect = anchor.bounds
        } else {
            picker.popoverPresentationController?.sourceView = presenter.view
            let bounds = presenter.view.bounds
            picker.popoverPresentationController?.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
            picker.popoverPresentationController?.permittedArrowDirections = []
        }
        editingSlot = slot
        editingPalette = book.identity
        editor = picker
        presenter.present(picker, animated: true)
    }
    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard viewController === editor, editingPalette == book.identity, !continuously else { return }
        if let index = editingSlot { book.slot = index; book.replaceColor(at: index, with: Self.hex(color)) }
        else { book.add(Self.hex(color)); editingSlot = book.slot }
        apply()
    }
    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        if viewController === editor { editor = nil; editingSlot = nil }
    }
    private func namePalette() {
        let identity = book.identity
        let alert = UIAlertController(title: "Save palette", message: nil, preferredStyle: .alert)
        alert.addTextField { field in field.placeholder = "Palette name"; field.autocapitalizationType = .words }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let save = UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            guard let self, book.identity == identity, let name = alert?.textFields?.first?.text, book.saveAs(name) else { return }
            apply()
        }
        save.isEnabled = false
        alert.addAction(save)
        let field = alert.textFields!.first!
        field.addAction(UIAction { [weak self, weak field, weak save] _ in save?.isEnabled = self?.book.availableName(field?.text ?? "") != nil }, for: .editingChanged)
        (studio.controller.presentedViewController ?? studio.controller).present(alert, animated: true)
    }
    private func confirmDelete(_ id: UUID) {
        let alert = UIAlertController(title: "Delete “\(book.name)”?", message: "Drawings keep their saved colors.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self, book.customID == id else { return }
            book.removeCurrentCustom()
            apply()
        })
        (studio.controller.presentedViewController ?? studio.controller).present(alert, animated: true)
    }
    func items(in section: StudioMenuSection) -> [UIMenuElement] { section == .ink ? [paletteMenu()] : [] }
}

@MainActor
private final class InkSwatchButton: UIButton {
    var ink = UIColor.clear
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (button: InkSwatchButton, _) in button.setNeedsDisplay() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        let disc = CGRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
        let swatch = UIBezierPath(ovalIn: disc)
        ink.setFill(); swatch.fill()
        UIColor.label.setStroke(); swatch.lineWidth = 1; swatch.stroke()
        if isSelected {
            let ring = UIBezierPath(ovalIn: disc.insetBy(dx: -3, dy: -3))
            ring.lineWidth = 2; ring.stroke()
        }
    }
}
