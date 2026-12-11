import PencilKit
import UIKit

final class ProbeViewController: UIViewController, PKCanvasViewDelegate, PKToolPickerObserver, UIGestureRecognizerDelegate {
    private let surface = CalibrationSurface()
    private let status = UILabel()
    private let backdrop = UIButton(type: .system)
    private var contact = "no contact"
    private let palette = makePalette()
    private lazy var observation = ObservationFile(pickerBranch: palette.branch)
    private var launchMovie = ProcessInfo.processInfo.arguments.contains("-M0ObserveMovie")

    private static func makePalette() -> (picker: PKToolPicker, name: String, branch: String) {
        if #available(iOS 18.0, *) {
            if ProcessInfo.processInfo.arguments.contains("-M0LegacyPicker") {
                return (PKToolPicker(), "Default picker (forced)", "forcedDefault")
            }
            let picker = PKToolPicker(toolItems: [
                PKToolPickerInkingItem(type: .pen, color: .black),
                PKToolPickerInkingItem(type: .marker, color: .systemIndigo),
                PKToolPickerEraserItem(type: .vector)
            ])
            return (picker, "Custom picker (18+)", "custom18")
        }
        return (PKToolPicker(), "Default picker (17)", "default17")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        view.backgroundColor = .secondarySystemBackground

        status.font = .preferredFont(forTextStyle: .subheadline)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 0
        status.accessibilityIdentifier = "probeStatus"
        let show = UIButton(type: .system)
        show.setTitle("Show tools", for: .normal)
        show.setContentCompressionResistancePriority(.required, for: .horizontal)
        show.addTarget(self, action: #selector(showTools), for: .touchUpInside)
        backdrop.setTitle("Show movie", for: .normal)
        backdrop.setContentCompressionResistancePriority(.required, for: .horizontal)
        backdrop.addTarget(self, action: #selector(toggleBackdrop(_:)), for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [status, backdrop, show])
        header.alignment = .center
        header.spacing = 12
        for item in [header, surface] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            header.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            surface.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            surface.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            surface.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            surface.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12)
        ])

        surface.canvas.delegate = self
        let contacts = UIGestureRecognizer(target: nil, action: nil)
        contacts.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        contacts.cancelsTouchesInView = false
        contacts.delaysTouchesBegan = false
        contacts.delaysTouchesEnded = false
        contacts.requiresExclusiveTouchType = false
        contacts.delegate = self
        surface.canvas.addGestureRecognizer(contacts)
        surface.movie.onStateChange = { [weak self] in self?.updateStatus() }
        palette.picker.showsDrawingPolicyControls = false
        palette.picker.colorUserInterfaceStyle = .light
        palette.picker.stateAutosaveName = nil
        palette.picker.addObserver(surface.canvas)
        palette.picker.addObserver(self)
        updateStatus()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if launchMovie {
            launchMovie = false
            toggleBackdrop(backdrop)
        } else {
            showTools()
        }
    }

    @objc func showTools() {
        guard isViewLoaded, surface.canvas.window != nil else { return }
        palette.picker.setVisible(true, forFirstResponder: surface.canvas)
        surface.canvas.becomeFirstResponder()
        updateStatus()
    }

    @objc private func toggleBackdrop(_ button: UIButton) {
        surface.movie.toggle()
        button.setTitle(surface.movie.isHidden ? "Show movie" : "Show card", for: .normal)
        showTools()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let kind: CanvasInput
        switch touch.type {
        case .direct: kind = .finger
        case .pencil: kind = .pencil
        default: return false
        }
        let canvas = surface.canvas
        let point = CalibrationGeometry.normalized(touch.location(in: canvas), in: canvas.bounds)
        // Capture the value while UIKit offers the contact. PencilKit handles the gesture.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            contact = "\(kind.rawValue.capitalized) down"
            if let point {
                contact += String(format: " (%.2f, %.2f)", point.x, point.y)
            }
            updateStatus(input: kind)
        }
        return false
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        updateStatus()
    }

    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) {
        updateStatus()
    }

    func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        updateStatus()
    }

    @available(iOS 18.0, *)
    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        updateStatus()
    }

    private func updateStatus(input: CanvasInput? = nil) {
        let picker = palette.picker
        let selected: String
        if #available(iOS 18.0, *) {
            let item = picker.selectedToolItem
            if let ink = item as? PKToolPickerInkingItem {
                selected = ink.inkingTool.inkType.rawValue
            } else if item is PKToolPickerEraserItem {
                selected = "eraser"
            } else {
                selected = item.identifier.components(separatedBy: ".").last ?? item.identifier
            }
        } else {
            let tool = picker.selectedTool
            if let ink = tool as? PKInkingTool {
                selected = ink.inkType.rawValue
            } else {
                selected = tool is PKEraserTool ? "eraser" : "selection"
            }
        }
        let visibility = picker.isVisible ? "visible" : "hidden"
        let count = surface.canvas.drawing.strokes.count
        let source = surface.movie.status ?? "Card"
        let saved = observation?.record(pickerVisible: picker.isVisible, movieReady: surface.movie.isFrameReady,
                                        input: input, strokeCount: count)
        let failure = saved == false ? " · Observation write failed" : ""
        status.text = "\(palette.name) · \(visibility) · \(selected)\n\(contact) · \(count) stroke\(count == 1 ? "" : "s") · \(source)\(failure)"
    }
}
