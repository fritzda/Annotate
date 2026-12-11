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
        events.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        events.addObserver(self, selector: #selector(sceneBackground(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        events.addObserver(self, selector: #selector(sceneActive(_:)), name: UIScene.didActivateNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        connectIfInvited()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if sessionID != nil { finish(state: "stopped", message: "Stopped", reason: "viewClosed") }
    }

    @objc private func sceneBackground(_ note: Notification) {
        if let scene = note.object as? UIWindowScene, scene === view.window?.windowScene { background() }
    }

    @objc private func sceneActive(_ note: Notification) {
        if let scene = note.object as? UIWindowScene, scene === view.window?.windowScene { connectIfInvited() }
    }

    @objc private func background() {
        if sessionID != nil { finish(state: "stopped", message: "Stopped", reason: "background") }
    }

    @objc private func changeConnection() {
        if sessionID == nil { connectIfInvited(manual: true) }
        else { finish(state: "stopped", message: "Stopped", reason: "user") }
    }

    private func connectIfInvited(manual: Bool = false) {
        guard sessionID == nil, view.window != nil, UIApplication.shared.applicationState != .background else { return }
        do {
            guard let envelope = try LivePadInvitation.take() else {
                if manual { statusLabel.text = "Waiting for a new Mac invitation" }
                return
            }
            let id = UUID()
            sessionID = id
            report = LivePadStatus(runID: envelope.runID)
            report?.save(immediately: true)
            statusLabel.text = "Connecting to Mac…"
            updateControls()
            let invitation = try ProbeInvitation.parse(envelope.invitation)
            guard let device = MTLCreateSystemDefaultDevice(), let video = LiveVideoView(device: device) else {
                finish(state: "failed", message: "Video display unavailable", reason: "render")
                return
            }
            video.onPresented = { [weak self] width, height, signature in
                self?.presented(id: id, width: width, height: height, signature: signature)
            }
            video.onError = { [weak self] in
                guard let self, sessionID == id else { return }
                finish(state: "failed", message: "Video display unavailable", reason: "render")
            }
            surface.install(video)
            decoder = LiveVideoDecoder()
            let peer = LiveLink.connect(invitation: invitation, onReady: { [weak self] connection in
                guard let self, sessionID == id else { connection.stop(); return }
                challenge = nil
                link = connection
                report?.record.authenticated = true
                report?.record.phase = "waitingForVideo"
                report?.save(immediately: true)
                statusLabel.text = "Waiting for video…"
                connection.onMessage = { [weak self] type, bytes in
                    guard let self, sessionID == id, type == 1 else { return }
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
                finish(state: "failed", message: reason, reason: "connection")
            })
            challenge = peer
            peer.onObservation = { [weak self] observation in
                guard let self, sessionID == id, let report else { return }
                report.record.challenge = observation
                report.save()
            }
            report?.record.challenge = peer.diagnostics
            report?.save(immediately: true)
        } catch {
            if sessionID != nil { finish(state: "failed", message: "Invalid Mac invitation", reason: "invitation") }
            else { statusLabel.text = "Couldn’t read the Mac invitation" }
        }
    }

    private func decodeNext(id: UUID) {
        guard decodeTask == nil, let decoder, let bytes = pendingVideo else { return }
        pendingVideo = nil
        decodeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let frame = try await decoder.decode(bytes)
                guard let self, sessionID == id, !Task.isCancelled else { return }
                report?.record.decodedFrames += 1
                surface.show(frame)
                decodeTask = nil
                decodeNext(id: id)
            } catch {
                guard let self, sessionID == id else { return }
                finish(state: "failed", message: "Couldn’t decode the shared display", reason: "decode")
            }
        }
    }

    private func presented(id: UUID, width: Int, height: Int, signature: UInt64) {
        guard sessionID == id, let report else { return }
        let first = report.record.renderedFrames == 0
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
            showTools()
        }
        report.save(immediately: first)
    }

    private func finish(state: String, message: String, reason: String) {
        sessionID = nil
        link?.onClose = nil
        link?.stop()
        link = nil
        challenge?.cancel()
        challenge = nil
        decodeTask?.cancel()
        decodeTask = nil
        pendingVideo = nil
        if let decoder { Task { await decoder.close() } }
        decoder = nil
        lastSignature = nil
        picker.setVisible(false, forFirstResponder: surface.canvas)
        surface.canvas.resignFirstResponder()
        input.reset()
        surface.reset()
        UIApplication.shared.isIdleTimerDisabled = false
        report?.record.state = state
        report?.record.reason = reason
        report?.save(immediately: true)
        statusLabel.text = message
        updateControls()
    }

    @objc private func showTools() {
        guard surface.canvas.isUserInteractionEnabled else { return }
        picker.setVisible(true, forFirstResponder: surface.canvas)
        surface.canvas.becomeFirstResponder()
    }

    private func updateControls() {
        toolsButton.isEnabled = surface.canvas.isUserInteractionEnabled
        optionsButton.isEnabled = surface.canvas.isUserInteractionEnabled
        connectionButton.setTitle(sessionID == nil ? "Connect" : "Stop", for: .normal)
        connectionButton.tintColor = sessionID == nil ? .systemBlue : .systemRed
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
