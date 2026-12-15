import UIKit

/// Presentation is independent of the selected annotation tool. Only the controls intercept canvas touches.
@MainActor
final class StudioPresentation: LiveStudioFeature {
    private unowned let studio: LiveStudioPad
    private let toggle = UIButton(type: .system)
    private let controls = UIStackView()
    private let previous = UIButton(type: .system)
    private let next = UIButton(type: .system)
    private let guidance = UILabel()
    private var bottom: NSLayoutConstraint!
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    private var presenting = false
    private var requestedEpoch: UUID?
    private var grant: UUID?
    private var sequence: UInt64 = 0
    private var status: SlideAccess = .awaitingMac

    init(studio: LiveStudioPad) {
        self.studio = studio
        toggle.accessibilityIdentifier = "studio.presentation"
        toggle.setImage(UIImage(systemName: "play.rectangle"), for: .normal)
        toggle.addAction(UIAction { [weak self] _ in self?.toggleMode() }, for: .touchUpInside)
        controls.axis = .horizontal
        controls.alignment = .center
        controls.spacing = 4
        controls.layer.cornerRadius = 12
        controls.layer.cornerCurve = .continuous
        controls.layer.borderWidth = 1
        controls.layer.borderColor = StudioRailStyle.border.cgColor
        controls.backgroundColor = StudioRailStyle.graphite
        controls.accessibilityIdentifier = "studio.slideControls"
        guidance.font = .preferredFont(forTextStyle: .caption1)
        guidance.adjustsFontForContentSizeCategory = true
        guidance.textColor = StudioRailStyle.glyph
        guidance.textAlignment = .center
        guidance.numberOfLines = 0
        guidance.preferredMaxLayoutWidth = 275
        guidance.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(previous, direction: .previous)
        controls.addArrangedSubview(guidance)
        configure(next, direction: .next)
        controls.translatesAutoresizingMaskIntoConstraints = false
        studio.surface.addSubview(controls)
        let safe = studio.surface.safeAreaLayoutGuide
        bottom = controls.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -8)
        let dock = controls.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8)
        dock.priority = .defaultHigh
        leading = controls.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 8)
        trailing = controls.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -8)
        let center = controls.centerXAnchor.constraint(equalTo: safe.centerXAnchor)
        center.priority = .defaultHigh
        NSLayoutConstraint.activate([bottom, dock, leading, trailing, center,
                                     guidance.widthAnchor.constraint(lessThanOrEqualToConstant: 300)])
        controls.isHidden = true
    }

    func toolbarButtons() -> [UIButton] { [toggle] }

    private func configure(_ button: UIButton, direction: SlideDirection) {
        let back = direction == .previous
        button.accessibilityIdentifier = back ? "studio.previousSlide" : "studio.nextSlide"
        button.accessibilityLabel = back ? "Previous slide" : "Next slide"
        button.setImage(UIImage(systemName: back ? "arrow.left" : "arrow.right",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)), for: .normal)
        button.tintColor = StudioRailStyle.mint
        button.isPointerInteractionEnabled = true
        button.addAction(UIAction { [weak self] _ in self?.step(direction) }, for: .touchUpInside)
        controls.addArrangedSubview(button)
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 48), button.heightAnchor.constraint(equalToConstant: 48)])
    }

    private func toggleMode() {
        guard studio.ready else { return }
        presenting.toggle()
        if !presenting {
            if requestedEpoch != nil { studio.send("slideLeave") }
            resetGrant()
        }
        refresh()
    }

    func receive(_ command: LiveStudioCommand) -> Bool {
        guard command.kind == "studio.slideStatus" else { return false }
        guard presenting, let epoch = requestedEpoch, epoch == command.epoch, epoch == studio.controller.activeDisplayEpoch,
              let bytes = command.payload, let reply = SlideAccessReply.read(bytes) else { return true }
        if grant != reply.grant { sequence = 0 }
        grant = reply.grant
        status = reply.status
        refresh()
        return true
    }

    func refresh() {
        toggle.accessibilityLabel = presenting ? "End presentation mode" : "Presentation mode"
        toggle.accessibilityValue = presenting ? "On" : "Off"
        toggle.isSelected = presenting
        toggle.tintColor = presenting ? StudioRailStyle.mint : StudioRailStyle.glyph
        controls.isHidden = !studio.ready || !presenting
        bottom.constant = studio.toolbarEdge == .bottom ? -60 : -8
        leading.constant = studio.toolbarEdge == .left ? 60 : 8
        trailing.constant = studio.toolbarEdge == .right ? -60 : -8
        let epoch = studio.controller.activeDisplayEpoch
        let live = studio.ready && studio.controller.cursorVideoStatus == nil && studio.showsDesktop
        if requestedEpoch != epoch || !live {
            if let requestedEpoch, requestedEpoch == epoch, !studio.showsDesktop { studio.send("slideLeave") }
            resetGrant()
        }
        if presenting, live, let epoch, requestedEpoch == nil {
            requestedEpoch = epoch
            studio.send("slideRequest")
        }
        let canStep = live && grant != nil && requestedEpoch == epoch
        previous.isEnabled = canStep
        next.isEnabled = canStep
        guidance.isHidden = canStep && status == .ready
        if !studio.showsDesktop { guidance.text = "Choose Live Mac Display to control slides." }
        else if !live { guidance.text = SlideAccess.resumeVideo.guidance }
        else { guidance.text = status.guidance }
    }

    private func resetGrant() {
        requestedEpoch = nil
        grant = nil
        sequence = 0
        status = .awaitingMac
    }

    private func step(_ direction: SlideDirection) {
        guard presenting, studio.ready, studio.showsDesktop, studio.controller.cursorVideoStatus == nil,
              requestedEpoch == studio.controller.activeDisplayEpoch, let grant, sequence < .max else { return }
        sequence += 1
        let input = SlideStep(grant: grant, sequence: sequence, direction: direction)
        if let bytes = try? JSONEncoder().encode(input) { studio.send("slideStep", payload: bytes) }
    }
}
