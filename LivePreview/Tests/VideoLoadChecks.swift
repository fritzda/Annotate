import CoreMedia
import CoreVideo
import Darwin
import Foundation

/// Run with --measure against either encoder revision to print the same synthetic workload.
@main
private enum VideoLoadChecks {
    static func main() throws {
        let measureOnly = CommandLine.arguments.contains("--measure")
        for bluetooth in [false, true] {
            let width = bluetooth ? 1024 : 1440
            let height = bluetooth ? 666 : 936
            let frames = try (0..<4).map { try picture(width, height, marker: $0 / 2) }
            for moving in [false, true] {
                let encoder = try CaptureEncoder(width: width, height: height, bluetooth: bluetooth)
                let indices = moving ? [0, 2, 1, 3] : [0, 1]
                var emitted = 0
                var bytes = 0
                let cpu = cpuSeconds()
                let clock = ContinuousClock.now
                for index in 0..<120 {
                    let frame = CaptureFrame(image: frames[indices[index % indices.count]],
                                             time: CMTime(value: Int64(index), timescale: bluetooth ? 6 : 24))
                    if let packet = try encoder.encode(frame) {
                        emitted += 1
                        bytes += packet.count
                    }
                }
                let elapsed = clock.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let route = bluetooth ? "radio" : "fast"
                let motion = moving ? "changing" : "stationary"
                print(String(format: "%@ %@ 120 inputs %d outputs %d bytes %.1f ms CPU %.1f ms wall",
                             route, motion, emitted, bytes, (cpuSeconds() - cpu) * 1000, seconds * 1000))
                if !measureOnly, emitted != (moving ? 120 : 1) {
                    throw CaptureFailure("Expected every changed frame and exactly one stationary frame.")
                }
            }
        }
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
             + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    // Two different surfaces contain identical pixels. The only moving part is a small
    // cursor on a synthetic page with horizontal strokes, panel edges and colored regions.
    private static func picture(_ width: Int, _ height: Int, marker: Int) throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attributes, &image) == kCVReturnSuccess, let image,
              CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess else {
            throw CaptureFailure("Could not create synthetic video surface.")
        }
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
                let row = base.advanced(by: y * stride)
                for x in 0..<width {
                    if plane == 1 {
                        row[x] = UInt8(112 + (((x / 86) ^ (y / 48)) & 31))
                    } else if (120 + marker * 50..<136 + marker * 50).contains(x), (99..<119).contains(y) {
                        row[x] = 26
                    } else {
                        row[x] = y % 18 < 3 && x % 119 < 85 ? 62 : (x % 220 < 2 ? 126 : 214)
                    }
                }
            }
        }
        return image
    }
}
