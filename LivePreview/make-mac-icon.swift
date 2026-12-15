import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-mac-icon: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else { fail("expected an artwork PNG and an output .iconset directory") }
let artworkURL = URL(fileURLWithPath: CommandLine.arguments[1])
let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let source = CGImageSourceCreateWithURL(artworkURL as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      artwork.width == 1024, artwork.height == 1024 else { fail("expected 1024×1024 artwork at \(artworkURL.path)") }
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

// The iPad uses the full square. In a 1024 px Mac icon the tile occupies the central 824 px.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let mask = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = points * scale
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fail("could not allocate a \(pixels) px bitmap")
        }
        let factor = CGFloat(pixels) / 1024
        context.scaleBy(x: factor, y: factor)
        context.addPath(mask)
        context.clip()
        context.interpolationQuality = .high
        context.draw(artwork, in: tile)

        let suffix = scale == 2 ? "@2x" : ""
        let file = iconsetURL.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        guard let image = context.makeImage(),
              let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fail("could not open \(file.path)") }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { fail("could not write \(file.path)") }
    }
}
