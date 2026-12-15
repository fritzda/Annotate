import UIKit

@MainActor
final class StudioCanvasSource: LiveStudioFeature {
    private let desktop = StudioPreference("showDesktop", default: true)
    private unowned let studio: LiveStudioPad
    init(studio: LiveStudioPad) {
        self.studio = studio
        studio.showsDesktop = desktop.value
    }
    func showDesktop(_ live: Bool) {
        desktop.value = live
        studio.showsDesktop = live
        studio.refresh()
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .canvas else { return [] }
        return [true, false].map { live in
            UIAction(title: live ? "Live Mac display" : "Blank canvas",
                     image: UIImage(systemName: live ? "display" : "rectangle.portrait"),
                     state: studio.showsDesktop == live ? .on : .off) { [weak self] _ in
                self?.showDesktop(live)
            }
        }
    }
}
