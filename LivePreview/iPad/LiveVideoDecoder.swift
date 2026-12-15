import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum LiveVideoError: Error {
    case invalidAccessUnit, unsupportedSize, decoder, render
}

/// VideoToolbox owns this surface. Both the sampling code and the GPU only read it.
struct LiveVideoFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let signature: UInt64?
    var width: Int { CVPixelBufferGetWidth(pixels) }
    var height: Int { CVPixelBufferGetHeight(pixels) }
}

/// Written by the synchronous VideoToolbox callback, then read after decode returns.
private final class DecodeOutput: @unchecked Sendable {
    var pixels: CVPixelBuffer?
}

/// Each message is an independently decodable Annex B picture, even if earlier messages were dropped.
private struct AccessUnit {
    let parameters: [Data]
    let sample: CMBlockBuffer
    let byteCount: Int

    init(_ data: Data) throws {
        var sps: Data?
        var pps: Data?
        var slices = Data()
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var start: Int?
            var zeros = 0
            var count = 0
            func finish(at end: Int) throws {
                guard let start, start < end, let base = bytes.baseAddress else {
                    throw LiveVideoError.invalidAccessUnit
                }
                count += 1
                guard count <= 1024 else { throw LiveVideoError.invalidAccessUnit }
                let length = end - start
                switch bytes[start] & 0x1f {
                case 7: sps = Data(bytes: base + start, count: length)
                case 8: pps = Data(bytes: base + start, count: length)
                case 5:
                    var header = UInt32(length).bigEndian
                    withUnsafeBytes(of: &header) { slices.append(contentsOf: $0) }
                    slices.append(base + start, count: length)
                case 1...4: throw LiveVideoError.invalidAccessUnit
                default: break // AUD, SEI and filler are optional for an independent IDR picture.
                }
            }
            for index in bytes.indices {
                let byte = bytes[index]
                if byte == 0 {
                    zeros += 1
                } else {
                    if byte == 1, zeros >= 2 {
                        if start != nil { try finish(at: index - zeros) }
                        else if index != zeros { throw LiveVideoError.invalidAccessUnit }
                        start = index + 1
                    } else if start == nil {
                        throw LiveVideoError.invalidAccessUnit
                    }
                    zeros = 0
                }
            }
            try finish(at: bytes.count - zeros)
        }
        guard let sps, let pps, !slices.isEmpty else { throw LiveVideoError.invalidAccessUnit }
        parameters = [sps, pps]
        byteCount = slices.count
        let block = try CMBlockBuffer(length: slices.count)
        try slices.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        sample = block
    }
}

actor LiveVideoDecoder {
    private var parameters = [Data]()
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var sequence: Int64 = 0
    private let measuringPixelChanges: Bool

    init(measuringPixelChanges: Bool = false) {
        self.measuringPixelChanges = measuringPixelChanges
    }

    func close() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        parameters = []
    }

    func decode(_ bytes: Data) throws -> LiveVideoFrame {
        let unit = try AccessUnit(bytes)
        if unit.parameters != parameters { try configure(unit.parameters) }
        guard let session, let format else { throw LiveVideoError.decoder }
        sequence += 1
        let timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(value: sequence, timescale: 30),
                                        decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: unit.sample, formatDescription: format, numSamples: 1,
                                        sampleTimings: [timing], sampleSizes: [unit.byteCount])
        // With neither asynchronous nor temporal flags, VT calls this block before returning.
        let output = DecodeOutput()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            result, flags, image, _, _ in
            if result == noErr, !flags.contains(.frameDropped) { output.pixels = image }
        }
        guard status == noErr, let pixels = output.pixels,
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else { throw LiveVideoError.decoder }
        // Keep the regular presentation path on the GPU. Pixel readback is for an opt-in fixture.
        let signature = measuringPixelChanges ? try signature(pixels) : nil
        return LiveVideoFrame(pixels: pixels, signature: signature)
    }

    private func configure(_ newParameters: [Data]) throws {
        close()
        let description = try CMVideoFormatDescription(h264ParameterSets: newParameters)
        let size = description.dimensions
        guard size.width > 0, size.height > 0, size.width <= 8192, size.height <= 8192,
              Int64(size.width) * Int64(size.height) <= 16_777_216 else { throw LiveVideoError.unsupportedSize }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        let result = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
                                                  decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
                                                  outputCallback: nil, decompressionSessionOut: &session)
        guard result == noErr else { throw LiveVideoError.decoder }
        format = description
        parameters = newParameters
    }

    // A sparse color sample stays in memory only. The status file receives only a change count.
    private func signature(_ image: CVPixelBuffer) throws -> UInt64 {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw LiveVideoError.decoder }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { throw LiveVideoError.decoder }
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let rowBytes = CVPixelBufferGetBytesPerRow(image)
        var hash = UInt64(width) << 32 | UInt64(height)
        for y in stride(from: 0, to: height, by: max(1, height / 64)) {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt32.self)
            for x in stride(from: 0, to: width, by: max(1, width / 96)) {
                hash = (hash ^ UInt64(row[x])) &* 1_099_511_628_211
            }
        }
        return hash
    }
}
