import SwiftUI
import UIKit

/// Anchored to the selected tool. Every width has a 44-point target and its own visual sample.
struct StudioToolInspector: View {
    @ObservedObject var studio: LiveStudioPad
    let tool: LiveStudioTool
    let showDetails: () -> Void

    private var shape: LiveInkShape? { studio.shapes[tool] }
    private var hasShapeChoice: Bool { shape?.isRectangle == true || shape == .arrow }

    var preferredSize: CGSize {
        CGSize(width: tool.hasStrokeWidth ? 236 : 210, height: tool.hasStrokeWidth && hasShapeChoice ? 104 : 60)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let styles = studio.feature(StudioMarkupStyles.self) {
                if tool.hasStrokeWidth {
                    HStack(spacing: 0) {
                        ForEach(StudioMarkupStyles.widths(for: tool), id: \.self) { width in
                            preset(width, styles: styles)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(tool.title) stroke width")
                }
                if hasShapeChoice {
                    if tool.hasStrokeWidth { Divider() }
                    StudioShapeStylePicker(styles: styles, tool: tool, shape: shape)
                        .frame(minHeight: 44)
                } else if !tool.hasStrokeWidth {
                    Button(action: showDetails) { Label("Detailed Tool Controls", systemImage: "slider.horizontal.3") }
                        .frame(minHeight: 44)
                }
            }
        }
        .padding(.horizontal, 8)
        .accessibilityIdentifier("studio.toolInspector")
    }

    private func preset(_ width: Double, styles: StudioMarkupStyles) -> some View {
        let selected = abs(styles.values(tool).width - width) < 0.05
        return Button { styles.change(tool, \.width, to: width) } label: {
            Circle()
                .strokeBorder(.primary, lineWidth: min(10, sqrt(width) * 1.5))
                .frame(width: 24, height: 24)
                .frame(width: 40, height: 40)
                .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(StudioSettingSlider.points(width)) stroke width")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("studio.widthPreset.\(Int(width))")
    }
}

struct StudioShapeStylePicker: View {
    let styles: StudioMarkupStyles
    let tool: LiveStudioTool
    let shape: LiveInkShape?

    var body: some View {
        if shape?.isRectangle == true {
            Picker("Rectangle corners", selection: Binding(get: { styles.values(tool).corners ?? .square },
                                                          set: { styles.change(tool, \.corners, to: $0) })) {
                Text("Square").tag(LiveRectangleCorners.square)
                Text("Beveled").tag(LiveRectangleCorners.beveled)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("studio.rectangleCorners")
        } else if shape == .arrow {
            Picker("Arrow tip", selection: Binding(get: { styles.values(tool).arrowTip ?? .open },
                                                   set: { styles.change(tool, \.arrowTip, to: $0) })) {
                Text("Open").tag(LiveArrowTip.open)
                Text("Filled").tag(LiveArrowTip.filled)
                Text("Double").tag(LiveArrowTip.double)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("studio.arrowTip")
        }
    }
}

extension LiveToolbarEdge {
    /// The arrow points from the popover back to the tool. Keep room for its arrow and layout margins.
    func quickToolArrow(from button: CGRect, in safeArea: CGRect, panel: CGSize) -> UIPopoverArrowDirection {
        let margin: CGFloat = 24
        switch self {
        case .left: return safeArea.maxX - button.maxX >= panel.width + margin ? .left : .any
        case .right: return button.minX - safeArea.minX >= panel.width + margin ? .right : .any
        case .top: return safeArea.maxY - button.maxY >= panel.height + margin ? .up : .any
        case .bottom: return button.minY - safeArea.minY >= panel.height + margin ? .down : .any
        }
    }
}
