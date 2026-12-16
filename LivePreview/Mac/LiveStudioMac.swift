import AppKit

@MainActor
protocol LiveStudioMacFeature: AnyObject {
    init(studio: LiveStudioMac)
    func receive(_ command: LiveStudioCommand) -> Bool
    func displayChanged()
    func menuItems() -> [NSMenuItem]
}

extension LiveStudioMacFeature {
    func receive(_ command: LiveStudioCommand) -> Bool { false }
    func displayChanged() {}
    func menuItems() -> [NSMenuItem] { [] }
}

@MainActor
final class LiveStudioMac {
    unowned let host: HostWindow
    private(set) weak var link: LiveLink?
    private var features: [any LiveStudioMacFeature] = []
    private(set) lazy var history = StudioMacHistory(studio: self)
    var historyControls: [NSButton] { history.buttons }
    var menuItems: [NSMenuItem] { features.flatMap { $0.menuItems() } }
    var trackpad: StudioMacTrackpad? { features.compactMap { $0 as? StudioMacTrackpad }.first }
    var cursorControl: NSButton? { trackpad?.displayButton }
    private var slides: StudioMacSlides? { features.compactMap { $0 as? StudioMacSlides }.first }
    var slideControl: NSButton? { slides?.approvalButton }

    func pairedAccessChanged(_ control: PairedControl) {
        switch control {
        case .cursor: trackpad?.pairedAccessChanged()
        case .slides: slides?.pairedAccessChanged()
        }
    }

    func controlVideoChanged() {
        trackpad?.displayChanged()
        slides?.displayChanged()
    }

    init(host: HostWindow) {
        self.host = host
        features = [history] + LiveStudioMacFeatures.types.map { $0.init(studio: self) }
        host.onStudioControl = { [weak self] data, peer in
            guard let self, self.link === peer, let command = LiveStudioCommand.read(data, epoch: self.host.activeDisplayEpoch),
                  self.host.activeScreen != nil else { return false }
            if command.waitsForInkReset, !self.host.acceptsPeerDrawing { return true }
            if command.kind == "studio.draft" {
                self.host.activeOverlay?.showDraft(command.stroke)
                return true
            }
            return self.features.contains { $0.receive(command) }
        }
        host.onStudioDisplayChange = { [weak self] _, link in
            guard let self else { return }
            self.link = link
            self.host.activeOverlay?.showDraft(nil)
            for feature in self.features { feature.displayChanged() }
        }
    }

    func send(_ kind: String, flag: Bool? = nil, payload: Data? = nil) {
        guard let epoch = host.activeDisplayEpoch, let link,
              let bytes = try? JSONEncoder().encode(LiveStudioCommand(kind: "studio." + kind, epoch: epoch,
                                                                      flag: flag, payload: payload)) else { return }
        link.sendControl(bytes)
    }
}

@MainActor
enum LiveStudioMacFeatures {
    static let types: [any LiveStudioMacFeature.Type] = [
        StudioMacTrackpad.self, StudioMacLaser.self, StudioMacSlides.self,
        StudioMacVisibility.self, StudioMacClear.self, StudioMacToolbar.self
    ]
}
