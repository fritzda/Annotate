import UIKit

/// The drawing rail sits against desktop video of any color. Its contrast stays independent of that video.
@MainActor
enum StudioRailStyle {
    static let graphite = UIColor(red: 0.14, green: 0.165, blue: 0.17, alpha: 1)
    static let matte = UIColor(red: 0.18, green: 0.20, blue: 0.205, alpha: 1)
    static let border = UIColor(red: 0.34, green: 0.38, blue: 0.38, alpha: 1)
    static let glyph = UIColor(red: 0.97, green: 0.97, blue: 0.93, alpha: 1)
    static let secondary = UIColor(red: 0.77, green: 0.80, blue: 0.76, alpha: 1)
    static let lime = UIColor(red: 0.85, green: 0.93, blue: 0.56, alpha: 1)
    static let selection = UIColor(red: 0.25, green: 0.30, blue: 0.22, alpha: 1)

    static let symbol = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)

    static func apply(to dock: UIScrollView) {
        dock.overrideUserInterfaceStyle = .dark
        dock.backgroundColor = graphite
        dock.tintColor = glyph
        dock.layer.cornerRadius = 10
        dock.layer.cornerCurve = .continuous
        dock.layer.borderColor = border.cgColor
        dock.layer.borderWidth = 1
    }
}
