import CoreMedia
import CoreVideo
import Foundation

@main
private enum BluetoothPictureChecks {
    static func main() async throws {
        let width = 1024, height = 666
        let encoder = try CaptureEncoder(width: width, height: height, bluetooth: true)
        let decoder = LiveVideoDecoder(measuringPixelChanges: true)
        func picture(_ luminance: UInt8, at index: Int64) throws -> Data? {
            var output: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
            guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    attributes, &output) == kCVReturnSuccess, let output,
                  CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else {
                throw CaptureFailure("Could not create sample pixels.")
            }
            for plane in 0..<2 {
                let value = plane == 0 ? luminance : 128
                let count = CVPixelBufferGetBytesPerRowOfPlane(output, plane) * CVPixelBufferGetHeightOfPlane(output, plane)
                memset(CVPixelBufferGetBaseAddressOfPlane(output, plane), Int32(value), count)
            }
            CVPixelBufferUnlockBaseAddress(output, [])
            return try encoder.encode(CaptureFrame(image: output, time: CMTime(value: index, timescale: 6)))
        }
        guard let bright = try picture(220, at: 0), try picture(220, at: 1) == nil,
              let dark = try picture(32, at: 2), try picture(32, at: 3) == nil,
              let latest = try picture(156, at: 4) else { throw CaptureFailure("Incorrect Bluetooth duplicate filtering.") }
        let first = try await decoder.decode(bright)
        // The middle picture can be dropped while the radio is waiting for a receipt.
        let last = try await decoder.decode(latest)
        guard !dark.isEmpty, first.width == width, last.height == height, let firstSignature = first.signature, let lastSignature = last.signature, firstSignature != lastSignature else {
            throw CaptureFailure("A paced Bluetooth picture failed to decode independently.")
        }
        print("PASS 1024 × 666 hardware H.264, two exact duplicate pictures skipped, newest changed picture decoded after dropping its predecessor")
    }
}
