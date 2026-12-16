import UIKit

/// Slide navigation occupies its own row outside the drawing surface and its gesture recognizers.
@MainActor
final class StudioPresentation: LiveStudioFeature {
    private unowned let studio: LiveStudioPad
    private let toggle = UIButton(type: .system)
    private let controls = UIStackView()
    private let guidanceViewport = UIScrollView()
    private let arrows = UIStackView()
    private let previous = UIButton(type: .system)
    private let next = UIButton(type: .system)
    private let guidance = UILabel()
    private let retry = UIButton(type: .system)
    private let inkChoices = UIStackView()
    private var inkQuestion: UInt64?
    private var answeredQuestion: UInt64 = 0
    private var presenting = false
    private var requestedEpoch: UUID?
    private var grant: UUID?
    private var sequence: UInt64 = 0
    private var supportsInkFence = false
    private var supportsChoiceFence = false
    private var heldEpoch: UUID?
    private var heldSteps = [SlideInkSettlement: ContinuousClock.Instant]()
    private var settlementWatch: Task<Void, Never>?
    private var status: SlideAccess = .awaitingMac
    private var paired: Bool?
    private var live: Bool { studio.ready && studio.showsDesktop && studio.controller.cursorVideoStatus == nil }
    private var canRetry: Bool {
        presenting && live && requestedEpoch != nil && requestedEpoch == studio.controller.activeDisplayEpoch &&
            paired == true && grant == nil && status.canRetry
    }

    init(studio: LiveStudioPad) {
        self.studio = studio
        toggle.accessibilityIdentifier = "studio.presentation"
        toggle.setImage(UIImage(systemName: "play.rectangle"), for: .normal)
        toggle.addAction(UIAction { [weak self] _ in self?.toggleMode() }, for: .touchUpInside)
        controls.accessibilityIdentifier = "studio.slideControls"
        controls.axis = .vertical
        controls.alignment = .center
        controls.spacing = 4
        controls.isLayoutMarginsRelativeArrangement = true
        controls.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        controls.backgroundColor = StudioRailStyle.graphite
        guidance.accessibilityIdentifier = "studio.slideGuidance"
        guidance.font = .preferredFont(forTextStyle: .caption1)
        guidance.adjustsFontForContentSizeCategory = true
        guidance.textColor = StudioRailStyle.glyph
        guidance.textAlignment = .center
        guidance.numberOfLines = 0
        guidance.translatesAutoresizingMaskIntoConstraints = false
        guidanceViewport.contentInsetAdjustmentBehavior = .never
        guidanceViewport.showsHorizontalScrollIndicator = false
        guidanceViewport.addSubview(guidance)
        controls.addArrangedSubview(guidanceViewport)
        let content = guidanceViewport.contentLayoutGuide
        let fitText = guidanceViewport.heightAnchor.constraint(equalTo: guidance.heightAnchor)
        fitText.priority = UILayoutPriority(749)
        NSLayoutConstraint.activate([
            guidanceViewport.widthAnchor.constraint(equalTo: controls.readableContentGuide.widthAnchor),
            guidance.leadingAnchor.constraint(equalTo: content.leadingAnchor), guidance.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            guidance.topAnchor.constraint(equalTo: content.topAnchor), guidance.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            guidance.widthAnchor.constraint(equalTo: guidanceViewport.frameLayoutGuide.widthAnchor), fitText
        ])
        arrows.spacing = 20
        arrows.alignment = .center
        controls.addArrangedSubview(arrows)
        configure(previous, direction: .previous)
        configure(next, direction: .next)
        retry.accessibilityIdentifier = "studio.retrySlideControl"
        retry.accessibilityLabel = "Retry slide control"
        retry.setTitle("Retry", for: .normal)
        retry.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        retry.titleLabel?.adjustsFontForContentSizeCategory = true
        retry.tintColor = StudioRailStyle.mint
        retry.isPointerInteractionEnabled = true
        retry.setContentCompressionResistancePriority(.required, for: .horizontal)
        retry.addAction(UIAction { [weak self] _ in self?.retryRequest() }, for: .touchUpInside)
        arrows.addArrangedSubview(retry)
        for size in [retry.widthAnchor, retry.heightAnchor] {
            let target = size.constraint(greaterThanOrEqualToConstant: 44)
            target.priority = UILayoutPriority(999)
            target.isActive = true
        }
        inkChoices.spacing = 12
        inkChoices.distribution = .fillEqually
        controls.addArrangedSubview(inkChoices)
        inkChoices.widthAnchor.constraint(lessThanOrEqualTo: controls.readableContentGuide.widthAnchor).isActive = true
        for (title, id, clear) in [("Clear marks", "studio.clearSlideMarks", true), ("Keep marks", "studio.keepSlideMarks", false)] {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.lineBreakMode = .byWordWrapping
            button.titleLabel?.textAlignment = .center
            button.tintColor = StudioRailStyle.mint
            button.accessibilityIdentifier = id
            button.accessibilityLabel = clear ? "Clear previous slide marks" : title
            let minimumHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            minimumHeight.priority = UILayoutPriority(999)
            minimumHeight.isActive = true
            button.addAction(UIAction { [weak self] _ in self?.answerInkQuestion(clear: clear) }, for: .touchUpInside)
            inkChoices.addArrangedSubview(button)
        }
        inkChoices.isHidden = true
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
        button.backgroundColor = StudioRailStyle.selection
        button.layer.cornerRadius = 8
        button.layer.cornerCurve = .continuous
        arrows.addArrangedSubview(button)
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
        if command.kind == "studio.slideInkSettled" {
            guard heldEpoch == command.epoch, studio.controller.activeDisplayEpoch == command.epoch,
                  let payload = command.payload, let receipt = SlideInkSettlement.read(payload),
                  heldSteps.removeValue(forKey: receipt) != nil else { return true }
            if heldSteps.isEmpty { releaseInk() }
            else { watchSettlement(epoch: command.epoch) }
            return true
        }
        guard command.kind == "studio.slideStatus" else { return false }
        guard presenting, let epoch = requestedEpoch, epoch == command.epoch, epoch == studio.controller.activeDisplayEpoch,
              let bytes = command.payload, let reply = SlideAccessReply.read(bytes) else { return true }
        if grant != reply.grant {
            sequence = 0
            answeredQuestion = 0
            supportsInkFence = false
        }
        if reply.inkFence == true { supportsInkFence = true }
        supportsChoiceFence = reply.choiceFence == true
        grant = reply.grant
        status = reply.status
        inkQuestion = reply.inkQuestion.flatMap { $0 > answeredQuestion ? $0 : nil }
        paired = reply.paired == true
        refresh()
        return true
    }

    func refresh() {
        if let heldEpoch, heldEpoch != studio.controller.activeDisplayEpoch || !studio.ready { releaseInk() }
        toggle.accessibilityLabel = presenting ? "End presentation mode" : "Presentation mode"
        toggle.accessibilityValue = presenting ? "On" : "Off"
        toggle.isSelected = presenting
        toggle.tintColor = presenting ? StudioRailStyle.mint : StudioRailStyle.glyph
        if studio.ready, presenting, controls.superview == nil {
            let column = studio.controller.canvasColumn
            column.addArrangedSubview(controls)
            // Long accessibility-sized instructions scroll while the arrows and drawing area stay available.
            guidanceViewport.heightAnchor.constraint(lessThanOrEqualTo: column.heightAnchor, multiplier: 1 / 3).isActive = true
        } else if !studio.ready || !presenting {
            controls.removeFromSuperview()
        }
        let epoch = studio.controller.activeDisplayEpoch
        if requestedEpoch != epoch || !live {
            if let requestedEpoch, requestedEpoch == epoch, !studio.showsDesktop { studio.send("slideLeave") }
            resetGrant()
        }
        if presenting, live, let epoch, requestedEpoch == nil {
            requestedEpoch = epoch
            studio.send("slideRequest")
        }
        let canStep = live && grant != nil && requestedEpoch == epoch
        if canStep && !studio.hasSlideMarks { resolveInkQuestion(clear: false) }
        let showInkChoice = canStep && inkQuestion != nil && studio.hasSlideMarks
        previous.isEnabled = canStep
        next.isEnabled = canStep
        inkChoices.isHidden = !showInkChoice
        guidanceViewport.isHidden = canStep && status == .ready && !showInkChoice
        retry.isHidden = !canRetry
        if showInkChoice { guidance.text = "Did the slide change?" }
        else if !studio.showsDesktop { guidance.text = "Choose Live Mac Display to control slides." }
        else if !live { guidance.text = "Resume live video to control slides." }
        else if let paired { guidance.text = status.guidance(forPaired: paired) }
        else { guidance.text = "Requesting slide control…" }
    }

    private func resetGrant() {
        supportsInkFence = false
        supportsChoiceFence = false
        requestedEpoch = nil
        grant = nil
        inkQuestion = nil
        answeredQuestion = 0
        sequence = 0
        status = .awaitingMac
        paired = nil
    }

    private func answerInkQuestion(clear: Bool) {
        guard presenting, live, !inkChoices.isHidden, requestedEpoch == studio.controller.activeDisplayEpoch else { return }
        resolveInkQuestion(clear: clear)
        refresh()
    }

    private func resolveInkQuestion(clear: Bool) {
        guard let grant, let sequence = inkQuestion, let epoch = requestedEpoch else { return }
        let choiceID = clear && supportsChoiceFence ? UUID() : nil
        let choice = SlideInkChoice(grant: grant, sequence: sequence, clear: clear, choiceID: choiceID)
        guard let bytes = try? JSONEncoder().encode(choice) else { return }
        inkQuestion = nil
        answeredQuestion = sequence
        if let choiceID { holdInk(for: .init(grant: grant, sequence: sequence, choiceID: choiceID), epoch: epoch) }
        studio.send("slideInkChoice", payload: bytes)
    }

    private func retryRequest() {
        guard canRetry else { return }
        status = .opening
        refresh()
        studio.send("slideRequest")
    }

    private func step(_ direction: SlideDirection) {
        guard presenting, live, let epoch = requestedEpoch,
              epoch == studio.controller.activeDisplayEpoch, let grant, sequence < .max, heldSteps.count < 8 else { return }
        sequence += 1
        let input = SlideStep(grant: grant, sequence: sequence, direction: direction, inkFence: supportsInkFence ? true : nil)
        guard let bytes = try? JSONEncoder().encode(input) else { return }
        if supportsInkFence { holdInk(for: .init(grant: grant, sequence: sequence), epoch: epoch) }
        studio.send("slideStep", payload: bytes)
    }

    private func holdInk(for receipt: SlideInkSettlement, epoch: UUID) {
        let wasIdle = heldSteps.isEmpty
        heldSteps[receipt] = .now.advanced(by: .seconds(8))
        heldEpoch = epoch
        if wasIdle {
            studio.setSlideInkHeld(true)
            watchSettlement(epoch: epoch)
        }
    }

    private func watchSettlement(epoch: UUID) {
        settlementWatch?.cancel()
        guard let deadline = heldSteps.values.min() else { return }
        settlementWatch = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, heldEpoch == epoch, !heldSteps.isEmpty else { return }
            // Never reopen the same canvas ahead of a late reset. Request its authoritative
            // baseline under a fresh display epoch if a connected host fails to settle a step.
            studio.controller.recoverSlideInk(epoch: epoch)
            releaseInk()
        }
    }

    private func releaseInk() {
        settlementWatch?.cancel()
        settlementWatch = nil
        heldSteps.removeAll()
        heldEpoch = nil
        studio.setSlideInkHeld(false)
    }
}
