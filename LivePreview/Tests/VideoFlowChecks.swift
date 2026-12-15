import CoreMedia
import CoreVideo
import Foundation
import os

/// Feed the actual capture output synthetic frames and explicitly hold the network write.
@main
private enum VideoFlowChecks {
    typealias Delivery = (bytes: Data, drained: @Sendable () -> Void)

    static func main() async throws {
        let ready = DispatchSemaphore(value: 0)
        let deliveries = OSAllocatedUnfairLock(initialState: [Delivery]())
        let output = CaptureOutput(checkGrant: { nil }, width: 320, height: 180, bluetooth: false,
            onFrame: { bytes, drained in
                deliveries.withLock { $0.append((bytes, drained)) }
                ready.signal()
            }, onPhase: nil, onFailure: { message in fatalError(message) })
        func take() throws -> Delivery {
            guard ready.wait(timeout: .now() + 5) == .success else { throw CaptureFailure("Picture timed out.") }
            return deliveries.withLock { $0.removeFirst() }
        }

        let first = try frame(luma: 35, index: 0)
        let last = try frame(luma: 225, index: 100)
        output.queue.sync { output.offer(first) }
        let written = try take()
        for index in 1..<100 {
            let next = try frame(luma: UInt8(40 + index), index: index)
            output.queue.sync { output.offer(next) }
        }
        output.queue.sync { output.offer(last) }
        try await Task.sleep(for: .milliseconds(100))
        guard deliveries.withLock({ $0.isEmpty }) else {
            throw CaptureFailure("Video was encoded while the preceding send was waiting.")
        }
        written.drained()
        let newest = try take()
        let decoder = LiveVideoDecoder()
        let decodedFirst = try await decoder.decode(written.bytes)
        let decodedLast = try await decoder.decode(newest.bytes)
        guard decodedFirst.signature == nil, decodedLast.signature == nil,
              try centerBlue(decodedFirst) < 40, try centerBlue(decodedLast) > 225 else {
            throw CaptureFailure("Backpressure did not select the newest raw frame.")
        }

        output.revoke()
        newest.drained()
        output.queue.sync { output.offer(first) }
        await output.finish()
        guard deliveries.withLock({ $0.isEmpty }) else { throw CaptureFailure("A revoked producer emitted video.") }
        await decoder.close()
        try await checkGrantWithdrawal()
        print("PASS 101 distinct synthetic inputs, two independently decoded pictures, newest at release, no output after revoke")
    }

    @MainActor private static func checkGrantWithdrawal() async throws {
        let failure = OSAllocatedUnfairLock(initialState: Optional<String>.none)
        var received: String?
        let watch = try LiveDisplayCapture.watchGrant({ failure.withLock { $0 } }) { received = $0 }
        failure.withLock { $0 = "Synthetic grant withdrawn" }
        let deadline = ContinuousClock.now + .seconds(3)
        while received == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        watch.cancel()
        guard received == "Synthetic grant withdrawn" else { throw CaptureFailure("Frozen grant withdrawal was missed.") }
        print("PASS frozen grant withdrawal detected with no capture stream")
    }

    private static func frame(luma: UInt8, index: Int) throws -> CaptureFrame {
        var image: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attrs, &image) == kCVReturnSuccess, let image,
              CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess else { throw CaptureFailure("Sample allocation failed.") }
        for plane in 0..<2 {
            let length = CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane)
            memset(CVPixelBufferGetBaseAddressOfPlane(image, plane), plane == 0 ? Int32(luma) : 128, length)
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        return CaptureFrame(image: image, time: CMTime(value: Int64(index), timescale: 24))
    }

    private static func centerBlue(_ frame: LiveVideoFrame) throws -> UInt8 {
        guard CVPixelBufferLockBaseAddress(frame.pixels, .readOnly) == kCVReturnSuccess else { throw CaptureFailure("Pixel read failed.") }
        defer { CVPixelBufferUnlockBaseAddress(frame.pixels, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(frame.pixels)!.assumingMemoryBound(to: UInt8.self)
        return base[frame.height / 2 * CVPixelBufferGetBytesPerRow(frame.pixels) + frame.width / 2 * 4]
    }
}
