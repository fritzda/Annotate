import UIKit

/// Keeps long connection and cursor instructions readable inside the status bar.
@MainActor
final class LiveCanvasStatusView: UIScrollView {
    let label = UILabel()
    var text: String? {
        get { label.text }
        set {
            guard newValue != label.text else { return }
            label.text = newValue
            accessibilityLabel = newValue
            setContentOffset(.zero, animated: false)
        }
    }

    init() {
        super.init(frame: .zero)
        accessibilityIdentifier = "liveStatus"
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        showsHorizontalScrollIndicator = false
        label.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = StudioRailStyle.glyph
        label.isAccessibilityElement = false
        label.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        let fit = heightAnchor.constraint(equalTo: label.heightAnchor)
        fit.priority = UILayoutPriority(749)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            label.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            label.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
            heightAnchor.constraint(lessThanOrEqualToConstant: 96), fit
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showCursorStatus(_ message: String?, liveStatus: String, displayReady: Bool) {
        guard displayReady else { return }
        label.numberOfLines = message == nil ? 1 : 0
        label.lineBreakMode = message == nil ? .byTruncatingTail : .byWordWrapping
        text = message ?? liveStatus
    }
}
