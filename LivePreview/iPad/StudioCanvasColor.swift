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
    func setColor(_ newColor: UIColor) {
        let rgb = CanvasInk.color(newColor)
        color.value = Array(rgb.prefix(3))
        studio.canvasColor = UIColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        studio.refresh()
    }

    func setOpacity(_ value: Double) {
        let value = max(0, min(1, value))
        opacity.value = value
        studio.canvasOpacity = value
        studio.refresh()
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .settings || section == .canvas else { return [] }
        return [UIAction(title: "Canvas color and opacity", image: UIImage(systemName: "paintpalette")) { [weak self] _ in
            self?.studio.showSettings()
        }]
    }
}
