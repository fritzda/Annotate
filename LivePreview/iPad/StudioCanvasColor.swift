import SwiftUI
import UIKit

@MainActor
final class StudioCanvasColor: LiveStudioFeature {
    private let color = StudioPreference("paperRGB", default: [1.0, 1.0, 1.0])
    private let opacity = StudioPreference("paperOpacity", default: 1.0)
    private unowned let studio: LiveStudioPad

    init(studio: LiveStudioPad) {
        self.studio = studio
        let parts = color.value
        if parts.count == 3, parts.allSatisfy({ (0...1).contains($0) }) {
            studio.canvasColor = UIColor(red: parts[0], green: parts[1], blue: parts[2], alpha: 1)
        }
        studio.canvasOpacity = max(0, min(1, opacity.value))
    }
    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .settings || section == .canvas else { return [] }
        return [UIAction(title: "Canvas color and opacity", image: UIImage(systemName: "paintpalette")) { [weak self] _ in
            guard let self else { return }
            studio.present(CanvasColorEditor(color: Color(uiColor: studio.canvasColor), opacity: studio.canvasOpacity,
                updateColor: { [weak self] value in
                    guard let self else { return }
                    let components = CanvasInk.color(UIColor(value))
                    color.value = Array(components.prefix(3))
                    studio.canvasColor = UIColor(red: components[0], green: components[1], blue: components[2], alpha: 1)
                }, updateOpacity: { [weak self] value in
                    self?.opacity.value = value
                    self?.studio.canvasOpacity = value
                }))
        }]
    }
}

private struct CanvasColorEditor: View {
    @State var color: Color
    let opacity: Double
    let updateColor: (Color) -> Void
    let updateOpacity: (Double) -> Void
    var body: some View {
        StudioControlSheet("Canvas appearance") {
            ColorPicker("Paper color", selection: $color, supportsOpacity: false)
                .onChange(of: color) { _, value in updateColor(value) }
            StudioValueSlider("Opacity", value: opacity, in: 0...1, step: 0.01,
                              format: { $0.formatted(.percent.precision(.fractionLength(0))) }, change: updateOpacity)
        }
    }
}
