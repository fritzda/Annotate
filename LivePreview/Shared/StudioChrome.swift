#if canImport(UIKit)
import UIKit
typealias StudioChromeColor = UIColor
#else
import AppKit
typealias StudioChromeColor = NSColor
#endif

/// Interface colors shared by the Mac host and the iPad. Ink belongs to the drawing palette.
@MainActor
enum StudioChrome {
    static let graphite = StudioChromeColor(red: 0.14, green: 0.165, blue: 0.17, alpha: 1)
    static let mint = StudioChromeColor(red: 120 / 255, green: 229 / 255, blue: 196 / 255, alpha: 1)
}
