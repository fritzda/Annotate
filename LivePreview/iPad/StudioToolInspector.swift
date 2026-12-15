import SwiftUI
import UIKit

/// Anchored to the selected tool. Every width has a 44-point target and its own visual sample.
struct StudioToolInspector: View {
    @ObservedObject var studio: LiveStudioPad
    let tool: LiveStudioTool
    let showDetails: () -> Void

    private var hasArrowTips: Bool { studio.shapes[tool] == .arrow }
    private var largeType: Bool { studio.controller.traitCollection.preferredContentSizeCategory.isAccessibilityCategory }
    private var headerHeight: CGFloat {
        let traits = studio.controller.traitCollection
        let title = ceil(UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight)
        guard largeType else { return max(20, title) }
        let value = ceil(UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).lineHeight)
        return 2 * title + (tool.hasStrokeWidth ? 2 + value : 0)
    }

    var preferredSize: CGSize {
        let rows = tool == .laser || (tool.hasStrokeWidth && hasArrowTips) ? 2 : 1
        return CGSize(width: 240, height: 16 + headerHeight + 4 + CGFloat(rows) * 44)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let styles = studio.feature(StudioMarkupStyles.self) {
                header(styles)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: headerHeight, alignment: .leading)
                    .padding(.bottom, 4)
                if tool.hasStrokeWidth {
                    let components = CanvasInk.color(studio.color)
                    let brightness = 0.2126 * components[0] + 0.7152 * components[1] + 0.0722 * components[2]
                    let outline = brightness < 0.45 ? Color(uiColor: StudioRailStyle.secondary) : Color.black
                    HStack(spacing: 0) {
                        ForEach(Array(StudioMarkupStyles.widths(for: tool).enumerated()), id: \.element) { slot, width in
                            preset(width, thickness: 2 + 2.5 * CGFloat(slot), outline: outline, styles: styles)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(tool.title) stroke width")
                }
                if tool == .laser {
                    StudioLaserColorControls(studio: studio)
                } else if hasArrowTips {
                    StudioArrowTipPicker(styles: styles, tool: tool)
                        .frame(minHeight: 44)
                } else if !tool.hasStrokeWidth {
                    Button(action: showDetails) {
                        Label("Detailed Tool Controls", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Color(uiColor: StudioRailStyle.glyph))
        .background(Color(uiColor: StudioRailStyle.graphite))
        .tint(Color(uiColor: StudioRailStyle.mint))
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("studio.toolInspector")
    }

    private func header(_ styles: StudioMarkupStyles) -> some View {
        let layout = largeType ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                               : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(tool.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(largeType ? 2 : 1)
            if tool.hasStrokeWidth {
                if !largeType { Spacer(minLength: 0) }
                Text(StudioSettingSlider.points(styles.values(tool).width))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(uiColor: StudioRailStyle.secondary))
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func preset(_ width: Double, thickness: CGFloat, outline: Color, styles: StudioMarkupStyles) -> some View {
        let selected = abs(styles.values(tool).width - width) < 0.05
        let radius = tool == .marker ? 1 : thickness / 2
        return Button { styles.change(tool, \.width, to: width) } label: {
            RoundedRectangle(cornerRadius: radius)
                .fill(Color(uiColor: studio.color))
                .frame(width: 24, height: thickness)
                .background { RoundedRectangle(cornerRadius: radius + 1).fill(outline).padding(-1) }
                .frame(width: 38, height: 36)
                .background(selected ? Color(uiColor: StudioRailStyle.selection) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(uiColor: StudioRailStyle.mint), lineWidth: 1.5) }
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

struct StudioLaserColorControls: View {
    @ObservedObject var studio: LiveStudioPad

    var body: some View {
        if let inks = studio.feature(StudioInkPalettes.self) { picker(inks) }
    }

    private func picker(_ inks: StudioInkPalettes) -> some View {
        let selected = inks.selectedSlot
        return VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(Array(inks.swatches.enumerated()), id: \.offset) { slot, color in
                            LaserSwatch(inks: inks, slot: slot, color: color, selected: slot == selected)
                                .frame(width: 44, height: 44)
                                .id(slot)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear { proxy.scrollTo(selected) }
                .onChange(of: selected) { _, slot in proxy.scrollTo(slot) }
            }
            .frame(height: 44)
            Button(action: inks.editLaserColor) {
                Label("Edit selected color…", systemImage: "eyedropper")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
        }
    }

    private struct LaserSwatch: UIViewRepresentable {
        let inks: StudioInkPalettes
        let slot: Int
        let color: UIColor
        let selected: Bool

        func makeUIView(context: Context) -> InkSwatchButton {
            let button = inks.makeSwatch(at: slot)
            button.accessibilityIdentifier = "studio.laserSwatch.\(slot)"
            return button
        }
        func updateUIView(_ button: InkSwatchButton, context: Context) { button.display(color: color, selected: selected) }
    }
}

struct StudioArrowTipPicker: View {
    let styles: StudioMarkupStyles
    let tool: LiveStudioTool

    var body: some View {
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
