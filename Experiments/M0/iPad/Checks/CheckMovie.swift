import AVFoundation
import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
struct CheckMovie {
    static func main() async {
        do {
            try await verify()
        } catch {
            print("Movie check failed: \(error)")
            exit(1)
        }
    }

    private static func verify() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw CheckFailure(description: "Pass the path to the bundled corners.mov.")
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else {
            throw CheckFailure(description: "Expected one video track.")
        }
        let formats = try await track.load(.formatDescriptions)
        guard formats.count == 1, formats.first?.mediaSubType == .h264 else {
            throw CheckFailure(description: "Expected H.264.")
        }
        let duration = try await asset.load(.duration)
        guard abs(duration.seconds - 1) < 0.001 else {
            throw CheckFailure(description: "Expected a one-second movie.")
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, time) = try await generator.image(at: .zero)
        guard image.width == 640, image.height == 360, time == .zero else {
            throw CheckFailure(description: "Unexpected first-frame size or timestamp.")
        }
        let expected = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0]]
        var samples: [[Int]] = []
        var maxError = 0
        for (index, color) in expected.enumerated() {
            let x = (index.isMultiple(of: 2) ? 1 : 3) * image.width / 4
            let y = (index < 2 ? 1 : 3) * image.height / 4
            guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
                throw CheckFailure(description: "Missing color sample.")
            }
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { buffer in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                              bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                  CGBitmapInfo.byteOrder32Big.rawValue) else {
                    throw CheckFailure(description: "Could not read sRGB pixels.")
                }
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            for channel in 0..<3 {
                maxError = max(maxError, abs(Int(rgba[channel]) - color[channel]))
            }
            samples.append(rgba.prefix(3).map(Int.init))
        }
        guard maxError <= 32 else { throw CheckFailure(description: "Corner color error \(maxError), sRGB \(samples).") }
        print("H.264, 640×360, 1 s, first frame at 0. TL red, TR green, BL blue, BR yellow. Maximum sRGB channel error \(maxError)/255.")
    }
}
