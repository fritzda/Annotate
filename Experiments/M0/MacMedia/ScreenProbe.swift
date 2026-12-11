import AppKit
import ApplicationServices
import CoreBluetooth
@preconcurrency import ScreenCaptureKit

private let cardSize = CGSize(width: 320, height: 180)
private let cardTitle = "M0 synthetic color card"

private struct Refused: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

@MainActor
private func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
}

@MainActor
private func selectScreen(forCapture: Bool) throws -> NSScreen {
    let screens = NSScreen.screens
    let menu = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 260, height: 28), pullsDown: false)
    menu.addItem(withTitle: "Choose a display")
    for (index, screen) in screens.enumerated() { menu.addItem(withTitle: "\(index + 1). \(screen.localizedName)") }
    let alert = NSAlert()
    alert.messageText = forCapture ? "Check the card on a dedicated test display?" : "Show the synthetic color card"
    alert.informativeText = forCapture
        ? "Choose the display containing only synthetic test content. The probe compares two small samples inside the card. Keep the card open until the check finishes."
        : "Choose the display prepared for the fixture. Close the card window when the check is finished."
    alert.accessoryView = menu
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: forCapture ? "Check this display" : "Show card")
    NSApplication.shared.activate()
    guard alert.runModal() == .alertSecondButtonReturn, menu.indexOfSelectedItem > 0 else {
        throw Refused("no local display selection")
    }
    return screens[menu.indexOfSelectedItem - 1]
}

private final class CardView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let colors: [NSColor] = [.red, .green, .blue, .yellow]
        for i in colors.indices {
            let rect = CGRect(x: CGFloat(i % 2) * bounds.midX, y: CGFloat(i / 2) * bounds.midY,
                              width: bounds.midX, height: bounds.midY)
            colors[i].setFill()
            rect.fill()
        }
        NSColor.white.setFill()
        CGRect(x: bounds.midX - 24, y: bounds.midY - 24, width: 48, height: 48).fill()
    }
}

private final class CardDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
private final class PermissionWindow: NSObject, NSApplicationDelegate {
    private let status = NSTextField(wrappingLabelWithString: "")
    private let requestButton = NSButton(title: "Request Screen Recording", target: nil, action: nil)
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 510, height: 210),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Annotate Screen Probe"
        window.isReleasedWhenClosed = false
        let purpose = NSTextField(wrappingLabelWithString:
            "The display test uses Screen Recording to compare colors in a test card. Opening this window only checks permission.")
        let check = NSButton(title: "Check Again", target: self, action: #selector(refresh))
        let reveal = NSButton(title: "Show in Finder", target: self, action: #selector(revealApp))
        requestButton.target = self
        requestButton.action = #selector(requestPermission)
        let buttons = NSStackView(views: [requestButton, check, reveal])
        buttons.spacing = 8
        let content = NSStackView(views: [purpose, status, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        content.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = content
        purpose.preferredMaxLayoutWidth = 470
        status.preferredMaxLayoutWidth = 470
        let appMenu = NSMenu()
        let quit = appMenu.addItem(withTitle: "Quit Annotate Screen Probe", action: #selector(NSApplication.terminate(_:)),
                                   keyEquivalent: "q")
        quit.target = NSApp
        let menu = NSMenu()
        let appMenuItem = NSMenuItem()
        appMenuItem.submenu = appMenu
        menu.addItem(appMenuItem)
        NSApp.mainMenu = menu
        refresh()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func refresh() {
        let granted = CGPreflightScreenCaptureAccess()
        requestButton.isEnabled = !granted
        status.stringValue = granted ? "Screen Recording is allowed."
            : "Screen Recording is off for this process. After enabling it in System Settings, quit and reopen this app."
    }

    @objc private func requestPermission() {
        let granted = CGRequestScreenCaptureAccess()
        print("screen_recording_request_returned=\(granted) capture_started=false")
        refresh()
    }

    @objc private func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func applicationDidBecomeActive(_ notification: Notification) { refresh() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
private func showCard(onOnlyDisplay: Bool, selectedDisplayID: CGDirectDisplayID?) throws {
    let screen: NSScreen
    if let selectedDisplayID {
        guard let selected = NSScreen.screens.first(where: { displayID($0) == selectedDisplayID }) else {
            throw Refused("previously selected display is no longer available")
        }
        screen = selected
    } else if onOnlyDisplay {
        guard NSScreen.screens.count == 1, let only = NSScreen.screens.first else {
            throw Refused("open Card normally to select among multiple displays")
        }
        screen = only
    } else {
        screen = try selectScreen(forCapture: false)
    }
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: cardSize), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
    window.title = cardTitle
    window.contentView = CardView(frame: CGRect(origin: .zero, size: cardSize))
    // Place only the synthetic tile above ordinary always-on-top annotation windows.
    window.level = .statusBar
    window.isMovable = false
    window.isReleasedWhenClosed = false
    window.hasShadow = false
    window.setFrameOrigin(NSPoint(x: floor(screen.frame.midX - window.frame.width / 2),
                                  y: floor(screen.frame.midY - window.frame.height / 2)))
    let delegate = CardDelegate()
    NSApp.delegate = delegate
    window.makeKeyAndOrderFront(nil)
    withExtendedLifetime((window, delegate)) { NSApp.run() }
}

// Recheck WindowServer metadata on both sides of each screenshot. Only the known
// marker may cover the card. The operator also selects a synthetic-only test display.
private func checkScope(card: SCWindow, display: SCDisplay, crop: CGRect, markerID: CGWindowID) throws {
    guard CGPreflightScreenCaptureAccess(), CGDisplayIsActive(display.displayID) != 0,
          CGDisplayIsInMirrorSet(display.displayID) == 0, CGDisplayBounds(display.displayID) == display.frame,
          display.frame.contains(crop), card.frame.contains(crop),
          let found = CGWindowListCopyWindowInfo(.optionIncludingWindow, card.windowID) as? [[String: Any]],
          found.count == 1, found[0][kCGWindowIsOnscreen as String] as? Bool == true,
          (found[0][kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == card.owningApplication?.processID,
          (found[0][kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 1,
          let bounds = found[0][kCGWindowBounds as String] as? NSDictionary,
          CGRect(dictionaryRepresentation: bounds) == card.frame,
          let above = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, card.windowID) as? [[String: Any]] else {
        throw Refused("capture grant, card or display changed")
    }
    var markerCoversCenter = false
    for window in above {
        guard let geometry = window[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: geometry),
              let number = window[kCGWindowNumber as String] as? NSNumber else {
            throw Refused("ambiguous covering window")
        }
        if rect.intersects(crop) {
            let opacity = (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue
            if opacity == 0 { continue }
            let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            guard number.uint32Value == markerID, owner == getpid() else {
                let kind = owner == getpid() ? "probe" : owner == card.owningApplication?.processID ? "card" : "other"
                let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
                throw Refused("fixture is covered (owner=\(kind), layer=\(layer), covers_crop=\(rect.contains(crop)))")
            }
            markerCoversCenter = rect.contains(CGPoint(x: crop.midX, y: crop.midY))
        }
    }
    guard markerCoversCenter else { throw Refused("host marker moved or disappeared") }
}

private func matches(_ image: CVPixelBuffer, markerVisible: Bool) -> Bool {
    guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
          CVPixelBufferGetWidth(image) == 320, CVPixelBufferGetHeight(image) == 180,
          CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return false }
    // Pixel rows and components are top first, BGRA.
    let expected = [(80, 45, [0, 0, 255]), (240, 45, [0, 255, 0]),
                    (80, 135, [255, 0, 0]), (240, 135, [0, 255, 255]),
                    (160, 90, markerVisible ? [255, 0, 255] : [255, 255, 255])]
    return expected.allSatisfy { x, y, color in
        let offset = y * CVPixelBufferGetBytesPerRow(image) + x * 4
        return color.indices.allSatisfy { abs(Int(base[offset + $0]) - color[$0]) <= 40 }
    }
}

@MainActor
private func checkCapture(useCardDisplay: Bool, locateOnly: Bool = false) async throws {
    guard CGPreflightScreenCaptureAccess() else { throw Refused("standard Screen Recording permission unavailable") }
    NSApplication.shared.setActivationPolicy(.accessory)
    let requestedScreen = useCardDisplay ? nil : try selectScreen(forCapture: true)
    guard let ownID = Bundle.main.bundleIdentifier else { throw Refused("missing probe bundle identifier") }
    guard let helperID = Bundle.main.object(forInfoDictionaryKey: "M0CardBundleIdentifier") as? String
    else { throw Refused("missing signed companion identifier") }
    let helperURL = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Card.app", isDirectory: true)
    let helpers = NSRunningApplication.runningApplications(withBundleIdentifier: helperID).filter {
        $0.bundleURL?.standardizedFileURL.path == helperURL.standardizedFileURL.path
    }
    guard helpers.count == 1 else { throw Refused("open the matching Card app on the test display") }
    guard CGPreflightScreenCaptureAccess() else { throw Refused("Screen Recording permission changed") }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let cards = content.windows.filter {
        $0.owningApplication?.processID == helpers[0].processIdentifier && $0.owningApplication?.bundleIdentifier == helperID
            && $0.isOnScreen && $0.title == cardTitle
    }
    guard cards.count == 1, let card = cards.first else { throw Refused("expected exactly one visible companion card window") }
    let displays = content.displays.filter { $0.frame.contains(card.frame) }
    guard displays.count == 1, let display = displays.first,
          let screen = NSScreen.screens.first(where: { displayID($0) == display.displayID })
    else { throw Refused("card does not belong to exactly one active display") }
    let id = display.displayID
    if let requestedScreen, displayID(requestedScreen) != id { throw Refused("selected display does not contain the card") }
    if locateOnly {
        print("fixture_display_id=\(id)")
        return
    }
    guard display.frame.contains(card.frame), card.frame.width == cardSize.width,
          card.frame.height >= cardSize.height, card.frame.height <= cardSize.height + 64 else {
        throw Refused("card must fit on the selected display")
    }
    // SCWindow and SCDisplay use global top-left coordinates. The titled card's
    // content sits against its bottom edge. Leave a margin inside all four edges.
    let crop = CGRect(x: card.frame.minX, y: card.frame.maxY - cardSize.height,
                      width: cardSize.width, height: cardSize.height).insetBy(dx: 8, dy: 8)
    // Keep the capture process shareable while constructing the filter. The marker
    // itself is created afterwards so the comparison also tests a newly opened window.
    let anchor = NSWindow(contentRect: CGRect(x: screen.visibleFrame.minX + 8, y: screen.visibleFrame.minY + 8,
                                              width: 18, height: 18), styleMask: .borderless, backing: .buffered, defer: false)
    anchor.backgroundColor = .gray
    anchor.isOpaque = true
    anchor.hasShadow = false
    anchor.level = .floating
    anchor.orderFrontRegardless()
    defer { anchor.orderOut(nil) }
    let hostDeadline = ContinuousClock.now + .seconds(3)
    var host: [SCRunningApplication] = []
    repeat {
        let current = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        host = current.applications.filter { $0.bundleIdentifier == ownID }
        if host.contains(where: { $0.processID == getpid() }) { break }
        try await Task.sleep(for: .milliseconds(30))
    } while ContinuousClock.now < hostDeadline
    guard host.contains(where: { $0.processID == getpid() }) else { throw Refused("capture process has no shareable fixture window") }
    let exclusion = SCContentFilter(display: display, excludingApplications: host, exceptingWindows: [])
    if #available(macOS 14.2, *) { exclusion.includeMenuBar = false }
    if #available(macOS 15.2, *) {
        guard exclusion.includedDisplays.map(\.displayID) == [id] else { throw Refused("unproven filter source") }
    }
    guard exclusion.style == .display else { throw Refused("unexpected filter style") }

    // Create the host's marker after building the exclusion filter.
    let center = CGPoint(x: screen.frame.minX + crop.midX - display.frame.minX,
                         y: screen.frame.maxY - (crop.midY - display.frame.minY))
    let marker = NSWindow(contentRect: CGRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32),
                          styleMask: .borderless, backing: .buffered, defer: false)
    marker.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    marker.backgroundColor = .magenta
    marker.isOpaque = true
    marker.hasShadow = false
    marker.orderFrontRegardless()
    defer { marker.orderOut(nil) }
    let markerID = CGWindowID(marker.windowNumber)
    let deadline = ContinuousClock.now + .seconds(2)
    var visibleMarker: SCWindow?
    repeat {
        guard CGPreflightScreenCaptureAccess() else { throw Refused("Screen Recording permission changed") }
        let fresh = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        visibleMarker = fresh.windows.first { $0.windowID == markerID && $0.owningApplication?.processID == getpid() }
        if visibleMarker == nil { try await Task.sleep(for: .milliseconds(30)) }
    } while visibleMarker == nil && ContinuousClock.now < deadline
    guard let markerWindow = visibleMarker else { throw Refused("host marker unavailable") }

    let configuration = SCStreamConfiguration()
    configuration.width = 320
    configuration.height = 180
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.colorSpaceName = CGColorSpace.sRGB
    configuration.showsCursor = false
    configuration.capturesAudio = false
    configuration.sourceRect = crop.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
    let control = SCContentFilter(display: display, including: [card, markerWindow])
    for (filter, markerVisible) in [(control, true), (exclusion, false)] {
        try checkScope(card: card, display: display, crop: crop, markerID: markerID)
        let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration)
        try checkScope(card: card, display: display, crop: crop, markerID: markerID)
        guard let pixels = sample.imageBuffer, matches(pixels, markerVisible: markerVisible) else {
            throw Refused(markerVisible ? "positive control pixels differ" : "exclusion pixels differ")
        }
    }
    print("fixture_corners=matched positive_marker=present excluded_marker=absent")
}

@main
@MainActor
private enum ScreenProbe {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if Bundle.main.object(forInfoDictionaryKey: "M0Role") as? String == "Card" {
                var selectedDisplayID: CGDirectDisplayID?
                if arguments.count == 2, arguments[0] == "--show-on-display", let id = UInt32(arguments[1]) {
                    selectedDisplayID = id
                } else if !arguments.isEmpty && arguments != ["--show-on-only-display"] {
                    throw Refused("unknown card mode")
                }
                NSApplication.shared.setActivationPolicy(.accessory)
                try showCard(onOnlyDisplay: arguments == ["--show-on-only-display"], selectedDisplayID: selectedDisplayID)
            } else if arguments.isEmpty {
                let application = NSApplication.shared
                application.setActivationPolicy(.regular)
                let delegate = PermissionWindow()
                application.delegate = delegate
                withExtendedLifetime(delegate) { application.run() }
            } else if arguments == ["--request-screen-permission"] {
                NSApplication.shared.setActivationPolicy(.accessory)
                let granted = CGRequestScreenCaptureAccess()
                print("screen_recording_request_returned=\(granted) capture_started=false")
            } else if arguments == ["--capture-fixture"] || arguments == ["--capture-visible-card"] {
                try await checkCapture(useCardDisplay: arguments == ["--capture-visible-card"])
            } else if arguments == ["--locate-visible-card"] {
                try await checkCapture(useCardDisplay: true, locateOnly: true)
            } else {
                guard arguments == ["--preflight"] else { throw Refused("unknown mode") }
                let bluetooth = switch CBManager.authorization {
                case .notDetermined: "not_determined"
                case .denied: "denied"
                case .restricted: "restricted"
                case .allowedAlways: "allowed"
                @unknown default: "unknown"
                }
                print("screen_recording_preflight=\(CGPreflightScreenCaptureAccess())")
                print("accessibility_trusted=\(AXIsProcessTrusted()) post_event_preflight=\(CGPreflightPostEventAccess())")
                print("bluetooth_authorization=\(bluetooth) capture_started=false")
            }
        } catch {
            let failure = error as NSError
            print("STOP \((error as? Refused)?.reason ?? "\(failure.domain) (\(failure.code))")")
            exit(EXIT_FAILURE)
        }
    }
}
