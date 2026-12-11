import UIKit

@MainActor
final class StudioAnnotationVisibility: LiveStudioFeature {
    private unowned let studio: LiveStudioPad
    private let button = UIButton(type: .system)
    private var lastEpoch: UUID?
    init(studio: LiveStudioPad) {
        self.studio = studio
        button.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .touchUpInside)
    }
    func toolbarButtons() -> [UIButton] { [button] }
    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .drawing else { return [] }
        return [UIAction(title: studio.visible ? "Hide annotations" : "Show annotations",
                         image: UIImage(systemName: studio.visible ? "eye" : "eye.slash"),
                         attributes: studio.ready ? [] : [.disabled]) { [weak self] _ in self?.toggle() }]
    }
    private func toggle() {
        guard studio.ready else { return }
        studio.visible.toggle()
        studio.send("visible", flag: studio.visible)
        studio.refresh()
    }
    func refresh() {
        button.setImage(UIImage(systemName: studio.visible ? "eye" : "eye.slash"), for: .normal)
        button.accessibilityLabel = studio.visible ? "Hide annotations" : "Show annotations"
        if studio.ready, lastEpoch != studio.controller.activeDisplayEpoch {
            lastEpoch = studio.controller.activeDisplayEpoch
            studio.send("visible", flag: studio.visible)
        }
    }
}
