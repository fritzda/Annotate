import SwiftUI
import UIKit

struct StudioToolInspector: View {
    @ObservedObject var studio: LiveStudioPad
    let tool: LiveStudioTool

    var body: some View {
        VStack(spacing: 0) {
            StudioPanelHeader(title: tool.title, symbol: tool.symbol)
                .padding(.horizontal, 18).padding(.top, 6)
            ScrollView {
                if tool == .cursor {
                    StudioGestureSettings(studio: studio, twoColumns: false)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                } else if let styles = studio.feature(StudioMarkupStyles.self) {
                    controls(styles).padding(.horizontal, 20).padding(.vertical, 10)
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("studio.toolInspector")
    }

    private var filled: Bool { tool == .filledRectangle || tool == .filledEllipse }

    @ViewBuilder private func controls(_ styles: StudioMarkupStyles) -> some View {
        let values = styles.values(tool)
        VStack(alignment: .leading, spacing: 10) {
            if tool == .eraser {
                LabeledContent("Eraser", value: "Whole stroke").font(.subheadline)
                Divider()
            } else {
                StudioStrokePreview(tool: tool, ink: studio.color, width: values.width, opacity: values.opacity)
                    .frame(height: 67)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
                    .accessibilityHidden(true)
                if !filled {
                    StudioSettingSlider(title: "Stroke width", value: binding(styles, \.width),
                                        range: StudioMarkupStyles.widthRange(for: tool),
                                        format: StudioSettingSlider.points, identifier: "studio.strokeWidth")
                    HStack(spacing: 5) {
                        ForEach(StudioMarkupStyles.widths(for: tool), id: \.self) { width in
                            widthPreset(width, selected: abs(values.width - width) < 0.05) {
                                styles.change(tool, \.width, to: width)
                            }
                        }
                    }
                }
                StudioSettingSlider(title: "Opacity", value: binding(styles, \.opacity), range: 0.01...1,
                                    format: StudioSettingSlider.percent, ink: studio.color, identifier: "studio.inkOpacity")
                Divider()
            }
            StudioSettingSlider(title: "Hover diameter", value: binding(styles, \.cursor), range: 4...96,
                                format: StudioSettingSlider.points, identifier: "studio.toolHoverDiameter")
        }
    }

    private func binding(_ styles: StudioMarkupStyles, _ key: WritableKeyPath<StudioMarkupStyles.Values, Double>) -> Binding<Double> {
        Binding(get: { styles.values(tool)[keyPath: key] }, set: { styles.change(tool, key, to: $0) })
    }

    private func widthPreset(_ width: Double, selected: Bool, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            RoundedRectangle(cornerRadius: tool == .marker ? 0 : 20)
                .fill(.primary)
                .frame(width: 23, height: max(1, width * 0.45))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(StudioSettingSlider.points(width)) stroke width")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct StudioStrokePreview: UIViewRepresentable {
    let tool: LiveStudioTool
    let ink: UIColor
    let width: Double
    let opacity: Double

    func makeUIView(context: Context) -> StudioStrokeSample { StudioStrokeSample() }
    func updateUIView(_ sample: StudioStrokeSample, context: Context) {
        sample.tool = tool
        sample.ink = ink.withAlphaComponent(opacity)
        sample.width = width
        sample.setNeedsDisplay()
    }
}

@MainActor
final class StudioStrokeSample: UIView {
    var tool = LiveStudioTool.pen
    var ink = UIColor.black
    var width: CGFloat = 4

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
        guard let context = UIGraphicsGetCurrentContext() else { return }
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
        context.setFillColor(ink.cgColor)
        context.setStrokeColor(ink.cgColor)
        let sample = CGRect(x: bounds.midX - 34, y: bounds.midY - 17, width: 68, height: 34)
        switch tool {
        case .filledRectangle: context.fill(sample)
        case .filledEllipse: context.fillEllipse(in: sample)
        default:
            context.setLineCap(tool == .marker ? .square : .round)
            context.setLineWidth(width)
            let inset = min(bounds.width / 3, 18 + width / 2)
            context.move(to: CGPoint(x: bounds.minX + inset, y: bounds.midY))
            context.addLine(to: CGPoint(x: bounds.maxX - inset, y: bounds.midY))
            context.strokePath()
        }
    }
}
