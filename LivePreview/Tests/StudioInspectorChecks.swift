import PencilKit
import SwiftUI
import UIKit

/// Compile with the production iPad sources on Mac Catalyst, as in InkPaletteChecks.
@main @MainActor
private enum StudioInspectorChecks {
    static func main() {
        let controller = LiveCanvasController()
        controller.loadViewIfNeeded()
        let studio = controller.studio!
        checkToolbar(studio, controller: controller)
        checkGestureActions()
        checkQuickWidths(studio)
        checkPopoverArrows()
        checkStyles(studio)
        checkPreviewPixels()
        checkExportPixels(studio)
        print("PASS gesture actions, touch types, VoiceOver, current-ink LTR/RTL width samples, black/white contrast, live width header and selection, four popover edges, per-tool settings, draft/commit wires and PNG pixels")
    }

    private static func checkToolbar(_ studio: LiveStudioPad, controller: LiveCanvasController) {
        let priorEdge = studio.toolbarEdge
        defer { studio.setToolbarEdge(priorEdge) }
        controller.view.frame = CGRect(x: 0, y: 0, width: 1600, height: 800)
        studio.setToolbarEdge(.bottom)
        controller.view.layoutIfNeeded()
        let gear = controller.settingsButton
        let statusBar = gear.superview as! UIStackView
        let display = statusBar.arrangedSubviews.first { $0.accessibilityIdentifier == "liveDisplayPicker" }!
        let title = statusBar.arrangedSubviews.first { $0.accessibilityIdentifier == "liveStatus" }!
        let hasFixedIcon = display.constraints.contains { $0.firstAttribute == .width && $0.relation == .equal && $0.constant == 44 && $0.isActive }
        precondition(hasFixedIcon && title.contentHuggingPriority(for: .horizontal) < display.contentHuggingPriority(for: .horizontal),
                     "Surplus header width should belong to the display name")
        precondition(studio.toolbar.grip.image(for: .normal) != nil, "The toolbar position handle needs a visible symbol")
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
            let twice = gestures.first { $0.name == "studio.tool.doubleTap" } as! UITapGestureRecognizer
            let hold = gestures.first { $0.name == "studio.tool.longPress" } as! UILongPressGestureRecognizer
            precondition(twice.numberOfTapsRequired == 2 && twice.numberOfTouchesRequired == 1 && twice.buttonMaskRequired == .primary)
            precondition(hold.numberOfTapsRequired == 0 && hold.numberOfTouchesRequired == 1 && hold.minimumPressDuration == 0.45)
            let inputTypes = Set([UITouch.TouchType.direct, .pencil, .indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) })
            for gesture in [twice, hold] {
                precondition(Set(gesture.allowedTouchTypes) == inputTypes)
                precondition(!gesture.delaysTouchesBegan && !gesture.delaysTouchesEnded && gesture.cancelsTouchesInView)
            }
            precondition(button.isPointerInteractionEnabled && button.accessibilityCustomActions?.count == 1)
        }
    }

    /// UIKit owns tap counting and hold timing. Exercise the button actions at the recognizer states it delivers.
    private final class DoubleTapStep: UITapGestureRecognizer {
        var phase: UIGestureRecognizer.State = .possible
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
    }

    private final class HoldStep: UILongPressGestureRecognizer {
        var phase: UIGestureRecognizer.State = .possible
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
    }

    private static func checkGestureActions() {
        let button = StudioToolButton(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        var selections = 0, inspections = 0
        button.addAction(UIAction { _ in selections += 1 }, for: .touchUpInside)
        button.inspect = { inspections += 1 }
        button.sendActions(for: .touchUpInside)
        precondition(selections == 1 && inspections == 0)
        let tap = DoubleTapStep(), hold = HoldStep()
        for phase in [UIGestureRecognizer.State.possible, .failed, .cancelled, .recognized] {
            tap.phase = phase
            button.doubleTap(tap)
        }
        precondition(inspections == 1)
        for phase in [UIGestureRecognizer.State.possible, .began, .changed, .ended, .cancelled] {
            hold.phase = phase
            button.longPress(hold)
        }
        precondition(inspections == 2 && selections == 1)
        let action = button.accessibilityCustomActions!.first!
        precondition(action.actionHandler?(action) == true && inspections == 3)
    }

    private static func checkQuickWidths(_ studio: LiveStudioPad) {
        let initialInk = studio.color
        defer { studio.setInkColor(initialInk) }
        for tool in LiveStudioTool.allCases {
            let pane = StudioToolInspector(studio: studio, tool: tool) {}
            precondition((236...244).contains(pane.preferredSize.width) && pane.preferredSize.height <= 136)
            guard tool.hasStrokeWidth else { continue }
            let widths = StudioMarkupStyles.widths(for: tool)
            precondition(Set(widths).count == 5 && widths.sorted() == widths)
            precondition(widths.contains(StudioMarkupStyles.Values.initial(tool).width), "The default width must select a preset")
            let shape = studio.shapes[tool]
            let centerY = Int(pane.preferredSize.height) - 30 - (shape?.isRectangle == true || shape == .arrow ? 44 : 0)
            for (ink, rgb): (UIColor, [Int]) in [(.red, [255, 0, 0]), (.black, [0, 0, 0]), (.white, [255, 255, 255])] {
                studio.setInkColor(ink)
                for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                    let bitmap = quickBitmap(pane, direction: direction)
                    precondition(bitmap.matches([36, 42, 43], x: 1, y: 1), "Quick pane must cover the host's light background")
                    let counts = widths.indices.map { slot in
                        let position = direction == .rightToLeft ? widths.count - 1 - slot : slot
                        let x = 32 + 44 * position
                        let rows = (centerY - 9...centerY + 9).filter { bitmap.matches(rgb, x: x, y: $0) }
                        if slot == 0 || slot == 4, let first = rows.first, let last = rows.last, ink != .red {
                            let rim = ink == .black ? [196, 204, 194] : [0, 0, 0]
                            precondition([first - 1, last + 1].contains { bitmap.matches(rim, x: x, y: $0, tolerance: 25) },
                                         "Black and white marks need a contrasting edge")
                        }
                        return rows.count
                    }
                    precondition(counts[0] > 0 && zip(counts, counts.dropFirst()).allSatisfy(<),
                                 "Each \(tool.title) preset needs a progressively thicker sample of the selected ink: \(counts)")
                }
            }
        }
        checkWidthSelection(studio)
    }

    private static func quickBitmap(_ pane: StudioToolInspector, direction: LayoutDirection) -> Bitmap {
        let size = pane.preferredSize
        let renderer = ImageRenderer(content: pane.frame(width: size.width, height: size.height)
            .background(.white).environment(\.colorScheme, .light).environment(\.layoutDirection, direction))
        renderer.scale = 1
        return Bitmap(renderer.cgImage!)
    }

    private static func checkWidthSelection(_ studio: LiveStudioPad) {
        let styles = studio.feature(StudioMarkupStyles.self)!
        let initial = styles.values(.pen).width
        defer { styles.change(.pen, \.width, to: initial) }
        let pane = StudioToolInspector(studio: studio, tool: .pen) {}
        let widths = StudioMarkupStyles.widths(for: .pen)
        var headers = [[UInt8]]()
        for choice in [0, 4] {
            styles.change(.pen, \.width, to: widths[choice])
            let bitmap = quickBitmap(pane, direction: .leftToRight)
            let top = Int(pane.preferredSize.height) - 52
            headers.append(Array(bitmap.data.prefix(top * bitmap.width * 4)))
            for slot in widths.indices {
                let x = 32 + slot * 44
                let hasMint = (top..<(top + 44)).contains { y in
                    bitmap.matches([120, 229, 196], x: x, y: y, tolerance: 15)
                }
                precondition(hasMint == (slot == choice), "The mint rim must follow the selected width")
            }
        }
        precondition(headers[0] != headers[1], "The quick header must display the current width")
    }

    private static func checkPopoverArrows() {
        let safe = CGRect(x: 40, y: 20, width: 900, height: 650)
        let panel = CGSize(width: 236, height: 104)
        for (edge, button, direction): (LiveToolbarEdge, CGRect, UIPopoverArrowDirection) in [
            (.left, CGRect(x: safe.minX, y: safe.midY, width: 44, height: 44), .left),
            (.right, CGRect(x: safe.maxX - 44, y: safe.midY, width: 44, height: 44), .right),
            (.top, CGRect(x: safe.midX, y: safe.minY, width: 44, height: 44), .up),
            (.bottom, CGRect(x: safe.midX, y: safe.maxY - 44, width: 44, height: 44), .down)
        ] {
            precondition(edge.quickToolArrow(from: button, in: safe, panel: panel) == direction)
            precondition(edge.quickToolArrow(from: button, in: button.insetBy(dx: -50, dy: -50), panel: panel) == .any)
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
        precondition(reopened.values(.pen).corners == nil && reopened.values(.pen).arrowTip == nil)
        for tool in [LiveStudioTool.rectangle, .filledRectangle] {
            reopened.change(tool, \.corners, to: .beveled)
        }
        reopened.change(.arrow, \.arrowTip, to: .filled)
        reopened.change(.temporaryArrow, \.arrowTip, to: .double)
        let restored = StudioMarkupStyles(studio: studio, defaults: defaults)
        for tool in [LiveStudioTool.rectangle, .filledRectangle, .arrow, .temporaryArrow] {
            let value = restored.values(tool)
            let mark = value.stroke(from: .init(x: 0.1, y: 0.4), to: .init(x: 0.8, y: 0.7), shape: studio.shapes[tool],
                                    ink: .red, in: CGSize(width: 200, height: 100))
            precondition(mark.corners == (mark.shape?.isRectangle == true ? .beveled : nil))
            precondition(mark.arrowTip == (tool == .arrow ? .filled : tool == .temporaryArrow ? .double : nil))
            precondition(LiveInk(strokes: [mark]).isValid)
            let epoch = UUID()
            let draft = try! JSONEncoder().encode(LiveStudioCommand(kind: "studio.draft", epoch: epoch, stroke: mark))
            precondition(LiveStudioCommand.read(draft, epoch: epoch)?.stroke == mark)
            let committed = LiveCanvasInput.fittedSnapshot([], vectors: [mark], isPreview: false)!
            let received = LiveDisplayInkUpdate.read(committed.bytes)!
            precondition(!received.isPreview && received.ink.strokes == [mark])
        }
        precondition(studio.tool == .pen && restored.values(.pen) == style.values(.pen))
        restored.change(.arrow, \.arrowTip, to: .open)
        restored.change(.rectangle, \.corners, to: .square)
        for tool in [LiveStudioTool.arrow, .rectangle] {
            let stroke = restored.values(tool).stroke(from: .init(x: 0, y: 0), to: .init(x: 1, y: 1), shape: studio.shapes[tool],
                                                       ink: .red, in: CGSize(width: 100, height: 80))
            let fields = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(stroke)) as! [String: Any]
            precondition(fields["arrowTip"] == nil && fields["corners"] == nil)
        }
    }

    private struct Bitmap {
        let width: Int
        let data: [UInt8]

        init(_ image: CGImage) {
            width = image.width
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            pixels.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                        bytesPerRow: 4 * image.width, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            data = pixels
        }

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

        func matches(_ rgb: [Int], x: Int, y: Int, tolerance: Int = 10) -> Bool {
            let offset = (y * width + x) * 4
            return (0..<3).allSatisfy { abs(Int(data[offset + $0]) - rgb[$0]) <= tolerance }
        }
    }

    private static func checkExportPixels(_ studio: LiveStudioPad) {
        let board = CGRect(x: 0, y: 0, width: 100, height: 100)
        let capture = studio.feature(StudioCapture.self)!
        studio.canvasColor = .white
        var box = LiveInkStroke(points: [.init(x: 0.2, y: 0.2), .init(x: 0.8, y: 0.8)],
                                width: 0.065, color: [1, 0, 0, 0.5], shape: .filledRectangle)
        var arrow = LiveInkStroke(points: [.init(x: 0.1, y: 0.5), .init(x: 0.9, y: 0.5)],
                                  width: box.width, color: box.color, shape: .arrow)
        let white = UIGraphicsImageRenderer(size: board.size).image { output in
            UIColor.white.setFill()
            output.fill(board)
        }.cgImage!
        for desktop: CGImage? in [nil, white] {
            func export(_ mark: LiveInkStroke) -> Bitmap {
                studio.restoreVectors([mark])
                return Bitmap(UIImage(data: capture.renderPNG(in: board, desktop: desktop, scale: 1))!.cgImage!)
            }
            box.corners = nil
            precondition(export(box).redInk(x: 21, y: 21) > 120)
            box.corners = .beveled
            let cut = export(box)
            precondition(cut.redInk(x: 21, y: 21) < 5 && cut.redInk(x: 26, y: 27) > 120)
            arrow.arrowTip = nil
            let open = export(arrow)
            arrow.arrowTip = .double
            precondition(open.redInk(x: 29, y: 61) < 5 && export(arrow).redInk(x: 29, y: 61) > 120)
            arrow.arrowTip = .filled
            let filled = export(arrow)
            precondition(filled.data != open.data && (120...130).contains(filled.redInk(x: 79, y: 50)))
        }
    }

    private static func checkPreviewPixels() {
        let sample = StudioStrokeSample(frame: CGRect(x: 0, y: 0, width: 180, height: 66))
        sample.ink = .red
        for width in [2, 12, 24] {
            sample.values.width = Double(width)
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
