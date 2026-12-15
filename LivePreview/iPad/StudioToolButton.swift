import SwiftUI
import UIKit

/// UIKit delivers the first tap immediately. A second tap or a hold opens the same inspector.
@MainActor
final class StudioToolButton: UIButton {
    var inspect: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isPointerInteractionEnabled = true
        let twice = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        twice.numberOfTapsRequired = 2
        twice.cancelsTouchesInView = false
        twice.delaysTouchesEnded = false
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        hold.minimumPressDuration = 0.45
        for gesture in [twice, hold] {
            gesture.allowedTouchTypes = [UITouch.TouchType.direct, .pencil, .indirectPointer].map { NSNumber(value: $0.rawValue) }
            addGestureRecognizer(gesture)
        }
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Show tool settings") { [weak self] _ in
            guard let self, let inspect else { return false }
            inspect()
            return true
        }]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func doubleTap() { inspect?() }
    @objc private func longPress(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began { inspect?() }
    }
}

@MainActor
final class StudioPanelHost<Content: View>: UIHostingController<Content>, UIPopoverPresentationControllerDelegate {
    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}
