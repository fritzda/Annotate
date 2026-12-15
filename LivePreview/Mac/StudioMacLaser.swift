import AppKit

@MainActor
final class StudioMacLaser: LiveStudioMacFeature {
    private unowned let studio: LiveStudioMac
    private weak var overlay: LiveMacInk?
    private lazy var pointer = LiveLaserPointer { [weak self] dot in self?.overlay?.showLaser(dot) }

    init(studio: LiveStudioMac) { self.studio = studio }

    func displayChanged() {
        let next = studio.link == nil ? nil : studio.host.activeOverlay
        if overlay !== next { pointer.bind(to: nil) }
        pointer.bind(to: next == nil ? nil : studio.host.activeDisplayEpoch)
        overlay = next
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.laser", let update = command.laser else { return false }
        pointer.receive(update, epoch: command.epoch)
        return true
    }
}
