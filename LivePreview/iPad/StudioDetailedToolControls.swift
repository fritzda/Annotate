import SwiftUI
import UIKit

struct StudioDetailedToolControls: View {
    @ObservedObject var studio: LiveStudioPad
    @Binding var tool: LiveStudioTool
    let twoColumns: Bool

    var body: some View {
        VStack(spacing: 12) {
            StudioSettingsGroup(title: "Tool", symbol: tool.symbol) {
                Picker("Edit controls for", selection: $tool) {
                    ForEach(LiveStudioTool.allCases, id: \.self) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("studio.detailedToolPicker")
            }
            if tool == .cursor {
                StudioGestureSettings(studio: studio, twoColumns: twoColumns)
            } else if tool == .laser {
                StudioSettingsGroup(title: tool.title, symbol: tool.symbol) {
                    Text("Touch and hold with a finger or Apple Pencil to point on the shared Mac display. Lift to dismiss the dot.")
                    StudioLaserColorControls(studio: studio)
                }
            } else if let styles = studio.feature(StudioMarkupStyles.self) {
                StudioSettingsGroup(title: tool.title, symbol: tool.symbol) {
                    if tool == .eraser {
                        LabeledContent("Erase", value: "Whole stroke")
                    } else {
                        let shape = studio.shapes[tool]
                        StudioStrokePreview(tool: tool, shape: shape, ink: studio.color, values: styles.values(tool))
                            .frame(height: 67)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
                            .accessibilityHidden(true)
                        if shape == .arrow { StudioArrowTipPicker(styles: styles, tool: tool) }
                        if tool.hasStrokeWidth {
                            StudioSettingSlider(title: "Stroke width", value: binding(styles, \.width),
                                                range: StudioMarkupStyles.widthRange(for: tool),
                                                format: StudioSettingSlider.points, identifier: "studio.strokeWidth")
                        }
                        StudioSettingSlider(title: "Opacity", value: binding(styles, \.opacity), range: 0.01...1,
                                            format: StudioSettingSlider.percent, ink: studio.color, identifier: "studio.inkOpacity")
                    }
                    Divider()
                    StudioSettingSlider(title: "Hover diameter", value: binding(styles, \.cursor), range: 4...96,
                                        format: StudioSettingSlider.points, identifier: "studio.toolHoverDiameter")
                    if tool.isPencilKit {
                        Button {
                            studio.controller.showPencilKitTools(for: tool)
                        } label: {
                            Label("Apple Pencil palette", systemImage: "pencil.tip.crop.circle")
                        }
                        .disabled(!studio.ready)
                    }
                }
            }
        }
        .accessibilityIdentifier("studio.detailedToolControls")
    }

    private func binding(_ styles: StudioMarkupStyles, _ key: WritableKeyPath<StudioMarkupStyles.Values, Double>) -> Binding<Double> {
        Binding(get: { styles.values(tool)[keyPath: key] }, set: { styles.change(tool, key, to: $0) })
    }
}

private struct StudioStrokePreview: UIViewRepresentable {
    let tool: LiveStudioTool
    let shape: LiveInkShape?
    let ink: UIColor
    let values: StudioMarkupStyles.Values

    func makeUIView(context: Context) -> StudioStrokeSample { StudioStrokeSample() }
    func updateUIView(_ sample: StudioStrokeSample, context: Context) {
        sample.tool = tool
        sample.shape = shape
        sample.ink = ink
        sample.values = values
        sample.setNeedsDisplay()
    }
}

@MainActor
final class StudioStrokeSample: UIView {
    var tool = LiveStudioTool.pen
    var shape: LiveInkShape?
    var ink = UIColor.black
    var values = StudioMarkupStyles.Values.initial(.pen)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) {
            (sample: StudioStrokeSample, _) in sample.setNeedsDisplay()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0, bounds.height > 0 else { return }
        let cell: CGFloat = 8
        context.setFillColor(UIColor.secondarySystemGroupedBackground.cgColor)
        context.fill(rect)
        context.setFillColor(UIColor.systemGray4.withAlphaComponent(0.35).cgColor)
        for y in stride(from: 0, to: bounds.height, by: cell) {
            let start = Int(y / cell).isMultiple(of: 2) ? 0 : cell
            for x in stride(from: start, to: bounds.width, by: cell * 2) {
                context.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        let start: CGPoint, end: CGPoint
        switch shape {
        case .rectangle, .filledRectangle, .ellipse, .filledEllipse:
            let halfWidth = min(bounds.width * 0.30, 44)
            let halfHeight = min(bounds.height * 0.26, 17)
            start = CGPoint(x: bounds.midX - halfWidth, y: bounds.midY - halfHeight)
            end = CGPoint(x: bounds.midX + halfWidth, y: bounds.midY + halfHeight)
        default:
            let inset = min(bounds.width / 3, 18 + values.width / 2)
            start = CGPoint(x: bounds.minX + inset, y: bounds.midY)
            end = CGPoint(x: bounds.maxX - inset, y: bounds.midY)
        }
        let size = bounds.size
        let stroke = values.stroke(from: CanvasInk.point(start, in: size), to: CanvasInk.point(end, in: size),
                                   shape: shape, nib: tool == .marker ? .marker : nil, ink: ink, in: size)
        LiveInkRenderer.draw([stroke], in: context, size: size)
    }
}
