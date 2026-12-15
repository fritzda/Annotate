import UIKit

/// The drawing rail sits against desktop video of any color. Its contrast stays independent of that video.
@MainActor
enum StudioRailStyle {
    static let graphite = StudioChrome.graphite
    static let matte = UIColor(red: 0.18, green: 0.20, blue: 0.205, alpha: 1)
    static let border = UIColor(red: 0.34, green: 0.38, blue: 0.38, alpha: 1)
    static let glyph = UIColor(red: 0.97, green: 0.97, blue: 0.93, alpha: 1)
    static let secondary = UIColor(red: 0.77, green: 0.80, blue: 0.76, alpha: 1)
    static let mint = StudioChrome.mint
    static let accent = UIColor { traits in
        traits.userInterfaceStyle == .dark ? StudioChrome.mint : UIColor(red: 0.04, green: 0.41, blue: 0.34, alpha: 1)
    }
    static let settingsBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark ? StudioChrome.graphite : .systemGroupedBackground
    }
    static let selection = UIColor(red: 0.17, green: 0.29, blue: 0.26, alpha: 1)

    static let symbol = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)

    static func apply(to dock: UIScrollView) {
        dock.overrideUserInterfaceStyle = .dark
        dock.backgroundColor = graphite
        dock.tintColor = glyph
        dock.layer.cornerRadius = 13
        dock.layer.cornerCurve = .continuous
        dock.layer.borderColor = border.cgColor
        dock.layer.borderWidth = 1
    }
}
