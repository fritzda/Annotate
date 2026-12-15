import UIKit

@MainActor
final class StudioAppearance: LiveStudioFeature {
    enum Choice: String, Codable, CaseIterable {
        case system, light, dark
        var title: String { self == .system ? "Match System" : rawValue.capitalized }
        var interfaceStyle: UIUserInterfaceStyle {
            switch self { case .system: .unspecified; case .light: .light; case .dark: .dark }
        }
    }
    private let preference = StudioPreference("appearance", default: Choice.system)
    private unowned let studio: LiveStudioPad
    init(studio: LiveStudioPad) {
        self.studio = studio
        studio.controller.overrideUserInterfaceStyle = preference.value.interfaceStyle
    }
    var choice: Choice {
        get { preference.value }
        set {
            guard preference.value != newValue else { return }
            preference.value = newValue
            let style = newValue.interfaceStyle
            studio.controller.overrideUserInterfaceStyle = style
            studio.controller.presentedViewController?.overrideUserInterfaceStyle = style
            studio.refresh()
        }
    }

}
