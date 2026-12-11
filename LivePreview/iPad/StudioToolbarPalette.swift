import UIKit

@MainActor
final class StudioToolbarPalette: LiveStudioFeature {
    private unowned let studio: LiveStudioPad
    init(studio: LiveStudioPad) { self.studio = studio }
    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .settings, let inks = studio.feature(StudioInkPalettes.self) else { return [] }
        let menu = inks.paletteMenu()
        return [UIMenu(title: "Toolbar color palette", image: UIImage(systemName: "paintpalette"), children: menu.children)]
    }
}
