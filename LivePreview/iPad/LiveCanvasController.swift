import Metal
import PencilKit
import UIKit

@MainActor
final class LiveCanvasController: UIViewController, PKToolPickerObserver {
    let canvasColumn = UIStackView()
    private let surface = LiveCanvasSurface()
    private lazy var input = LiveCanvasInput(canvas: surface.canvas)
    private let statusView = LiveCanvasStatusView()
    private let displayButton = UIButton(type: .system)
    let settingsButton = UIButton(type: .system)
    private lazy var settingsSize = [
        settingsButton.widthAnchor.constraint(equalToConstant: 44),
        settingsButton.heightAnchor.constraint(equalToConstant: 44)
    ]
    private let statusBar = UIStackView()
    private let routeLabel = UILabel()
    private let videoButton = UIButton(type: .system)
    private let connectionButton = UIButton(type: .system)
    private lazy var pairing = LivePadPairing(presenter: self, idle: { [weak self] in
        guard let self else { return false }
        // A full-screen connection sheet can detach its presenting canvas from the window.
        let scene = owningScene ?? viewIfLoaded?.window?.windowScene
        return authorization == nil && !inBackground && !obscured && scene?.activationState == .foregroundActive
    }, session: { [weak self] in
        guard let self, !inBackground, !obscured, !(link != nil && playback.wantsFrozen),
              authorization != nil, let raw = report?.record.runID,
              let run = UUID(uuidString: raw), let route = connectedRoute else { return nil }
        return LivePadRouteActivity(run: run, route: route, live: link != nil && report?.record.authenticated == true)
    }, status: { [weak self] message in self?.statusView.text = message }, revoked: { [weak self] in
        self?.finish(state: "stopped", message: "Mac forgotten", reason: "forgotten")
    }, receive: { [weak self] run, invitation in
        guard let self else { return }
        if authorization != nil {
            // An authenticated pairing response can recover a failed route within the
            // same sharing session. A live link owns its make-before-break handoffs.
            guard report?.record.runID == run.uuidString, link == nil, closingPause == nil,
                  authorization?.deadline != nil, authorization?.hasExpired() == false,
                  authorization?.redirect(to: invitation) == true else { return }
            sessionID = nil
            challenge?.cancel()
            challenge = nil
            retry?.cancel()
            retry = nil
            resumeIfReady()
            return
        }
        report = LivePadStatus(runID: run.uuidString)
        authorization = LivePadResume(invitation)
        connect(invitation, resuming: false)
    })
    let picker: PKToolPicker = {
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
    private let routeCandidate = LivePadRouteCandidate()
    private var connectedRoute: LiveMediaRoute?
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
    #if DEBUG
    private let measuringPixelChanges = CommandLine.arguments.contains("--measure-decoded-pixels")
    #else
    private let measuringPixelChanges = false
    #endif
    private var decoder: LiveVideoDecoder?
    private var decodeTask: Task<Void, Never>?
    private var pendingVideo: Data?
    private var playback = LiveVideoPlayback()
    private var report: LivePadStatus?
    private var lastSignature: UInt64?
    private var selection = LivePadDisplaySelection()
    private var drawings = LivePadDrawings()
    private var pendingBaseline: LiveInk?
    private(set) var displayReady = false
    var studio: LiveStudioPad?
    var onAdditionalControl: ((Data) throws -> Void)?
    var onVectorRestore: (([LiveInkStroke]) -> Void)?
    var activeDisplayID: UUID? { selection.active?.id }
    var activeDisplayDocumentID: UUID? { selection.active?.documentID }
    var activeDisplayEpoch: UUID? { selection.active == nil ? nil : selection.lastEpoch }
    var cursorVideoStatus: String? { playback.cursorVideoStatus }
    private var liveStatus: String {
        guard let display = selection.active else { return "Live" }
        return playback.phase == .unavailable ? "Live · \(display.name)" : display.name
    }

    func sendFeatureControl(_ bytes: Data, preview: Bool = false) {
        guard displayReady, activeDisplayEpoch != nil, !inBackground, !obscured else { return }
        if preview { link?.sendControlPreview(bytes) }
        else { link?.sendControl(bytes) }
    }

    func positionSettings(in toolbar: StudioToolbarContents?) {
        let size = toolbar == nil ? 44 : StudioToolbarContents.targetSize(in: traitCollection)
        for constraint in settingsSize where constraint.constant != size { constraint.constant = size }
        let destination = toolbar ?? statusBar
        guard settingsButton.superview !== destination else { return }
        (settingsButton.superview as? UIStackView)?.removeArrangedSubview(settingsButton)
        settingsButton.removeFromSuperview()
        if let toolbar {
            toolbar.addArrangedSubview(settingsButton)
            toolbar.fit()
        } else if let index = statusBar.arrangedSubviews.firstIndex(of: connectionButton) {
            statusBar.insertArrangedSubview(settingsButton, at: index)
        }
    }

    func showCursorStatus(_ message: String?) {
        statusView.showCursorStatus(message, liveStatus: liveStatus, displayReady: displayReady)
    }

    func dismissNativePicker() {
        picker.setVisible(false, forFirstResponder: surface.canvas)
        surface.canvas.resignFirstResponder()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.tintColor = StudioRailStyle.accent
        view.backgroundColor = StudioRailStyle.graphite
        surface.backgroundColor = StudioRailStyle.matte
        statusView.text = "Waiting for Mac"
        displayButton.setImage(UIImage(systemName: "display.2"), for: .normal)
        displayButton.accessibilityLabel = "Choose Mac display"
        displayButton.accessibilityIdentifier = "liveDisplayPicker"
        displayButton.showsMenuAsPrimaryAction = true
        videoButton.accessibilityIdentifier = "liveVideoToggle"
        videoButton.addTarget(self, action: #selector(toggleVideo), for: .touchUpInside)
        settingsButton.setImage(UIImage(systemName: "gearshape"), for: .normal)
        settingsButton.accessibilityLabel = "Settings"
        settingsButton.accessibilityIdentifier = "studio.settings"
        settingsButton.isPointerInteractionEnabled = true
        settingsButton.addAction(UIAction { [weak self] _ in self?.studio?.showSettings() }, for: .touchUpInside)
        connectionButton.accessibilityIdentifier = "liveConnection"
        connectionButton.addTarget(self, action: #selector(changeConnection), for: .touchUpInside)
        routeLabel.font = .preferredFont(forTextStyle: .caption1)
        routeLabel.adjustsFontForContentSizeCategory = true
        routeLabel.textColor = StudioRailStyle.secondary
        routeLabel.accessibilityIdentifier = "liveTransport"
        routeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusBar.overrideUserInterfaceStyle = .dark
        statusBar.tintColor = StudioRailStyle.glyph
        for item in [displayButton, statusView, settingsButton, routeLabel, videoButton, connectionButton] {
            statusBar.addArrangedSubview(item)
        }
        statusBar.spacing = 5
        statusBar.alignment = .center
        NSLayoutConstraint.activate(settingsSize)
        for button in [displayButton, videoButton, connectionButton] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let width = button === displayButton ? button.widthAnchor.constraint(equalToConstant: 44)
                                                 : button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
            width.priority = UILayoutPriority(999)
            width.isActive = true
        }
        canvasColumn.axis = .vertical
        // Neighboring views can round fractional heights to different pixels.
        canvasColumn.spacing = 1
        canvasColumn.addArrangedSubview(surface)
        for item in [statusBar, canvasColumn] {
            view.addSubview(item)
            item.translatesAutoresizingMaskIntoConstraints = false
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            statusView.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: 0.2),
            statusBar.topAnchor.constraint(equalTo: safe.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
            statusBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
            canvasColumn.topAnchor.constraint(equalTo: statusBar.bottomAnchor),
            canvasColumn.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            canvasColumn.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            canvasColumn.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        picker.stateAutosaveName = nil
        picker.showsDrawingPolicyControls = false
        picker.colorUserInterfaceStyle = .light
        picker.addObserver(surface.canvas)
        picker.addObserver(self)
        input.onSnapshot = { [weak self] bytes, isPreview in
            guard let self, let epoch = activeDisplayEpoch, displayReady else { return }
            let scoped = LiveDisplayPacket.wrap(bytes, epoch: epoch)
            if isPreview {
                link?.sendLatest(type: 2, data: scoped)
            } else {
                link?.sendInkCommit(scoped)
                if let document = activeDisplayDocumentID, let revision = input.nativeRevision,
                   drawings.native.remember(input.committedDrawing, document: document, revision: revision, size: surface.canvas.bounds.size) {
                    studio?.feature(StudioEditHistory.self)?.sendRetainedRevisions()
                }
            }
        }
        input.onCommitted = { [weak self] count in
            guard let self, let report, report.record.strokeCount != count else { return }
            report.record.strokeCount = count
            report.save()
            statusView.text = count >= LiveInk.maximumStrokes ? "Stroke limit reached" : liveStatus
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
        studio = LiveStudioPad(controller: self, surface: surface, input: input)
        updateControls()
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
        pairing.background()
        if authorization != nil { finish(state: "stopped", message: "Stopped", reason: "viewClosed") }
    }

    @objc private func obscure() {
        guard !obscured else { return }
        studio?.touchView.cancelContact()
        routeCandidate.cancel()
        obscured = true
        canvasColumn.isHidden = true
        picker.setVisible(false, forFirstResponder: surface.canvas)
        // Commit the opaque background before UIKit takes the scene's app-switcher snapshot.
        CATransaction.flush()
    }

    @objc private func background() {
        obscure()
        guard !inBackground else { return }
        inBackground = true
        pairing.background()
        routeCandidate.cancel()
        guard authorization != nil, let report else { return }
        guard UIApplication.shared.isProtectedDataAvailable else { locked(); return }
        if sessionID != nil || closingPause != nil { allowPauseFlush() }
        input.synchronize()
        resetDisplayConnection()
        report.record.pauseCount += 1
        report.record.authenticated = false
        report.record.state = "paused"
        report.record.phase = "background"
        report.save(immediately: true)
        statusView.text = "Paused"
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
        canvasColumn.isHidden = false
        guard UIApplication.shared.isProtectedDataAvailable else { locked(); return }
        pairing.foreground()
        if authorization?.hasExpired() == true { expired(); return }
        if authorization == nil { connectIfInvited(); return }
        if let id = sessionID, !awaitingPauseTicket {
            surface.video?.presentNext()
            decodeNext(id: id)
        } else { resumeIfReady() }
    }

    @objc private func locked() {
        obscure()
        pairing.background()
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
        finish(state: "stopped", message: "Looking for your paired Mac…", reason: "resumeExpired")
    }

    @objc private func changeConnection() {
        if authorization == nil { connectIfInvited(manual: true) }
        else {
            pairing.stopped(run: report?.record.runID)
            finish(state: "stopped", message: "Stopped", reason: "user")
        }
    }

    private func connectIfInvited(manual: Bool = false) {
        guard authorization == nil, view.window != nil, !inBackground,
              UIApplication.shared.isProtectedDataAvailable, UIApplication.shared.applicationState != .background else { return }
#if ANNOTATE_DEVELOPMENT_INVITATIONS
        do {
            guard let envelope = try LivePadInvitation.take() else {
                if manual { pairing.choose() }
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
        } catch { statusView.text = "Couldn’t read the Mac invitation" }
#else
        if manual { pairing.choose() }
#endif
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
        report?.record.bluetoothControl = invitation.usesBluetooth ? LiveBluetoothTraffic() : nil
        report?.record.bluetoothStage = nil
        report?.record.bluetoothInkPreviewRoundTripMs = nil
        if invitation.usesBluetooth {
            LivePadBluetoothTransport.shared.onProgress = { [weak self] stage in
                guard let self, sessionID == id, let report, !report.record.authenticated, report.record.bluetoothStage != stage else { return }
                report.record.bluetoothStage = stage
                if !report.record.authenticated { statusView.text = stage }
                report.save(immediately: true)
            }
        }
        report?.record.phase = "authenticating"
        report?.record.authenticated = false
        statusView.text = resuming ? "Reconnecting to Mac…" : "Connecting to Mac…"
        updateControls()
        let peer = LiveLink.connect(invitation: invitation, onReady: { [weak self] connection in
            guard let self, sessionID == id else { connection.stop(); return }
            install(connection, invitation: invitation, id: id, resuming: resuming)
        }, onError: { [weak self] reason in
            guard let self, sessionID == id else { return }
            let failure = challenge?.diagnostics.failure
            pairing.mediaFailed(invitation, run: report?.record.runID)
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

    private func install(_ connection: LiveLink, invitation: ProbeInvitation, id: UUID, resuming: Bool, hasTicket: Bool = false) {
        guard authorization?.hasExpired() == false, UIApplication.shared.isProtectedDataAvailable else {
            connection.end(.stop)
            if !UIApplication.shared.isProtectedDataAvailable { locked() } else { expired() }
            return
        }
        if !hasTicket { authorization?.authenticated(using: invitation) }
        connectedRoute = LiveMediaRoute(invitation)
        pairing.finishedOffer(run: report?.record.runID)
        report?.record.mediaRoute = connectedRoute?.rawValue
        report?.record.bluetoothControl = invitation.usesBluetooth ? LiveBluetoothTraffic() : nil
        report?.record.bluetoothInkPreviewRoundTripMs = nil
        if !invitation.usesBluetooth { report?.record.bluetoothStage = nil }
        challenge = nil
        link = connection
        if resuming { report?.record.resumeCount += 1 }
        if !inBackground, !awaitingPauseTicket {
            authorization?.returned()
            resumeTimeout?.cancel()
            resumeTimeout = nil
        }
        report?.record.authenticated = !inBackground
        pairing.refreshDiscovery()
        if invitation.usesBluetooth {
            report?.record.bluetoothStage = "Connected over Bluetooth"
            connection.onRadioReceipt = { [weak self] duration in
                guard let self, sessionID == id else { return }
                report?.record.bluetoothInkPreviewRoundTripMs = duration
                report?.save()
            }
        }
        report?.record.phase = awaitingPauseTicket ? "waitingForPauseTicket" : "waitingForVideo"
        report?.save(immediately: true)
        if !awaitingPauseTicket { statusView.text = "Waiting for video…" }
        connection.onResumeInvitation = { [weak self] next in
            guard let self, sessionID == id else { return }
            guard authorization?.accept(next) == true else {
                finish(state: "failed", message: "Invalid resume invitation", reason: "resumeInvitation")
                return
            }
            if awaitingPauseTicket { pauseConnection() }
        }
        connection.onMessage = { [weak self] type, bytes in
            guard let self, sessionID == id, !inBackground, !awaitingPauseTicket else { return }
            if type == 7 {
                do { try receiveControl(bytes) }
                catch { finish(state: "failed", message: "Invalid Mac control message", reason: "control") }
            } else if type == 1 {
                guard playback.mayDecode else { return }
                if selection.lastEpoch == nil, selection.catalog.isEmpty {
                    finish(state: "failed", message: "Update Annotate Live on your Mac to share a display.",
                           reason: "displayProtocol")
                    return
                }
                guard let packet = LiveDisplayPacket.unwrap(bytes), selection.accepts(packet.epoch) else { return }
                report?.record.receivedFrames += 1
                report?.save()
                pendingVideo = packet.payload
                decodeNext(id: id)
            }
        }
        connection.onClose = { [weak self] _ in
            guard let self, sessionID == id else { return }
            recoverTransport()
        }
        connection.startReading()
    }

    private var mayStageRoute: Bool {
        !inBackground && !obscured && UIApplication.shared.isProtectedDataAvailable && playback.phase != .freezing &&
            studio?.hasUnfinishedGesture != true && studio?.feature(StudioEditHistory.self)?.hasPendingActions != true
    }

    /// A replacement first authenticates beside the existing link. Only then fence this
    /// display epoch and flush the final drawing ahead of Pause on its original transport.
    private func stageRoute(_ invitation: ProbeInvitation, proposal: UUID?) {
        guard let original = link, let oldID = sessionID, let authorization else { return }
        let decline = { [weak self, weak original] in
            guard let self, let original, link === original, sessionID == oldID else { return }
            if let proposal, let answer = try? LiveRouteHandoff.declined(proposal) { original.sendControl(answer) }
        }
        guard mayStageRoute else { decline(); return }
        let failed = { [weak self] in
            if let self, sessionID == oldID { pairing.mediaFailed(invitation, run: report?.record.runID) }
            decline()
        }
        do {
            try routeCandidate.start(invitation, using: authorization) { [weak self, weak original] next, proven in
                guard let self, let original, link === original, sessionID == oldID, mayStageRoute else {
                    decline()
                    next.stop()
                    return
                }
                input.synchronize(force: true)
                original.onClose = nil
                original.onMessage = nil
                original.onResumeInvitation = nil
                resetDisplayConnection()
                original.end(.pause)
                let id = UUID()
                sessionID = id
                self.authorization = proven
                install(next, invitation: invitation, id: id, resuming: true, hasTicket: true)
                updateControls()
            } failed: { failed() } abandoned: { decline() }
        } catch { failed() }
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
        pairing.refreshDiscovery()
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

    private func prepareVideo(id: UUID, epoch: UUID) -> Bool {
        if decoder != nil { return true }
        if surface.video != nil {
            // The existing Metal layer still holds this grant's frozen image and live ink.
            decoder = LiveVideoDecoder(measuringPixelChanges: measuringPixelChanges)
            return true
        }
        guard let device = MTLCreateSystemDefaultDevice(), let video = LiveVideoView(device: device) else {
            finish(state: "failed", message: "Video display unavailable", reason: "render")
            return false
        }
        video.onPresented = { [weak self] width, height, signature in
            self?.presented(id: id, epoch: epoch, width: width, height: height, signature: signature)
        }
        video.onError = { [weak self] in
            guard let self, sessionID == id, selection.accepts(epoch), !obscured, !inBackground else { return }
            finish(state: "failed", message: "Video display unavailable", reason: "render")
        }
        surface.install(video)
        decoder = LiveVideoDecoder(measuringPixelChanges: measuringPixelChanges)
        return true
    }

    private func decodeNext(id: UUID) {
        guard playback.mayDecode, !obscured, !inBackground, !awaitingPauseTicket, decodeTask == nil, let bytes = pendingVideo,
              let epoch = activeDisplayEpoch, prepareVideo(id: id, epoch: epoch), let decoder else { return }
        pendingVideo = nil
        decodeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let frame = try await decoder.decode(bytes)
                guard let self, sessionID == id, selection.accepts(epoch), !Task.isCancelled, !inBackground, !awaitingPauseTicket else { return }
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
                guard let self, sessionID == id, selection.accepts(epoch), !Task.isCancelled, !inBackground, !awaitingPauseTicket else { return }
                finish(state: "failed", message: "Couldn’t decode the shared display", reason: "decode")
            }
        }
    }

    private func presented(id: UUID, epoch: UUID, width: Int, height: Int, signature: UInt64?) {
        guard sessionID == id, selection.accepts(epoch), !inBackground, !awaitingPauseTicket, let report else { return }
        let first = !displayReady
        let resumed = playback.phase == .waitingForFreshFrame
        playback.didPresent()
        if resumed { updateControls() }
        report.record.renderedFrames += 1
        if let signature {
            let changed = lastSignature.map { $0 != signature } ?? false
            report.record.changedFrames = (report.record.changedFrames ?? 0) + (changed ? 1 : 0)
            lastSignature = signature
        }
        report.record.videoWidth = width
        report.record.videoHeight = height
        if first { activateDrawingSurface() }
        report.record.phase = "displaying"
        report.save(immediately: first || resumed)
    }

    private func activateDrawingSurface() {
        guard let descriptor = selection.active, let baseline = pendingBaseline, let report else { return }
        restoreDrawing(baseline, document: descriptor.documentID)
        pendingBaseline = nil
        displayReady = true
        report.record.state = "live"
        statusView.text = liveStatus
        surface.canvas.isUserInteractionEnabled = true
        UIApplication.shared.isIdleTimerDisabled = true
        updateControls()
    }

    var retainedNativeRevisions: [UUID] {
        activeDisplayDocumentID.map { drawings.native.revisions(for: $0) } ?? []
    }

    func restoreDrawing(_ ink: LiveInk, document: UUID) {
        let pencil = ink.strokes.filter { $0.shape == nil }
        let native = drawings.drawing(for: document, strokes: pencil, size: surface.canvas.bounds.size, revision: ink.nativeRevision)
        input.restore(native, strokes: pencil, nativeRevision: ink.nativeRevision)
        onVectorRestore?(ink.strokes.filter { $0.shape != nil })
        report?.record.strokeCount = ink.strokes.count
        statusView.text = liveStatus
    }

    private func finish(state: String, message: String, reason: String) {
        pairing.finishedOffer(run: report?.record.runID)
        routeCandidate.cancel()
        connectedRoute = nil
        authorization = nil
        playback = LiveVideoPlayback()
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
        pairing.refreshDiscovery()
        challenge?.cancel()
        challenge = nil
        endBackgroundWork()
        resetDisplayConnection()
        drawings = LivePadDrawings()
        report?.record.state = state
        report?.record.authenticated = false
        report?.record.reason = reason
        report?.save(immediately: true)
        statusView.text = message
        updateControls()
    }

    private func stopDecoder() {
        decodeTask?.cancel()
        decodeTask = nil
        pendingVideo = nil
        if let decoder { Task { await decoder.close() } }
        decoder = nil
    }

    private func releaseVideo() {
        stopDecoder()
        picker.setVisible(false, forFirstResponder: surface.canvas)
        surface.canvas.resignFirstResponder()
        surface.pauseVideo()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func showPencilKitTools(for tool: LiveStudioTool) {
        guard tool.isPencilKit, let studio, displayReady else { return }
        studio.dismissPanel { [weak self] in
            guard let self, displayReady, surface.canvas.isUserInteractionEnabled else { return }
            if studio.tool != tool { studio.select(tool) }
            picker.setVisible(true, forFirstResponder: surface.canvas)
            surface.canvas.becomeFirstResponder()
        }
    }

    func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        if #unavailable(iOS 18) { studio?.acceptPickerTool(toolPicker.selectedTool) }
    }

    @available(iOS 18, *)
    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        if let ink = toolPicker.selectedToolItem as? PKToolPickerInkingItem {
            studio?.acceptPickerTool(ink.inkingTool)
        } else if let eraser = toolPicker.selectedToolItem as? PKToolPickerEraserItem {
            studio?.acceptPickerTool(eraser.eraserTool)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateRouteLabel()
    }

    private func updateRouteLabel() {
        let title: String?
        switch connectedRoute {
        case .cable: title = "USB-C"
        case .nearby: title = "Nearby Wi-Fi"
        case .local: title = "Wi-Fi"
        case .bluetooth: title = "Bluetooth"
        case nil: title = nil
        }
        if routeLabel.text != title { routeLabel.text = title }
        let hidden = !displayReady || title == nil || view.bounds.width < 550 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if routeLabel.isHidden != hidden { routeLabel.isHidden = hidden }
    }

    private func updateControls() {
        connectionButton.setTitle(authorization == nil ? "Connect" : "Stop", for: .normal)
        connectionButton.tintColor = authorization == nil ? StudioRailStyle.mint : .systemRed
        updateRouteLabel()
        updateVideoButton()
        updateDisplayMenu()
        studio?.refresh()
    }

    @objc private func toggleVideo() {
        guard displayReady, !obscured, !inBackground, let link, let epoch = activeDisplayEpoch,
              let mode = playback.requestToggle() else { return }
        if mode == .frozen {
            routeCandidate.cancel()
            surface.video?.hold()
            stopDecoder()
        }
        updateControls()
        report?.save(immediately: true)
        let control = LiveVideoControl(kind: .request, epoch: epoch, mode: mode)
        if let bytes = try? JSONEncoder().encode(control) { link.sendControl(bytes) }
    }

    private func updateVideoButton() {
        videoButton.isHidden = playback.phase == .unavailable
        videoButton.isEnabled = displayReady && playback.mayToggle
        let title: String
        switch playback.phase {
        case .unavailable, .live: title = "LIVE"
        case .freezing: title = "Freezing…"
        case .frozen: title = "Frozen"
        case .resuming, .waitingForFreshFrame: title = "Resuming…"
        }
        let isLive = playback.phase == .live
        var style = UIButton.Configuration.plain()
        style.cornerStyle = .capsule
        style.buttonSize = .small
        style.title = title
        style.image = UIImage(systemName: isLive ? "circle.fill" : "pause.fill",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold))
        style.imagePadding = 5
        style.baseForegroundColor = isLive ? StudioRailStyle.mint : StudioRailStyle.glyph
        style.background.backgroundColor = isLive ? StudioRailStyle.selection : StudioRailStyle.graphite
        style.background.strokeColor = StudioRailStyle.border
        style.background.strokeWidth = 1
        style.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        videoButton.configuration = style
        videoButton.accessibilityLabel = playback.phase == .frozen ? "Resume Mac video" : "Freeze Mac video"
        videoButton.accessibilityValue = title
        report?.record.videoMode = playback.phase == .unavailable ? nil : playback.phase.rawValue
    }

}

extension LiveCanvasController {
    private func updateDisplayMenu() {
        let rows = selection.catalog
        displayButton.isHidden = rows.isEmpty
        displayButton.isEnabled = link != nil && selection.lastEpoch != nil && selection.pending == nil
        displayButton.accessibilityValue = selection.active?.name
        displayButton.menu = UIMenu(title: "Mac displays", children: rows.enumerated().map { index, row in
            let duplicates = rows.filter { $0.name == row.name }.count > 1
            let title = duplicates ? "\(row.name) (\(index + 1))" : row.name
            let action = UIAction(title: title, state: selection.active?.id == row.id ? .on : .off) { [weak self] _ in
                self?.selectDisplay(row.id)
            }
            action.subtitle = "\(Int(row.width)) × \(Int(row.height))"
            return action
        })
    }

    private func selectDisplay(_ id: UUID) {
        guard link != nil, !inBackground, !obscured, selection.pending == nil, selection.active?.id != id,
              selection.catalog.contains(where: { $0.id == id }) else { return }
        let previous = selection.active
        // The reliable request follows this last committed snapshot on the authenticated stream.
        input.synchronize(force: true)
        guard let request = selection.request(id) else { return }
        fenceDisplay(previous)
        statusView.text = "Switching display…"
        updateControls()
        do { link?.sendControl(try request.encode()) }
        catch { finish(state: "failed", message: "Couldn’t switch displays", reason: "displayRequest") }
    }

    func recoverSlideInk(epoch: UUID) {
        guard selection.accepts(epoch), let previous = selection.active, let link else { return }
        selection.suspend()
        fenceDisplay(previous)
        statusView.text = "Refreshing shared display…"
        updateControls()
        do { link.sendControl(try LiveDisplayControl.select(display: previous.id, epoch: epoch).encode()) }
        catch { finish(state: "failed", message: "Couldn’t refresh the shared display", reason: "displayRequest") }
    }

    func receiveControl(_ bytes: Data) throws {
        if let command = try LiveDisplayControl.decode(bytes) {
            switch command {
            case .catalog(let rows):
                let previous = selection.active
                selection.replaceCatalog(rows)
                if previous != nil, selection.active == nil {
                    fenceDisplay(previous)
                    statusView.text = "Choose a shared display"
                }
                drawings.keep(Set(rows.map(\.documentID)))
            case let .activate(id, epoch, ink):
                let previous = selection.active
                var next = selection
                guard let row = next.activate(id, epoch: epoch)
                else { throw ProbeFailure("The Mac activated an unavailable display.") }
                selection.suspend()
                fenceDisplay(previous)
                selection = next
                _ = surface.configure(for: row)
                pendingBaseline = ink
                statusView.text = "Waiting for \(row.name)…"
                let acknowledgement = LiveDisplayControl.acknowledge(display: id, epoch: epoch, wantsFrozen: playback.wantsFrozen,
                                                                     supportsInkReset: true)
                link?.sendControl(try acknowledgement.encode())
            case let .resetInk(epoch, id):
                guard selection.accepts(epoch), let document = activeDisplayDocumentID else { return }
                link?.discardWaitingSnapshot()
                studio?.touchView.cancelContact()
                surface.canvas.drawingGestureRecognizer.isEnabled = false
                studio?.feature(StudioEditHistory.self)?.slideChanged()
                drawings.keep(Set(selection.catalog.map(\.documentID)).subtracting([document]))
                let empty = LiveInk(strokes: [])
                // The first frame may still be in flight when the Mac observes the transition.
                if pendingBaseline != nil { pendingBaseline = empty }
                restoreDrawing(empty, document: document)
                surface.canvas.discardNativeUndoHistory()
                link?.sendControl(try LiveDisplayControl.inkResetApplied(epoch: epoch, requestID: id).encode())
                report?.save(immediately: true)
            case .suspended:
                let previous = selection.active
                selection.suspend()
                fenceDisplay(previous)
                statusView.text = "Choose a shared display"
            case .awaitSelection(let epoch):
                let previous = selection.active
                selection.awaitSelection(epoch: epoch)
                fenceDisplay(previous)
                statusView.text = "Choose a shared display"
            case .acknowledge, .select, .inkResetApplied: throw ProbeFailure("Unexpected Mac display request.")
            }
            updateControls()
        } else if let control = LiveVideoControl.read(bytes, epoch: activeDisplayEpoch), control.kind == .state {
            playback.accept(control.mode)
            if !displayReady, playback.wantsFrozen, control.mode == .live {
                // Older freeze-capable Macs ignore the acknowledgement's optional preference.
                let hold = LiveVideoControl(kind: .request, epoch: control.epoch, mode: .frozen)
                link?.sendControl(try JSONEncoder().encode(hold))
            }
            if playback.phase == .frozen, !displayReady, pendingBaseline != nil {
                surface.showFrozenDrawing()
                activateDrawingSurface()
                report?.record.phase = "frozen"
            }
            if playback.phase == .waitingForFreshFrame { surface.video?.resume() }
            if displayReady { statusView.text = liveStatus }
            updateControls()
            report?.save(immediately: true)
        } else if let policy = LiveRouteHandoff.policy(in: bytes) {
            if report?.record.runID == policy.run.uuidString { pairing.setAutomatic(policy.automatic, run: policy.run) }
        } else if LiveRouteHandoff.isProposal(bytes) {
            if let offer = try? LiveRouteHandoff.decodeProposal(bytes) { stageRoute(offer.invitation, proposal: offer.id) }
        } else {
            if let command = LiveStudioCommand.read(bytes, epoch: activeDisplayEpoch),
               studio?.receiveMacInk(command) == true { return }
            try onAdditionalControl?(bytes)
        }
    }

    private func fenceDisplay(_ previous: LiveDisplayDescriptor?) {
        studio?.touchView.cancelContact()
        if displayReady, let previous {
            drawings.remember(previous.documentID, input: input, size: surface.canvas.bounds.size)
        }
        displayReady = false
        playback.fenceDisplay()
        report?.record.videoMode = nil
        pendingBaseline = nil
        lastSignature = nil
        releaseVideo()
        surface.canvas.drawingGestureRecognizer.isEnabled = false
        input.reset()
        surface.reset()
        onVectorRestore?([])
        surface.canvas.drawingGestureRecognizer.isEnabled = true
    }

    private func resetDisplayConnection() {
        let previous = selection.active
        selection = LivePadDisplaySelection()
        fenceDisplay(previous)
    }

    private func recoverTransport() {
        routeCandidate.cancel()
        guard UIApplication.shared.isProtectedDataAvailable, authorization?.ticket != nil,
              let deadline = authorization?.pause(), authorization?.hasExpired() == false else {
            finish(state: "stopped", message: "Mac disconnected", reason: "disconnected")
            return
        }
        resetDisplayConnection()
        armExpiry(deadline)
        report?.record.authenticated = false
        report?.record.state = "resuming"
        report?.save(immediately: true)
        statusView.text = "Reconnecting to Mac…"
        updateControls()
        sessionID = nil
        link = nil
        pairing.refreshDiscovery()
        resumeIfReady()
    }
}
