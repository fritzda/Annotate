import SwiftUI
import UIKit

@MainActor
final class StudioInkPalettes: LiveStudioFeature {
    struct Palette {
        let name: String
        let hex: [UInt32]
    }
    static let presets = [
        Palette(name: "Essentials", hex: [0xE23845,0xFAAF20,0x1767D5,0x1BA75B,0xFFFFFF]),
        Palette(name: "Neon", hex: [0xB5EE00,0xF5379D,0x10DAEA,0x9C54F6,0xFF7800]),
        Palette(name: "Dusk", hex: [0xFF705D,0xFFAF22,0xD94393,0x8052D7,0x17B3A4]),
        Palette(name: "Pastel", hex: [0xFFA987,0x78DDBE,0x8FC9FA,0xBCABF7,0xF4DA84]),
        Palette(name: "Contrast", hex: [0xFFFFFF,0x17191B,0xF0CD16,0x3167A4,0xD85C46])
    ]
    private struct Selection: Codable {
        var palette = 0
        var slot = 0
        var edits: [String: UInt32] = [:]
    }
    private unowned let studio: LiveStudioPad
    private let preference: StudioPreference<Selection>
    private var selection: Selection
    private var buttons: [InkSwatchButton] = []

    convenience init(studio: LiveStudioPad) {
        self.init(studio: studio, defaults: .standard)
    }

    init(studio: LiveStudioPad, defaults: UserDefaults) {
        self.studio = studio
        preference = StudioPreference("inkPalette", default: Selection(), defaults: defaults)
        selection = preference.value
        if !Self.presets.indices.contains(selection.palette) { selection.palette = 0 }
        if !(0..<5).contains(selection.slot) { selection.slot = 0 }
        studio.color = swatch(selection.slot)
        studio.onPickerInkColor = { [weak self] in self?.rememberPickerColor($0) }
    }
    private func hex(at slot: Int) -> UInt32 {
        selection.edits["\(selection.palette).\(slot)"] ?? Self.presets[selection.palette].hex[slot]
    }
    func swatch(_ slot: Int) -> UIColor {
        let n = hex(at: slot)
        return UIColor(red: CGFloat((n >> 16) & 255) / 255, green: CGFloat((n >> 8) & 255) / 255,
                       blue: CGFloat(n & 255) / 255, alpha: 1)
    }
    func toolbarButtons() -> [UIButton] {
        buttons = (0..<5).map { index in
            let button = InkSwatchButton(type: .custom)
            button.accessibilityLabel = "Ink color \(index + 1)"
            button.addAction(UIAction { [weak self] _ in self?.select(slot: index) }, for: .touchUpInside)
            return button
        }
        updateButtons()
        return buttons
    }
    private func select(slot: Int) {
        selection.slot = slot
        saveSelection()
        studio.setInkColor(swatch(slot))
    }

    private func saveSelection() {
        preference.value = selection
        updateButtons()
    }
    private func preset(_ index: Int) {
        selection.palette = index
        select(slot: selection.slot)
    }
    private func updateButtons() {
        for (index, button) in buttons.enumerated() {
            button.ink = swatch(index)
            button.isSelected = index == selection.slot
            button.accessibilityTraits = button.isSelected ? [.button, .selected] : .button
            button.accessibilityValue = button.ink.accessibilityName
            button.setNeedsDisplay()
        }
    }

    func setSelectedColor(_ color: UIColor) {
        selection.edits["\(selection.palette).\(selection.slot)"] = Self.hex(color)
        select(slot: selection.slot)
    }

    private static func hex(_ color: UIColor) -> UInt32 {
        CanvasInk.color(color).prefix(3).reduce(UInt32(0)) { ($0 << 8) | UInt32(($1 * 255).rounded()) }
    }

    private func rememberPickerColor(_ color: UIColor) {
        let rgb = Self.hex(color)
        guard hex(at: selection.slot) != rgb else { return }
        if let match = Self.presets[selection.palette].hex.indices.first(where: { hex(at: $0) == rgb }) {
            selection.slot = match
        } else {
            selection.edits["\(selection.palette).\(selection.slot)"] = rgb
        }
        saveSelection()
    }
    func paletteMenu() -> UIMenu {
        let presets = Self.presets.enumerated().map { index, preset in
            UIAction(title: preset.name, state: selection.palette == index ? .on : .off) { [weak self] _ in self?.preset(index) }
        }
        let edit = UIAction(title: "Edit selected color…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
            guard let self else { return }
            let slot = selection.slot, palette = selection.palette
            studio.present(SwatchEditor(initial: Color(uiColor: swatch(slot))) { [weak self] color in
                guard let self, selection.slot == slot, selection.palette == palette else { return }
                setSelectedColor(UIColor(color))
            })
        }
        return UIMenu(title: "Ink palette", image: UIImage(systemName: "paintpalette"), children: presets + [edit])
    }
    func items(in section: StudioMenuSection) -> [UIMenuElement] { section == .ink ? [paletteMenu()] : [] }
}

@MainActor
private final class InkSwatchButton: UIButton {
    var ink = UIColor.clear

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) {
            (button: InkSwatchButton, _) in button.setNeedsDisplay()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        let disc = CGRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
        let swatch = UIBezierPath(ovalIn: disc)
        ink.setFill()
        swatch.fill()
        UIColor.label.setStroke()
        swatch.lineWidth = 1
        swatch.stroke()
        if isSelected {
            let ring = UIBezierPath(ovalIn: disc.insetBy(dx: -4, dy: -4))
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}

private struct SwatchEditor: View {
    @State private var color: Color
    let change: (Color) -> Void
    init(initial: Color, change: @escaping (Color) -> Void) {
        _color = State(initialValue: initial)
        self.change = change
    }
    var body: some View {
        StudioControlSheet("Toolbar ink") {
            ColorPicker("Selected color", selection: $color, supportsOpacity: false)
                .onChange(of: color) { _, value in change(value) }
        }
    }
}
