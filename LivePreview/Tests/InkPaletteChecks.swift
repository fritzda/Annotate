import PencilKit
import UIKit

/// Runs offscreen with the iPad app sources on a UIKit target, including Mac Catalyst.
@main @MainActor
private enum InkPaletteChecks {
    static func main() {
        let domain = "annotate.tests.ink-palettes.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!
        let inks = StudioInkPalettes(studio: studio, defaults: defaults)
        let buttons = inks.toolbarButtons()
        precondition(buttons.count == 5)
        expectSelection(0, in: buttons)
        let whiteOutline = outlinePixels(buttons[4], dark: false)
        precondition(whiteOutline > 16, "White ink needs a visible boundary on light chrome")
        buttons[4].sendActions(for: .touchUpInside)
        expectSelection(4, in: buttons)
        precondition(outlinePixels(buttons[4], dark: false) > whiteOutline + 16,
                     "The selected white swatch needs an additional visible mark")

        studio.select(.marker)
        buttons[3].sendActions(for: .touchUpInside)
        expectSelection(3, in: buttons)
        precondition(studio.tool == .marker && rgb((studio.canvas.tool as! PKInkingTool).color) == 0x1BA75B)
        inks.setSelectedColor(UIColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        precondition(rgb((studio.canvas.tool as! PKInkingTool).color) == 0x336699)
        choose("Contrast", in: inks)
        expectSelection(3, in: buttons)
        precondition(rgb(studio.color) == 0x3167A4)
        precondition(outlinePixels(buttons[1], dark: true) > 16, "Dark ink needs a visible boundary on dark chrome")
        inks.setSelectedColor(.yellow)
        choose("Essentials", in: inks)
        precondition(rgb(studio.color) == 0x336699)
        choose("Contrast", in: inks)
        precondition(rgb(studio.color) == 0xFFFF00)

        let reopened = StudioInkPalettes(studio: studio, defaults: UserDefaults(suiteName: domain)!)
        let reopenedButtons = reopened.toolbarButtons()
        expectSelection(3, in: reopenedButtons)
        precondition(rgb(studio.color) == 0xFFFF00)
        precondition(activePreset(in: reopened) == "Contrast")
        choose("Essentials", in: reopened)
        precondition(rgb(studio.color) == 0x336699)
        precondition(rgb(reopened.swatch(4)) == 0xFFFFFF)
        precondition(studio.tool == .marker)

        let legacy = Data(#"{"palette":3,"slot":2,"edits":{"3.2":1122867}}"#.utf8)
        defaults.set(legacy, forKey: "annotate.studio.inkPalette")
        let previousVersion = StudioInkPalettes(studio: studio, defaults: defaults)
        expectSelection(2, in: previousVersion.toolbarButtons())
        precondition(activePreset(in: previousVersion) == "Pastel" && rgb(studio.color) == 0x112233)
        print("PASS five slots, visible light/dark swatches, selected pixels and accessibility, active marker ink, per-preset edits and saved selections")
    }

    private static func choose(_ name: String, in inks: StudioInkPalettes) {
        let actions = inks.paletteMenu().children.compactMap { $0 as? UIAction }
        UIControl().sendAction(actions.first { $0.title == name }!)
        precondition(activePreset(in: inks) == name)
    }

    private static func activePreset(in inks: StudioInkPalettes) -> String? {
        inks.paletteMenu().children.compactMap { $0 as? UIAction }.first { $0.state == .on }?.title
    }

    private static func expectSelection(_ index: Int, in buttons: [UIButton]) {
        precondition(buttons.indices.filter { buttons[$0].isSelected } == [index])
        precondition(buttons.indices.filter { buttons[$0].accessibilityTraits.contains(.selected) } == [index])
    }

    private static func rgb(_ color: UIColor) -> UInt32 {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        precondition(color.getRed(&red, green: &green, blue: &blue, alpha: nil))
        return (UInt32((red * 255).rounded()) << 16) | (UInt32((green * 255).rounded()) << 8) |
            UInt32((blue * 255).rounded())
    }

    private static func outlinePixels(_ button: UIButton, dark: Bool) -> Int {
        let side = 44
        button.frame = CGRect(x: 0, y: 0, width: side, height: side)
        button.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        button.updateTraitsIfNeeded()
        button.layoutIfNeeded()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(gray: dark ? 0 : 1, alpha: 1)
            context.fill(button.bounds)
            button.traitCollection.performAsCurrent {
                button.layer.displayIfNeeded()
                button.layer.render(in: context)
            }
        }
        return stride(from: 0, to: pixels.count, by: 4).filter { dark ? pixels[$0] > 175 : pixels[$0] < 80 }.count
    }
}
