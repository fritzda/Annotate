import SwiftUI
import UIKit

/// Keep the first button release immediate. A recognized double tap or hold consumes its final release.
@MainActor
final class StudioToolButton: UIButton {
    var inspect: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isPointerInteractionEnabled = true
        let twice = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        twice.name = "studio.tool.doubleTap"
        twice.numberOfTapsRequired = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        hold.name = "studio.tool.longPress"
        hold.minimumPressDuration = 0.45
        twice.require(toFail: hold)
        for gesture in [twice, hold] {
            gesture.allowedTouchTypes = [UITouch.TouchType.direct, .pencil, .indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) }
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            addGestureRecognizer(gesture)
        }
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Show quick tool controls") { [weak self] _ in
            guard let self, let inspect else { return false }
            inspect()
            return true
        }]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
        if recognizer.state == .recognized { inspect?() }
    }

    @objc func longPress(_ recognizer: UILongPressGestureRecognizer) {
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
