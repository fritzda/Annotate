import PencilKit
import UIKit

/// Compile with the production iPad sources on Mac Catalyst, as in InkPaletteChecks.
@main @MainActor
private enum StudioInspectorChecks {
    static func main() {
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!
        checkToolbar(studio, controller: controller)
        checkStyles(studio)
        checkPreviewPixels()
        print("PASS settings gear, direct Files action, tool selection and inspector gestures, persisted native widths and opacity, preview pixels")
    }

    private static func checkToolbar(_ studio: LiveStudioPad, controller: LiveCanvasController) {
        let gear = controller.settingsButton
        let statusBar = gear.superview as! UIStackView
        precondition(gear.accessibilityIdentifier == "studio.settings" && gear.menu == nil)
        controller.positionSettings(in: studio.toolbar)
        precondition(!statusBar.arrangedSubviews.contains(gear) && studio.toolbar.arrangedSubviews.filter { $0 === gear }.count == 1)
        controller.positionSettings(in: nil)
        precondition(statusBar.arrangedSubviews.filter { $0 === gear }.count == 1 && !studio.toolbar.arrangedSubviews.contains(gear))
        precondition(studio.toolbar.arrangedSubviews.contains { $0.accessibilityIdentifier == "studio.files" })

        for tool in LiveStudioTool.allCases {
            let button = studio.toolbar.arrangedSubviews.first { $0.accessibilityIdentifier == "studio." + tool.rawValue } as! StudioToolButton
            button.sendActions(for: .touchUpInside)
            precondition(studio.tool == tool && button.accessibilityTraits.contains(.selected))
            let gestures = button.gestureRecognizers ?? []
            precondition(gestures.contains { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 })
            precondition(gestures.contains { $0 is UILongPressGestureRecognizer })
            precondition(button.isPointerInteractionEnabled && button.accessibilityCustomActions?.count == 1)
        }
    }

    private static func checkStyles(_ studio: LiveStudioPad) {
        let suite = "annotate.tests.inspectors.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data(#"{"pen":{"width":48,"opacity":0.72,"cursor":19},"marker":{"width":1,"opacity":0.5,"cursor":24}}"#.utf8)
        defaults.set(legacy, forKey: "annotate.studio.markupStyles")
        let style = StudioMarkupStyles(studio: studio, defaults: defaults)
        for tool in [LiveStudioTool.pen, .marker] {
            studio.select(tool)
            let native = studio.canvas.tool as! PKInkingTool
            precondition(abs(native.width - style.values(tool).width) < 0.001)
            let presets = StudioMarkupStyles.widths(for: tool)
            precondition(presets.count == 5 && presets == presets.sorted())
            precondition(presets.allSatisfy(StudioMarkupStyles.widthRange(for: tool).contains))
        }
        studio.select(.pen)
        style.change(.pen, \.width, to: 9.75)
        style.change(.pen, \.opacity, to: 0.387)
        style.change(.pen, \.cursor, to: 33.4)
        let applied = studio.canvas.tool as! PKInkingTool
        precondition(abs(applied.width - 9.75) < 0.001 && abs(applied.color.cgColor.alpha - 0.387) < 0.001)
        let reopened = StudioMarkupStyles(studio: studio, defaults: defaults)
        precondition(reopened.values(.pen) == style.values(.pen))
        precondition(reopened.values(.marker).opacity == 0.5 && reopened.values(.marker).cursor == 24)
        precondition(reopened.values(.rectangle) == .initial(.rectangle))
    }

    private struct Bitmap {
        let width: Int
        let data: [UInt8]

        @MainActor init(_ view: UIView) {
            width = Int(view.bounds.width)
            let height = Int(view.bounds.height)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            view.traitOverrides.userInterfaceStyle = .light
            view.updateTraitsIfNeeded()
            view.layoutIfNeeded()
            let width = self.width
            pixels.withUnsafeMutableBytes { storage in
                let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                view.traitCollection.performAsCurrent {
                    view.layer.displayIfNeeded()
                    view.layer.render(in: context)
                }
            }
            data = pixels
        }

        func redInk(x: Int, y: Int) -> Int {
            let offset = (y * width + x) * 4
            return Int(data[offset]) - max(Int(data[offset + 1]), Int(data[offset + 2]))
        }
    }

    private static func checkPreviewPixels() {
        let sample = StudioStrokeSample(frame: CGRect(x: 0, y: 0, width: 180, height: 66))
        sample.ink = .red
        for width in [2, 12, 24] {
            sample.width = CGFloat(width)
            sample.setNeedsDisplay()
            let bitmap = Bitmap(sample)
            let thickness = (0..<66).filter { bitmap.redInk(x: 85, y: $0) > 210 }.count
            precondition(thickness == width, "The preview must paint the configured width in points")
        }
        sample.ink = UIColor.red.withAlphaComponent(0.4)
        sample.setNeedsDisplay()
        let muted = Bitmap(sample)
        precondition((65...120).contains(muted.redInk(x: 85, y: 33)), "Preview must apply ink opacity")

        let slider = StudioGradientSlider(frame: CGRect(x: 0, y: 0, width: 260, height: 44))
        slider.ink = .red
        slider.value = 0.5
        let gradient = Bitmap(slider)
        let middle = Int(slider.trackRect(forBounds: slider.bounds).midY)
        let start = gradient.redInk(x: 42, y: middle)
        let end = gradient.redInk(x: 217, y: middle)
        precondition(end > start + 90, "Opacity must fade from transparency to the current ink")
        slider.ink = .blue
        precondition(Bitmap(slider).redInk(x: 217, y: middle) < -90, "The opacity track must follow ink changes")
    }
}
