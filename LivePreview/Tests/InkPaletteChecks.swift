import PencilKit
import UIKit

/// Runs offscreen with the iPad app sources on a UIKit target, including Mac Catalyst.
/// From the repository root on macOS, the following builds and runs the check.
///
///     sdk=$(xcrun --sdk macosx --show-sdk-path)
///     support="$sdk/System/iOSSupport"
///     xcrun swiftc -swift-version 6 -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-macabi" \
///       -Fsystem "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib" \
///       LivePreview/iPad/*.swift LivePreview/Shared/*.swift Experiments/M0/TLS/Device/Challenge.swift \
///       Experiments/M0/TLS/Device/FixtureTLS.swift LivePreview/Tests/InkPaletteChecks.swift -o "$TMPDIR/InkPaletteChecks"
///     "$TMPDIR/InkPaletteChecks"
@main @MainActor
private enum InkPaletteChecks {
    static func main() {
        checkCustomPalettes()
        let domain = "annotate.tests.ink-palettes.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!
        let inks = StudioInkPalettes(studio: studio, defaults: defaults)
        let group = inks.toolbarGroup()
        group.frame = CGRect(origin: .zero, size: group.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        group.layoutIfNeeded()
        let buttons = inks.toolbarButtons()
        precondition(buttons.count == 5 && buttons.allSatisfy { $0.bounds.size == CGSize(width: 28, height: 28) })
        expectSelection(0, in: buttons)
        let whiteOutline = outlinePixels(buttons[4], dark: false)
        precondition(whiteOutline > 16, "White ink needs a visible boundary on light chrome")
        buttons[4].sendActions(for: .touchUpInside)
        expectSelection(4, in: buttons)
        let selectedOutline = outlinePixels(buttons[4], dark: false)
        precondition(selectedOutline > whiteOutline + 16,
                     "The selected white swatch needs an additional visible mark (\(whiteOutline), \(selectedOutline))")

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
        if #available(iOS 18, *) { checkPencilPicker(controller, inks: previousVersion, defaults: defaults) }
        print("PASS five slots, visible light/dark swatches, selected pixels and accessibility, active marker ink, per-preset edits and saved selections")
    }

    @available(iOS 18, *)
    private static func checkPencilPicker(_ controller: LiveCanvasController, inks: StudioInkPalettes, defaults: UserDefaults) {
        let studio = controller.studio!
        let picker = controller.picker
        studio.select(.pen)
        let savedStyle = studio.style
        defer { studio.style = savedStyle }
        studio.style = { $0 == .marker ? (13.25, 0.55) : (4, 1) }
        choose("Essentials", in: inks)
        let buttons = inks.toolbarButtons()
        buttons[3].sendActions(for: .touchUpInside)
        precondition(rgb((picker.selectedToolItem as! PKToolPickerInkingItem).inkingTool.color) == 0x1BA75B)

        let marker = picker.toolItems.compactMap { $0 as? PKToolPickerInkingItem }.first { $0.inkingTool.inkType == .marker }!
        picker.selectedToolItemIdentifier = marker.identifier
        precondition(studio.tool == .marker)
        precondition(rgb((studio.canvas.tool as! PKInkingTool).color) == 0x1BA75B)
        precondition(rgb(marker.inkingTool.color) == 0x1BA75B)
        precondition(abs(marker.inkingTool.width - 13.25) < 0.01 && abs(marker.inkingTool.color.cgColor.alpha - 0.55) < 0.01)
        editNativeMarker(picker, color: inks.swatch(2))
        expectSelection(2, in: buttons)
        precondition(rgb(studio.color) == 0x1767D5)
        editNativeMarker(picker, color: UIColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 0.5))
        precondition(rgb(inks.swatch(2)) == 0x6699CC && rgb(inks.swatch(3)) == 0x1BA75B)
        let native = studio.canvas.tool as! PKInkingTool
        precondition(native.width == 18 && abs(native.color.cgColor.alpha - 0.5) < 0.01)
        let restored = StudioInkPalettes(studio: studio, defaults: defaults)
        expectSelection(2, in: restored.toolbarButtons())
        precondition(rgb(studio.color) == 0x6699CC)
        let eraser = picker.toolItems.first { $0 is PKToolPickerEraserItem }!
        picker.selectedToolItemIdentifier = eraser.identifier
        precondition(studio.tool == .eraser && rgb(studio.color) == 0x6699CC)
        print("PASS Apple picker tool and swatch synchronization, stored custom ink, width and opacity")
    }

    private static func editNativeMarker(_ picker: PKToolPicker, color: UIColor) {
        picker.selectedTool = PKInkingTool(.marker, color: color, width: 18)
    }

    private static func checkCustomPalettes() {
        var book = try! JSONDecoder().decode(StudioPaletteBook.self, from: Data(#"{"palette":2,"slot":3,"edits":{"2.3":1122867}}"#.utf8))
        book.normalize()
        precondition(book.name == "Dusk" && book.colors[3] == 0x112233)
        book.add(0x442211)
        precondition(book.slot == 5 && book.colors.last == 0x442211)
        precondition(book.saveAs("  Workshop  ") && book.name == "Workshop")
        let id = book.customID!
        book.replaceColor(at: 5, with: 0x224466)
        precondition(!book.saveAs("workshop") && !book.saveAs("Dusk") && !book.saveAs("  "))
        book.choose(preset: 2)
        precondition(book.colors[5] == 0x442211)
        book = try! JSONDecoder().decode(StudioPaletteBook.self, from: JSONEncoder().encode(book))
        book.choose(custom: id)
        precondition(book.colors[5] == 0x224466 && book.colors[3] == 0x112233)
        book.removeCurrentCustom()
        precondition(book.name == "Dusk" && book.saved?.isEmpty == true)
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
        let side = Int(button.bounds.width)
        button.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        button.updateTraitsIfNeeded()
        button.layoutIfNeeded()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(gray: dark ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            button.traitCollection.performAsCurrent {
                UIGraphicsPushContext(context)
                button.draw(button.bounds)
                UIGraphicsPopContext()
            }
        }
        return stride(from: 0, to: pixels.count, by: 4).filter { dark ? pixels[$0] > 175 : pixels[$0] < 80 }.count
    }
}
