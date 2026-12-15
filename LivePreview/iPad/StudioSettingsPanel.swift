import SwiftUI
import UIKit

enum StudioSettingsTab: String, CaseIterable {
    case general = "General"
    case gestures = "Gestures"
    case files = "Files"
}

struct StudioSettingsPanel: View {
    @ObservedObject var studio: LiveStudioPad
    @State private var tab: StudioSettingsTab
    @State private var detailedTool: LiveStudioTool?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(studio: LiveStudioPad, tab: StudioSettingsTab, detailsFor tool: LiveStudioTool? = nil) {
        self.studio = studio
        _tab = State(initialValue: tab)
        _detailedTool = State(initialValue: tool)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if detailedTool != nil {
                    HStack(spacing: 4) {
                        Button { detailedTool = nil } label: {
                            Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Back to Settings")
                        StudioPanelHeader(title: "Detailed Tool Controls")
                    }
                } else {
                    VStack(spacing: 7) {
                        StudioPanelHeader(title: "Settings")
                        Picker("Settings section", selection: $tab) {
                            ForEach(StudioSettingsTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("studio.settingsTabs")
                    }
                }
            }
            .padding(.horizontal, 17).padding(.top, 6).padding(.bottom, 12)

            GeometryReader { geometry in
                let wide = geometry.size.width >= 570 && !typeSize.isAccessibilitySize
                ScrollView {
                    Group {
                        if let tool = Binding($detailedTool) {
                            StudioDetailedToolControls(studio: studio, tool: tool, twoColumns: wide)
                        } else {
                            switch tab {
                            case .general: general(twoColumns: wide)
                            case .gestures: StudioGestureSettings(studio: studio, twoColumns: wide)
                            case .files: fileActions
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 14)
                }
                .id(tab)
                .id(detailedTool != nil)
            }
        }
        .background(Color(uiColor: StudioRailStyle.settingsBackground))
        .tint(Color(uiColor: StudioRailStyle.accent))
        .accessibilityIdentifier("studio.settingsPanel")
    }

    private func general(twoColumns: Bool) -> some View {
        let layout = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                                : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            VStack(spacing: 12) { appearance; input; toolbar }
            VStack(spacing: 12) { canvas; guides }
        }
    }

    @ViewBuilder private var appearance: some View {
        if let feature = studio.feature(StudioAppearance.self) {
            StudioSettingsGroup(title: "Appearance", symbol: "circle.lefthalf.filled") {
                Picker("Appearance", selection: Binding(get: { feature.choice }, set: { feature.choice = $0 })) {
                    Text("System").tag(StudioAppearance.Choice.system)
                    Text("Light").tag(StudioAppearance.Choice.light)
                    Text("Dark").tag(StudioAppearance.Choice.dark)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("studio.appearance")
            }
        }
    }

    private var input: some View {
        StudioSettingsGroup(title: "Drawing", symbol: "pencil.tip") {
            Toggle("Draw with finger", isOn: Binding(get: { studio.canvas.drawingPolicy == .anyInput }, set: { enabled in
                studio.canvas.drawingPolicy = enabled ? .anyInput : .pencilOnly
                studio.refresh()
            }))
            .accessibilityIdentifier("studio.drawWithFinger")
            if let hover = studio.feature(StudioHover.self) {
                Divider()
                StudioSettingSlider(title: "Hover cursor size",
                                    value: Binding(get: { hover.multiplier }, set: { hover.multiplier = $0 }),
                                    range: 0.5...3, format: { "\($0.formatted(.number.precision(.fractionLength(1))))×" },
                                    identifier: "studio.hoverSize")
            }
            Divider()
            Button { detailedTool = studio.tool } label: {
                HStack {
                    Label("Detailed Tool Controls", systemImage: "slider.horizontal.3")
                    Spacer()
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .accessibilityIdentifier("studio.openDetailedToolControls")
        }
    }

    private var toolbar: some View {
        StudioSettingsGroup(title: "Toolbar", symbol: "pencil.and.scribble") {
            LabeledContent("Position") {
                Picker("Toolbar position", selection: Binding(get: { studio.toolbarEdge }, set: studio.setToolbarEdge)) {
                    ForEach(LiveToolbarEdge.allCases, id: \.self) { edge in
                        Label(edge.title, systemImage: edge.symbol).tag(edge)
                    }
                }
                .labelsHidden().pickerStyle(.menu)
                .accessibilityIdentifier("studio.settings.toolbarPosition")
            }
            if let inks = studio.feature(StudioInkPalettes.self) {
                Divider()
                StudioPaletteMenuRow(inks: inks).frame(minHeight: 44)
            }
        }
    }

    private var canvas: some View {
        StudioSettingsGroup(title: "Canvas", symbol: "rectangle.on.rectangle") {
            if let source = studio.feature(StudioCanvasSource.self) {
                Picker("Canvas background", selection: Binding(get: { studio.showsDesktop }, set: source.showDesktop)) {
                    Text("Mac display").tag(true)
                    Text("Blank canvas").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("studio.canvasSource")
            }
            if let paper = studio.feature(StudioCanvasColor.self) {
                ColorPicker("Paper color", selection: Binding(get: { Color(uiColor: studio.canvasColor) },
                                                             set: { paper.setColor(UIColor($0)) }), supportsOpacity: false)
                    .frame(minHeight: 44)
                StudioSettingSlider(title: "Paper opacity", value: Binding(get: { studio.canvasOpacity }, set: paper.setOpacity),
                                    range: 0...1, format: StudioSettingSlider.percent, ink: studio.canvasColor,
                                    identifier: "studio.paperOpacity")
            }
        }
    }

    @ViewBuilder private var guides: some View {
        if let feature = studio.feature(StudioGuides.self) {
            StudioSettingsGroup(title: "Guides", symbol: "grid") {
                HStack(spacing: 6) {
                    ForEach(StudioGuides.Pattern.allCases, id: \.self) { pattern in
                        let selected = feature.pattern == pattern
                        let title = pattern == .none ? "Off" : pattern.rawValue.capitalized
                        Button { feature.pattern = pattern } label: {
                            VStack(spacing: 4) {
                                StudioGuideSample(pattern: pattern)
                                    .frame(height: 29)
                                    .background(Color(uiColor: .systemGray5), in: RoundedRectangle(cornerRadius: 6))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay {
                                        if selected { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(uiColor: StudioRailStyle.accent), lineWidth: 2) }
                                    }
                                Text(title).font(.caption)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(title + " guide")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("studio.guide." + pattern.rawValue)
                    }
                }
            }
        }
    }

    private var fileActions: some View {
        VStack(spacing: 12) {
            if let library = studio.feature(StudioDrawingLibrary.self) {
                StudioSettingsGroup(title: "Drawing library", symbol: "folder") {
                    fileButton("Save drawing…", symbol: "square.and.arrow.down", enabled: studio.ready) {
                        library.open(saving: true)
                    }
                    Divider()
                    fileButton("Open or manage drawings…", symbol: "folder.badge.gearshape") { library.open(saving: false) }
                }
            }
            if let capture = studio.feature(StudioCapture.self) {
                StudioSettingsGroup(title: "Save screenshot to Files", symbol: "camera") {
                    fileButton("Current overlay and canvas…", symbol: "display", enabled: studio.ready) {
                        capture.requestExport(includeDesktop: true)
                    }
                    Divider()
                    fileButton("Colored canvas only…", symbol: "square.fill", enabled: studio.ready) {
                        capture.requestExport(includeDesktop: false)
                    }
                }
            }
        }
    }

    private func fileButton(_ title: String, symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .disabled(!enabled)
    }
}

private struct StudioGuideSample: UIViewRepresentable {
    let pattern: StudioGuides.Pattern

    func makeUIView(context: Context) -> StudioGuides.PatternView {
        let sample = StudioGuides.PatternView()
        sample.contentMode = .redraw
        sample.isOpaque = false
        sample.backgroundColor = .clear
        sample.isUserInteractionEnabled = false
        return sample
    }

    func updateUIView(_ sample: StudioGuides.PatternView, context: Context) { sample.pattern = pattern }
}

/// Shared by General settings and the toolbar palette while the same ink model owns selection and editing.
private struct StudioPaletteMenuRow: UIViewRepresentable {
    let inks: StudioInkPalettes

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.title = "Toolbar colors"
        configuration.image = UIImage(systemName: "paintpalette")
        configuration.imagePadding = 9
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.showsMenuAsPrimaryAction = true
        button.isPointerInteractionEnabled = true
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) { button.menu = inks.paletteMenu() }
}

struct StudioGestureSettings: View {
    @ObservedObject var studio: LiveStudioPad
    let twoColumns: Bool

    var body: some View {
        if let trackpad = studio.feature(StudioTrackpad.self) {
            let layout = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                                    : AnyLayout(VStackLayout(spacing: 12))
            layout {
                StudioSettingsGroup(title: "Gesture mode", symbol: "hand.draw") {
                    Picker("Gesture mode", selection: Binding(get: { trackpad.gesturesWhileDrawing },
                                                               set: { trackpad.gesturesWhileDrawing = $0 })) {
                        Text("Cursor only").tag(false)
                        Text("Always on").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("studio.gestureMode")

                    Text(trackpad.gesturesWhileDrawing
                         ? "Two-finger scrolling and pinching also work while drawing."
                         : "Select the Mac cursor tool to scroll, pinch and click.")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Label(trackpad.controlledApp.map { "Controlling \($0)" } ?? "Mac control is off",
                          systemImage: "cursorarrow")
                        .font(.subheadline.weight(.medium))
                    if trackpad.controlledApp == nil {
                        Text(trackpad.accessGuidance)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                StudioSettingsGroup(title: "Trackpad gestures", symbol: "hand.tap") {
                    ForEach(StudioTrackpad.Option.allCases, id: \.self) { option in
                        if option != .secondaryClick { Divider() }
                        Toggle(isOn: Binding(get: { trackpad[option] }, set: { trackpad[option] = $0 })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title).font(.subheadline.weight(.medium))
                                Text(option.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("studio.gesture.\(option)")
                    }
                }
            }
        }
    }
}
