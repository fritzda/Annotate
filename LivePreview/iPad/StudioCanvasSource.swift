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

}
