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
    private let preference = StudioPreference("inkPalette", default: Selection())
    private var selection: Selection
    private var buttons: [UIButton] = []

    init(studio: LiveStudioPad) {
        self.studio = studio
        selection = preference.value
        if !Self.presets.indices.contains(selection.palette) { selection.palette = 0 }
        if !(0..<5).contains(selection.slot) { selection.slot = 0 }
        studio.color = swatch(selection.slot)
    }
    func swatch(_ slot: Int) -> UIColor {
        let n = selection.edits[String(selection.palette) + "." + String(slot)] ?? Self.presets[selection.palette].hex[slot]
        return UIColor(red: CGFloat((n >> 16) & 255) / 255, green: CGFloat((n >> 8) & 255) / 255,
                       blue: CGFloat(n & 255) / 255, alpha: 1)
    }
    func toolbarButtons() -> [UIButton] {
        buttons = (0..<5).map { index in
            let b = UIButton(type: .system)
            b.addAction(UIAction { [weak self] _ in self?.select(slot: index) }, for: .touchUpInside)
            return b
        }
        refresh()
        return buttons
    }
    private func select(slot: Int) {
        selection.slot = slot
        preference.value = selection
        studio.setInkColor(swatch(slot))
    }
    private func preset(_ index: Int) {
        selection.palette = index
        select(slot: selection.slot)
    }
    func refresh() {
        for (i,b) in buttons.enumerated() {
            let image = UIImage(systemName: i == selection.slot ? "checkmark.circle.fill" : "circle.fill")
            b.setImage(image, for: .normal)
            b.tintColor = swatch(i)
            b.accessibilityLabel = "Ink color " + String(i + 1)
            b.accessibilityTraits = i == selection.slot ? [.button,.selected] : .button
        }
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
                let components = CanvasInk.color(UIColor(color))
                let rgb = components.prefix(3).reduce(UInt32(0)) { ($0 << 8) | UInt32(($1 * 255).rounded()) }
                selection.edits[String(palette) + "." + String(slot)] = rgb
                select(slot: slot)
            })
        }
        return UIMenu(title: "Ink palette", image: UIImage(systemName: "paintpalette"), children: presets + [edit])
    }
    func items(in section: StudioMenuSection) -> [UIMenuElement] { section == .ink ? [paletteMenu()] : [] }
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
