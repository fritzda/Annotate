import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox

struct CaptureFailure: LocalizedError, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    var description: String { message }
}

/// ScreenCaptureKit owns the IOSurface and leaves it intact while this frame retains it.
struct CaptureFrame: @unchecked Sendable {
    let image: CVPixelBuffer
    let time: CMTime
}

/// Created, used and released on the capture output's serial encoding queue.
final class CaptureEncoder {
    private let frameRate: Int32
    private let session: VTCompressionSession
    private let suppressRepeats: Bool
    private var previousPixels: Data?

    init(width: Int, height: Int, bluetooth: Bool = false) throws {
        suppressRepeats = bluetooth
        frameRate = bluetooth ? 6 : 24
        var created: VTCompressionSession?
        let specification: [CFString: Any] = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]
        try Self.check(VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification as CFDictionary, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created
        ), "Create hardware H.264 encoder")
        guard let created else { throw CaptureFailure("VideoToolbox did not supply an encoder.") }
        session = created
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 1,
            kVTCompressionPropertyKey_ExpectedFrameRate: frameRate,
            kVTCompressionPropertyKey_AverageBitRate: bluetooth ? 480_000 : 8_000_000,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        try Self.check(VTSessionSetProperties(created, propertyDictionary: properties as CFDictionary),
                       "Configure H.264 encoder")
        try Self.check(VTCompressionSessionPrepareToEncodeFrames(created), "Prepare H.264 encoder")
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func encode(_ frame: CaptureFrame) throws -> Data? {
        // ScreenCaptureKit may emit complete frames even while the shared pixels are unchanged.
        // Compare the visible NV12 planes, excluding row padding, before spending radio time.
        let pixels = suppressRepeats ? Self.visiblePixels(frame.image) : nil
        if let pixels, pixels == previousPixels { return nil }
        let result = OSAllocatedUnfairLock(initialState: Optional<Result<Data?, CaptureFailure>>.none)
        let forceIDR = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        var flags: VTEncodeInfoFlags = []
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: frame.image, presentationTimeStamp: frame.time,
            duration: CMTime(value: 1, timescale: frameRate),
            frameProperties: forceIDR, infoFlagsOut: &flags
        ) { status, flags, sample in
            let value: Result<Data?, CaptureFailure>
            if status != noErr {
                value = .failure(CaptureFailure("H.264 encoding failed (\(status))."))
            } else if flags.contains(.frameDropped) {
                value = .success(nil)
            } else if let sample, let data = Self.annexB(sample) {
                value = .success(data)
            } else {
                value = .failure(CaptureFailure("The encoder returned an incomplete H.264 keyframe."))
            }
            result.withLock { $0 = value }
        }
        try Self.check(status, "Submit desktop frame")
        if flags.contains(.frameDropped) { return nil }
        // Flush this access unit even on an unchanged desktop that supplies no next frame.
        try Self.check(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: frame.time),
                       "Finish desktop frame")
        guard let value = result.withLock({ $0 }) else { throw CaptureFailure("H.264 frame was not delivered.") }
        let bytes = try value.get()
        if bytes != nil { previousPixels = pixels }
        return bytes
    }

    private static func visiblePixels(_ image: CVPixelBuffer) -> Data? {
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(image) == 2, CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        var result = Data(capacity: CVPixelBufferGetWidth(image) * CVPixelBufferGetHeight(image) * 3 / 2)
        for plane in 0..<2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image, plane) else { return nil }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane == 0 ? 1 : 2)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            guard stride >= width else { return nil }
            let height = CVPixelBufferGetHeightOfPlane(image, plane)
            if width == stride { result.append(bytes, count: stride * height) }
            else { for row in 0..<height { result.append(bytes.advanced(by: row * stride), count: width) } }
        }
        return result
    }

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw CaptureFailure("\(action) failed (\(status)).") }
    }

    /// Convert one AVCC access unit. Every published unit contains SPS, PPS and an IDR,
    /// so a sender can replace its waiting frame without breaking the decoder's references.
    private static func annexB(_ sample: CMSampleBuffer) -> Data? {
        guard CMSampleBufferDataIsReady(sample), CMSampleBufferGetNumSamples(sample) == 1,
              let format = sample.formatDescription, format.mediaSubType == .h264,
              let block = sample.dataBuffer else { return nil }
        let size = CMBlockBufferGetDataLength(block)
        let maximumAccessUnit = 2 * 1024 * 1024
        guard size > 0, size <= maximumAccessUnit else { return nil }
        var count = 0
        var header: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &header
        ) == noErr, (2...255).contains(count), [1, 2, 4].contains(header) else { return nil }

        var unit = Data()
        unit.reserveCapacity(size + 128)
        let startCode: [UInt8] = [0, 0, 0, 1]
        var hasSPS = false
        var hasPPS = false
        for index in 0..<count {
            var bytes: UnsafePointer<UInt8>?
            var length = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &bytes, parameterSetSizeOut: &length,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let bytes, length > 0 else { return nil }
            hasSPS = hasSPS || bytes[0] & 0x1f == 7
            hasPPS = hasPPS || bytes[0] & 0x1f == 8
            unit.append(contentsOf: startCode)
            unit.append(bytes, count: length)
        }
        guard hasSPS, hasPPS else { return nil }

        var avcc = Data(count: size)
        let copied = avcc.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: bytes.baseAddress!)
        }
        guard copied == noErr else { return nil }
        var offset = 0
        var hasIDR = false
        while offset < size {
            guard size - offset >= Int(header) else { return nil }
            var length = 0
            for _ in 0..<header {
                length = length << 8 | Int(avcc[offset])
                offset += 1
            }
            guard length > 0, length <= size - offset else { return nil }
            let type = avcc[offset] & 0x1f
            guard !(1...4).contains(type) else { return nil }
            hasIDR = hasIDR || type == 5
            unit.append(contentsOf: startCode)
            unit.append(avcc[offset..<offset + length])
            offset += length
        }
        return hasIDR && unit.count <= maximumAccessUnit ? unit : nil
    }
}
