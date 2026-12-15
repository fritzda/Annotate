import UIKit

@MainActor
final class StudioClearDrawings: LiveStudioFeature {
    private unowned let studio: LiveStudioPad
    private let button = UIButton(type: .system)
    init(studio: LiveStudioPad) {
        self.studio = studio
        button.setImage(UIImage(systemName: "trash"), for: .normal)
        button.accessibilityLabel = "Clear annotations"
        button.addAction(UIAction { [weak self] _ in self?.confirm() }, for: .touchUpInside)
    }
    func toolbarButtons() -> [UIButton] { [button] }
    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .drawing else { return [] }
        return [UIAction(title: "Clear annotations…", image: UIImage(systemName: "trash"),
                         attributes: studio.ready ? [.destructive] : [.disabled]) { [weak self] _ in self?.confirm() }]
    }
    private func confirm() {
        guard studio.ready, let epoch = studio.controller.activeDisplayEpoch else { return }
        let alert = UIAlertController(title: "Clear annotations?", message: nil, preferredStyle: .actionSheet)
        for all in [false, true] {
            alert.addAction(UIAlertAction(title: all ? "All shared displays" : "This display", style: .destructive) { [weak self] _ in
                guard let self, studio.ready, studio.controller.activeDisplayEpoch == epoch else { return }
                if let history = studio.feature(StudioEditHistory.self), history.available {
                    history.request(all ? .clearAll : .clear)
                    return
                }
                studio.input.synchronize(force: true)
                studio.send("clear", flag: all)
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = button
            popover.sourceRect = button.bounds
        }
        studio.controller.present(alert, animated: true)
    }
}
