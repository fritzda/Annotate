import Metal
import PencilKit
import UIKit

@MainActor
final class LiveCanvasController: UIViewController {
    private let surface = LiveCanvasSurface()
    private lazy var input = LiveCanvasInput(canvas: surface.canvas)
    private let statusLabel = UILabel()
    private let toolsButton = UIButton(type: .system)
    private let optionsButton = UIButton(type: .system)
    private let connectionButton = UIButton(type: .system)
    private let picker: PKToolPicker = {
        if #available(iOS 18, *) {
            return PKToolPicker(toolItems: [
                PKToolPickerInkingItem(type: .pen, color: .systemRed),
                PKToolPickerInkingItem(type: .marker, color: .systemYellow),
                PKToolPickerEraserItem(type: .vector)
            ])
        }
        let picker = PKToolPicker()
        picker.selectedTool = PKInkingTool(.pen, color: .systemRed, width: 4)
        return picker
    }()
    private var sessionID: UUID?
    private var authorization: LivePadResume?
    private var resumeTimeout: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var closingPause: UUID?
    private var awaitingPauseTicket = false
    private var inBackground = false
    private var obscured = false
    private weak var owningScene: UIWindowScene?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var backgroundWorkID: UUID?
    private var challenge: ChallengePeer?
    private var link: LiveLink?
    private var decoder: LiveVideoDecoder?
    private var decodeTask: Task<Void, Never>?
    private var pendingVideo: Data?
    private var report: LivePadStatus?
    private var lastSignature: UInt64?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .label
        statusLabel.text = "Waiting for Mac"
        statusLabel.accessibilityIdentifier = "liveStatus"
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolsButton.setImage(UIImage(systemName: "pencil.tip.crop.circle"), for: .normal)
        toolsButton.accessibilityLabel = "Show drawing tools"
        toolsButton.addTarget(self, action: #selector(showTools), for: .touchUpInside)
        optionsButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        optionsButton.accessibilityLabel = "Drawing options"
        optionsButton.showsMenuAsPrimaryAction = true
        connectionButton.addTarget(self, action: #selector(changeConnection), for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [statusLabel, toolsButton, optionsButton, connectionButton])
        bar.spacing = 8
        bar.alignment = .center
        for button in [toolsButton, optionsButton, connectionButton] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        for item in [bar, surface] {
            view.addSubview(item)
            item.translatesAutoresizingMaskIntoConstraints = false
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safe.topAnchor),
            bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
            surface.topAnchor.constraint(equalTo: bar.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            surface.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        picker.stateAutosaveName = nil
        picker.showsDrawingPolicyControls = false
        picker.colorUserInterfaceStyle = .light
        picker.addObserver(surface.canvas)
        input.onSnapshot = { [weak self] bytes in self?.link?.sendLatest(type: 2, data: bytes) }
        input.onCommitted = { [weak self] count in
            guard let self, let report, report.record.strokeCount != count else { return }
            report.record.strokeCount = count
            report.save()
            updateMenu()
            statusLabel.text = count >= LiveInk.maximumStrokes ? "Stroke limit reached" : "Live"
        }
        input.onContact = { [weak self] type in
            guard let self, sessionID != nil, let report else { return }
            if type == .pencil { report.record.pencilContacts += 1 }
            if type == .direct { report.record.fingerContacts += 1 }
            report.save()
        }
        surface.reset()
        updateControls()
        let events = NotificationCenter.default
        events.addObserver(self, selector: #selector(obscure), name: UIApplication.willResignActiveNotification, object: nil)
        events.addObserver(self, selector: #selector(sceneInactive(_:)), name: UIScene.willDeactivateNotification, object: nil)
        events.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        events.addObserver(self, selector: #selector(sceneBackground(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        events.addObserver(self, selector: #selector(sceneActive(_:)), name: UIScene.didActivateNotification, object: nil)
        events.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
        events.addObserver(self, selector: #selector(locked), name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        events.addObserver(self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        events.addObserver(self, selector: #selector(sceneClosed(_:)), name: UIScene.didDisconnectNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        owningScene = view.window?.windowScene
        if owningScene?.activationState == .foregroundActive { foreground() }
        else if !inBackground { connectIfInvited() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent { endForClosedScene() }
    }

    private func owns(_ note: Notification) -> Bool {
        guard let scene = note.object as? UIWindowScene else { return false }
        return scene === (viewIfLoaded?.window?.windowScene ?? owningScene)
    }

    @objc private func sceneInactive(_ note: Notification) { if owns(note) { obscure() } }
    @objc private func sceneBackground(_ note: Notification) { if owns(note) { background() } }
    @objc private func sceneActive(_ note: Notification) { if owns(note) { foreground() } }
    @objc private func sceneClosed(_ note: Notification) { if owns(note) { endForClosedScene() } }

    private func endForClosedScene() {
        if authorization != nil { finish(state: "stopped", message: "Stopped", reason: "viewClosed") }
    }

    @objc private func obscure() {
        guard !obscured else { return }
        obscured = true
        surface.isHidden = true
        picker.setVisible(false, forFirstResponder: surface.canvas)
        // Commit the opaque background before UIKit takes the scene's app-switcher snapshot.
        CATransaction.flush()
    }

    @objc private func background() {
        obscure()
        guard !inBackground else { return }
        inBackground = true
        guard authorization != nil, let report else { return }
        guard UIApplication.shared.isProtectedDataAvailable else { locked(); return }
        if sessionID != nil || closingPause != nil { allowPauseFlush() }
        input.synchronize()
        releaseVideo()
        report.record.pauseCount += 1
        report.record.authenticated = false
        report.record.state = "paused"
        report.record.phase = "background"
        report.save(immediately: true)
        statusLabel.text = "Paused"
        updateControls()
        if let deadline = authorization?.pause() { armExpiry(deadline) }
        // When switching during a handshake, finish only the proof and ticket exchange.
        // This prevents a second, rapid switch from consuming the only available ticket.
        awaitingPauseTicket = sessionID != nil
        if link != nil, authorization?.ticket != nil { pauseConnection() }
    }

    @objc private func foreground() {
        guard let scene = viewIfLoaded?.window?.windowScene, scene.activationState == .foregroundActive else { return }
        owningScene = scene
        inBackground = false
        endBackgroundWork()
        obscured = false
        surface.isHidden = false
        guard UIApplication.shared.isProtectedDataAvailable else { locked(); return }
        if authorization?.hasExpired() == true { expired(); return }
        if authorization == nil { connectIfInvited(); return }
        if let id = sessionID, !awaitingPauseTicket {
            decodeNext(id: id)
            if surface.canvas.isUserInteractionEnabled { showTools() }
        } else { resumeIfReady() }
    }

    @objc private func locked() {
        obscure()
        if authorization != nil { finish(state: "stopped", message: "iPad locked", reason: "locked") }
    }

    @objc private func unlocked() {
        // Suspension can delay the lock notification. Restored protected data also proves an intervening lock.
        if authorization != nil { finish(state: "stopped", message: "iPad locked", reason: "locked") }
    }

    private func armExpiry(_ deadline: ContinuousClock.Instant) {
        resumeTimeout?.cancel()
        resumeTimeout = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self, authorization?.deadline == deadline else { return }
            expired()
        }
    }

    private func allowPauseFlush() {
        guard backgroundTask == .invalid else { return }
        let work = UUID()
        backgroundWorkID = work
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Pause display sharing") { [weak self] in
            guard let self, backgroundWorkID == work else { return }
            endBackgroundWork()
            if inBackground, awaitingPauseTicket {
                finish(state: "stopped", message: "Start sharing again on your Mac.", reason: "pauseInterrupted")
            }
        }
    }

    private func endBackgroundWork() {
        backgroundWorkID = nil
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    private func expired() {
        finish(state: "stopped", message: "Resume expired. Start sharing again on your Mac.", reason: "resumeExpired")
    }

    @objc private func changeConnection() {
        if authorization == nil { connectIfInvited(manual: true) }
        else { finish(state: "stopped", message: "Stopped", reason: "user") }
    }

    private func connectIfInvited(manual: Bool = false) {
        guard authorization == nil, view.window != nil, !inBackground,
              UIApplication.shared.isProtectedDataAvailable, UIApplication.shared.applicationState != .background else { return }
        do {
            guard let envelope = try LivePadInvitation.take() else {
                if manual { statusLabel.text = "Waiting for a new Mac invitation" }
                return
            }
            report = LivePadStatus(runID: envelope.runID)
            report?.save(immediately: true)
            guard let invitation = try? ProbeInvitation.parse(envelope.invitation) else {
                finish(state: "failed", message: "Invalid Mac invitation", reason: "invitation")
                return
            }
            authorization = LivePadResume(invitation)
            connect(invitation, resuming: false)
        } catch { statusLabel.text = "Couldn’t read the Mac invitation" }
    }

    private func resumeIfReady() {
        guard !inBackground, !obscured, sessionID == nil, closingPause == nil, retry == nil,
              let authorization, let invitation = authorization.ticket, authorization.deadline != nil else { return }
        guard !authorization.hasExpired() else { expired(); return }
        guard UIApplication.shared.isProtectedDataAvailable else { locked(); return }
        connect(invitation, resuming: true)
    }

    private func connect(_ invitation: ProbeInvitation, resuming: Bool) {
        let id = UUID()
        sessionID = id
        report?.record.state = resuming ? "resuming" : "connecting"
        report?.record.phase = "authenticating"
        report?.record.authenticated = false
        statusLabel.text = resuming ? "Reconnecting to Mac…" : "Connecting to Mac…"
        updateControls()
        let peer = LiveLink.connect(invitation: invitation, onReady: { [weak self] connection in
            guard let self, sessionID == id else { connection.stop(); return }
            guard authorization?.hasExpired() == false, UIApplication.shared.isProtectedDataAvailable else {
                connection.end(.stop)
                if !UIApplication.shared.isProtectedDataAvailable { locked() } else { expired() }
                return
            }
            authorization?.authenticated(using: invitation)
            challenge = nil
            link = connection
            if resuming { report?.record.resumeCount += 1 }
            if !inBackground, !awaitingPauseTicket {
                authorization?.returned()
                resumeTimeout?.cancel()
                resumeTimeout = nil
            }
            report?.record.authenticated = !inBackground
            report?.record.phase = awaitingPauseTicket ? "waitingForPauseTicket" : "waitingForVideo"
            report?.save(immediately: true)
            if !awaitingPauseTicket { statusLabel.text = "Waiting for video…" }
            connection.onResumeInvitation = { [weak self] next in
                guard let self, sessionID == id else { return }
                guard authorization?.accept(next) == true else {
                    finish(state: "failed", message: "Invalid resume invitation", reason: "resumeInvitation")
                    return
                }
                if awaitingPauseTicket { pauseConnection() }
            }
            connection.onMessage = { [weak self] type, bytes in
                guard let self, sessionID == id, type == 1, !inBackground, !awaitingPauseTicket else { return }
                report?.record.receivedFrames += 1
                report?.save()
                pendingVideo = bytes
                decodeNext(id: id)
            }
            connection.onClose = { [weak self] _ in
                guard let self, sessionID == id else { return }
                finish(state: "failed", message: "Mac disconnected", reason: "disconnected")
            }
            connection.startReading()
        }, onError: { [weak self] reason in
            guard let self, sessionID == id else { return }
            let failure = challenge?.diagnostics.failure
            if resuming, isTransient(failure), authorization?.hasExpired() == false {
                sessionID = nil
                challenge = nil
                awaitingPauseTicket = false
                retry = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled, let self else { return }
                    retry = nil
                    resumeIfReady()
                }
            } else { finish(state: "failed", message: reason, reason: "connection") }
        })
        challenge = peer
        peer.onObservation = { [weak self] observation in
            guard let self, sessionID == id, let report else { return }
            report.record.challenge = observation
            report.save()
        }
        report?.record.challenge = peer.diagnostics
        report?.save(immediately: true)
    }

    private func isTransient(_ failure: ChallengeDiagnostics.Failure?) -> Bool {
        switch failure {
        case .path, .tls, .send, .incompleteRecord, .timeout: true
        default: false
        }
    }

    private func pauseConnection() {
        guard let connection = link, let id = sessionID else { return }
        sessionID = nil
        link = nil
        awaitingPauseTicket = false
        closingPause = id
        connection.onClose = nil
        connection.onMessage = nil
        connection.onResumeInvitation = nil
        connection.end(.pause) { [weak self] in
            guard let self, closingPause == id else { return }
            closingPause = nil
            endBackgroundWork()
            resumeIfReady()
        }
    }

    private func prepareVideo(id: UUID) -> Bool {
        if decoder != nil { return true }
        guard let device = MTLCreateSystemDefaultDevice(), let video = LiveVideoView(device: device) else {
            finish(state: "failed", message: "Video display unavailable", reason: "render")
            return false
        }
        video.onPresented = { [weak self] width, height, signature in
            self?.presented(id: id, width: width, height: height, signature: signature)
        }
        video.onError = { [weak self] in
            guard let self, sessionID == id, !obscured, !inBackground else { return }
            finish(state: "failed", message: "Video display unavailable", reason: "render")
        }
        surface.install(video)
        decoder = LiveVideoDecoder()
        return true
    }

    private func decodeNext(id: UUID) {
        guard !obscured, !inBackground, !awaitingPauseTicket, decodeTask == nil, let bytes = pendingVideo,
              prepareVideo(id: id), let decoder else { return }
        pendingVideo = nil
        decodeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let frame = try await decoder.decode(bytes)
                guard let self, sessionID == id, !Task.isCancelled, !inBackground, !awaitingPauseTicket else { return }
                if obscured {
                    pendingVideo = pendingVideo ?? bytes
                    decodeTask = nil
                    return
                }
                report?.record.decodedFrames += 1
                surface.show(frame)
                decodeTask = nil
                decodeNext(id: id)
            } catch {
                guard let self, sessionID == id, !Task.isCancelled, !inBackground, !awaitingPauseTicket else { return }
                finish(state: "failed", message: "Couldn’t decode the shared display", reason: "decode")
            }
        }
    }

    private func presented(id: UUID, width: Int, height: Int, signature: UInt64) {
        guard sessionID == id, !inBackground, !awaitingPauseTicket, let report else { return }
        let first = !surface.canvas.isUserInteractionEnabled
        report.record.renderedFrames += 1
        if let lastSignature, lastSignature != signature { report.record.changedFrames += 1 }
        lastSignature = signature
        report.record.videoWidth = width
        report.record.videoHeight = height
        if first {
            report.record.state = "live"
            report.record.phase = "displaying"
            statusLabel.text = "Live"
            surface.canvas.isUserInteractionEnabled = true
            UIApplication.shared.isIdleTimerDisabled = true
            updateControls()
            if !obscured { showTools() }
            if report.record.resumeCount > 0 { input.synchronize(force: true) }
        }
        report.save(immediately: first)
    }

    private func finish(state: String, message: String, reason: String) {
        authorization = nil
        sessionID = nil
        awaitingPauseTicket = false
        closingPause = nil
        resumeTimeout?.cancel()
        resumeTimeout = nil
        retry?.cancel()
        retry = nil
        link?.onClose = nil
        link?.onMessage = nil
        link?.onResumeInvitation = nil
        link?.end(.stop)
        link = nil
        challenge?.cancel()
        challenge = nil
        endBackgroundWork()
        releaseVideo()
        lastSignature = nil
        input.reset()
        surface.reset()
        report?.record.state = state
        report?.record.authenticated = false
        report?.record.reason = reason
        report?.save(immediately: true)
        statusLabel.text = message
        updateControls()
    }

    private func releaseVideo() {
        decodeTask?.cancel()
        decodeTask = nil
        pendingVideo = nil
        if let decoder { Task { await decoder.close() } }
        decoder = nil
        picker.setVisible(false, forFirstResponder: surface.canvas)
        surface.canvas.resignFirstResponder()
        surface.pauseVideo()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @objc private func showTools() {
        guard surface.canvas.isUserInteractionEnabled else { return }
        picker.setVisible(true, forFirstResponder: surface.canvas)
        surface.canvas.becomeFirstResponder()
    }

    private func updateControls() {
        toolsButton.isEnabled = surface.canvas.isUserInteractionEnabled
        optionsButton.isEnabled = surface.canvas.isUserInteractionEnabled
        connectionButton.setTitle(authorization == nil ? "Connect" : "Stop", for: .normal)
        connectionButton.tintColor = authorization == nil ? .systemBlue : .systemRed
        updateMenu()
    }

    private func updateMenu() {
        let canvas = surface.canvas
        let finger = UIAction(title: "Draw with finger", image: UIImage(systemName: "hand.draw"),
                              state: canvas.drawingPolicy == .anyInput ? .on : .off) { [weak self] _ in
            guard let self else { return }
            surface.canvas.drawingPolicy = surface.canvas.drawingPolicy == .anyInput ? .pencilOnly : .anyInput
            updateMenu()
        }
        let clear = UIAction(title: "Clear drawing", image: UIImage(systemName: "trash"), attributes: .destructive) {
            [weak self] _ in self?.input.clear()
        }
        if canvas.drawing.strokes.isEmpty { clear.attributes.insert(.disabled) }
        optionsButton.menu = UIMenu(children: [finger, clear])
    }
}
