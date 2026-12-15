import AppKit
import ColorSync
import CoreMedia
import CoreVideo
import os
@preconcurrency import ScreenCaptureKit

private struct CaptureScope: Sendable {
    static let annotateID = "com.epilande.Annotate"
    let ownID: String
    let id: CGDirectDisplayID
    let bounds: CGRect
    let displayUUID: String
    let modeID: Int32
    let rotation: Double
    let excludedPIDs: Set<pid_t>
    let annotatePIDs: Set<pid_t>

    static func running(_ bundleID: String) -> Set<pid_t> {
        Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
    }

    static func uuid(_ id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    func failure() -> String? {
        guard CGPreflightScreenCaptureAccess() else { return "Screen Recording permission was withdrawn." }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "The Mac session is locked or inactive."
        }
        guard CGDisplayIsActive(id) != 0, CGDisplayIsOnline(id) != 0, CGDisplayIsAsleep(id) == 0,
              CGDisplayIsInMirrorSet(id) == 0, CGDisplayBounds(id) == bounds, CGDisplayRotation(id) == rotation,
              CGDisplayCopyDisplayMode(id)?.ioDisplayModeID == modeID, Self.uuid(id) == displayUUID else {
            return "The selected display changed. Select its current configuration to start again."
        }
        let currentHost = Self.running(ownID)
        let currentAnnotate = ownID == Self.annotateID ? [] : Self.running(Self.annotateID)
        guard currentHost.union(currentAnnotate).isSubset(of: excludedPIDs) else {
            return "A new annotation app opened. Restart preview to exclude its windows."
        }
        if !annotatePIDs.isEmpty {
            // Excluding another Annotate process's opaque board or redaction could expose
            // the desktop underneath it. Its document state is unavailable to this host.
            guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]] else { return "Could not verify visible Annotate windows." }
            for window in windows {
                guard let pid = window[kCGWindowOwnerPID as String] as? NSNumber,
                      annotatePIDs.contains(pid.int32Value) else { continue }
                if (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 { continue }
                guard let value = window[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: value) else {
                    return "Could not locate a visible Annotate window."
                }
                if rect.intersects(bounds) { return "Close the separate Annotate overlay on this display to preview it." }
            }
        }
        return nil
    }
}

enum LiveCapturePhase: String, Sendable {
    case contentIdentified, streamStarted, firstUsableSample, frameEncoded
}

@MainActor
final class LiveDisplayCapture {
    private var ticket: UUID?
    private var active: (stream: SCStream, output: CaptureOutput)?
    private var scope: CaptureScope?

    func start(displayID: CGDirectDisplayID, bluetooth: Bool = false, onFrame: @escaping CaptureDelivery,
               onFailure: @escaping @Sendable (String) -> Void,
               onPhase: (@Sendable (LiveCapturePhase) -> Void)? = nil) async throws {
        guard ticket == nil, active == nil else { throw CaptureFailure("A display preview is already starting or running.") }
        let request = UUID()
        ticket = request
        do {
            guard CGPreflightScreenCaptureAccess() else { throw CaptureFailure("Allow Screen Recording for this app.") }
            guard let ownID = Bundle.main.bundleIdentifier else { throw CaptureFailure("Missing capture app identity.") }
            let content = try await shareableContent(ownID: ownID, request: request)
            try ensureCurrent(request)
            let displays = content.displays.filter { $0.displayID == displayID }
            guard displays.count == 1, let display = displays.first, let uuid = CaptureScope.uuid(displayID),
                  let mode = CGDisplayCopyDisplayMode(displayID),
                  NSScreen.screens.contains(where: {
                      let number = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                      return number?.uint32Value == displayID && $0.frame.size == display.frame.size
                  }) else { throw CaptureFailure("The selected display is unavailable.") }
            let excluded = content.applications.filter {
                $0.bundleIdentifier == ownID || $0.bundleIdentifier == CaptureScope.annotateID
            }
            let scope = CaptureScope(
                ownID: ownID, id: displayID, bounds: display.frame, displayUUID: uuid, modeID: mode.ioDisplayModeID,
                rotation: CGDisplayRotation(displayID), excludedPIDs: Set(excluded.map(\.processID)),
                annotatePIDs: Set(excluded.filter { $0.bundleIdentifier != ownID }.map(\.processID))
            )
            if let reason = scope.failure() { throw CaptureFailure(reason) }
            self.scope = scope
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            if #available(macOS 15.2, *), filter.includedDisplays.map(\.displayID) != [displayID] {
                throw CaptureFailure("ScreenCaptureKit selected a different display.")
            }
            guard filter.style == .display, filter.contentRect.size == scope.bounds.size,
                  filter.pointPixelScale > 0, scope.bounds.width > 0, scope.bounds.height > 0 else {
                throw CaptureFailure("The capture filter does not match the selected display geometry.")
            }
            let longestEdge: CGFloat = bluetooth ? 1024 : 1440
            let scale = min(CGFloat(filter.pointPixelScale), longestEdge / max(scope.bounds.width, scope.bounds.height))
            let width = max(2, Int((scope.bounds.width * scale / 2).rounded()) * 2)
            let height = max(2, Int((scope.bounds.height * scale / 2).rounded()) * 2)
            let configuration = SCStreamConfiguration()
            configuration.width = width
            configuration.height = height
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: bluetooth ? 6 : 24)
            configuration.queueDepth = 3
            configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            configuration.colorSpaceName = CGColorSpace.itur_709
            configuration.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
            configuration.showsCursor = true
            configuration.capturesAudio = false
            let output = CaptureOutput(checkGrant: { scope.failure() }, width: width, height: height, bluetooth: bluetooth,
                                       onFrame: onFrame, onPhase: onPhase) { [weak self] reason in
                Task { @MainActor in
                    guard let self, self.ticket == request else { return }
                    onFailure(reason)
                    await self.stop()
                }
            }
            output.contentIdentified()
            let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            active = (stream, output)
            try await stream.startCapture()
            // A local Stop may have arrived while ScreenCaptureKit was starting.
            guard ticket == request else {
                try? await stream.stopCapture()
                throw CancellationError()
            }
            try ensureCurrent(request)
            output.watchSource()
        } catch {
            if ticket == request { await stop() }
            throw error
        }
    }

    /// Fence callbacks and new encoder work immediately, including a pending content lookup.
    func revoke() {
        ticket = nil
        active?.output.revoke()
    }

    func stop() async {
        revoke()
        guard let active else { return }
        self.active = nil
        try? await active.stream.stopCapture()
        await active.output.finish()
    }

    /// Only the original grant's checks survive a freeze. No stream, surface or codec is needed.
    func watchFrozenGrant(onFailure: @escaping @MainActor @Sendable (String) -> Void) throws -> Task<Void, Never> {
        guard let scope else { throw CaptureFailure("The capture grant is no longer available.") }
        return try Self.watchGrant({ scope.failure() }, onFailure: onFailure)
    }

    static func watchGrant(_ check: @escaping @Sendable () -> String?,
                           onFailure: @escaping @MainActor @Sendable (String) -> Void) throws -> Task<Void, Never> {
        if let reason = check() { throw CaptureFailure(reason) }
        return Task.detached(priority: .utility) {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                if let reason = check() {
                    await MainActor.run { if !Task.isCancelled { onFailure(reason) } }
                    return
                }
            }
        }
    }

    private func ensureCurrent(_ request: UUID) throws {
        try Task.checkCancellation()
        guard ticket == request else { throw CancellationError() }
    }

    private func shareableContent(ownID: String, request: UUID) async throws -> SCShareableContent {
        // WindowServer can take a moment to register the visible host panel at launch.
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            try ensureCurrent(request)
            guard CGPreflightScreenCaptureAccess() else { throw CaptureFailure("Screen Recording permission was withdrawn.") }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if content.applications.contains(where: { $0.bundleIdentifier == ownID && $0.processID == getpid() }) {
                return content
            }
            try await Task.sleep(for: .milliseconds(60))
        } while ContinuousClock.now < deadline
        throw CaptureFailure("ScreenCaptureKit could not identify the host window for exclusion.")
    }
}

private extension CaptureFrame {
    init?(validating sample: CMSampleBuffer, width: Int, height: Int) throws {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { throw CaptureFailure("Screen frame status is unavailable.") }
        switch status {
        case .idle:
            return nil
        case .blank, .suspended, .stopped:
            throw CaptureFailure("The selected screen became blank, suspended or stopped.")
        case .started, .complete:
            break
        @unknown default:
            throw CaptureFailure("The selected screen reported an unknown frame status.")
        }
        guard let image = sample.imageBuffer, sample.isValid, CMSampleBufferDataIsReady(sample) else {
            if status == .started { return nil } // A start marker may only have status metadata.
            throw CaptureFailure("The selected screen did not provide a complete image.")
        }
        guard CVPixelBufferGetWidth(image) == width, CVPixelBufferGetHeight(image) == height,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              sample.presentationTimeStamp.isNumeric else { throw CaptureFailure("Captured frame geometry or format changed.") }
        self.init(image: image, time: sample.presentationTimeStamp)
    }
}

typealias CaptureDelivery = @Sendable (Data, @escaping @Sendable () -> Void) -> Void

final class CaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "Annotate.LivePreview.capture", qos: .userInitiated)
    private let codecQueue = DispatchQueue(label: "Annotate.LivePreview.encode", qos: .userInitiated)
    private let enabled = OSAllocatedUnfairLock(initialState: true)
    private let checkGrant: @Sendable () -> String?
    private let width: Int
    private let height: Int
    private let bluetooth: Bool
    private let onFrame: CaptureDelivery
    private let onPhase: (@Sendable (LiveCapturePhase) -> Void)?
    private let onFailure: @Sendable (String) -> Void
    // Only codecQueue uses the encoder. All other mutable fields belong to queue.
    private var encoder: CaptureEncoder?
    private var pending: CaptureFrame?
    private var encoding = false
    private var watchdog: DispatchSourceTimer?
    private var phase: LiveCapturePhase?

    init(checkGrant: @escaping @Sendable () -> String?, width: Int, height: Int, bluetooth: Bool, onFrame: @escaping CaptureDelivery,
         onPhase: (@Sendable (LiveCapturePhase) -> Void)?,
         onFailure: @escaping @Sendable (String) -> Void) {
        self.checkGrant = checkGrant
        self.width = width
        self.height = height
        self.bluetooth = bluetooth
        self.onFrame = onFrame
        self.onPhase = onPhase
        self.onFailure = onFailure
    }

    func contentIdentified() {
        queue.async { self.report(.contentIdentified, after: nil) }
    }

    private func report(_ next: LiveCapturePhase, after previous: LiveCapturePhase?) {
        guard phase == previous else { return }
        phase = next
        onPhase?(next)
    }

    func watchSource() {
        queue.async { [self] in
            guard self.enabled.withLock({ $0 }) else { return }
            report(.streamStarted, after: .contentIdentified)
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(400))
            timer.setEventHandler { [weak self] in _ = self?.canPublish() }
            self.watchdog = timer
            timer.resume()
        }
    }

    func revoke() { enabled.withLock { $0 = false } }

    func finish() async {
        await withCheckedContinuation { done in
            queue.async {
                self.watchdog?.cancel()
                self.watchdog = nil
                self.pending = nil
                self.codecQueue.async {
                    self.encoder = nil
                    done.resume()
                }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail("Screen capture stopped. \(error.localizedDescription)")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, enabled.withLock({ $0 }) else { return }
        do {
            guard let frame = try CaptureFrame(validating: sample, width: width, height: height) else { return }
            // ScreenCaptureKit can deliver the first image before startCapture() resumes.
            report(.streamStarted, after: .contentIdentified)
            report(.firstUsableSample, after: .streamStarted)
            offer(frame)
        } catch {
            fail(error.localizedDescription)
        }
    }

    func offer(_ frame: CaptureFrame) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard enabled.withLock({ $0 }) else { return }
        if encoding { pending = frame } else { submit(frame) }
    }

    private func canPublish() -> Bool {
        guard enabled.withLock({ $0 }) else { return false }
        if let reason = checkGrant() {
            fail(reason)
            return false
        }
        return true
    }

    private func submit(_ frame: CaptureFrame) {
        encoding = true
        codecQueue.async { [self] in
            guard self.enabled.withLock({ $0 }) else { return }
            do {
                let encoder = try self.encoder ?? CaptureEncoder(width: self.width, height: self.height, bluetooth: self.bluetooth)
                self.encoder = encoder
                let bytes = try encoder.encode(frame)
                self.queue.async {
                    guard let bytes else { self.advance(); return }
                    guard self.canPublish() else { return }
                    self.report(.frameEncoded, after: .firstUsableSample)
                    // Keep only the newest raw sample while the network write (or Bluetooth
                    // receipt) is outstanding. A replaced sample never enters VideoToolbox.
                    self.enabled.withLock { active in
                        if active {
                            self.onFrame(bytes) { [weak output = self] in
                                guard let output else { return }
                                output.queue.async { output.advance() }
                            }
                        }
                    }
                }
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    private func advance() {
        encoding = false
        guard enabled.withLock({ $0 }), let next = pending else { return }
        pending = nil
        submit(next)
    }

    private func fail(_ reason: String) {
        let first = enabled.withLock {
            let wasEnabled = $0
            $0 = false
            return wasEnabled
        }
        if first { onFailure(reason) }
    }
}
