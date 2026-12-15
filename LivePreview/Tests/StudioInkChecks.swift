import CoreGraphics
import Foundation

@main
private enum StudioInkChecks {
    static func main() throws {
        let start = LiveInkPoint(x: 0.2, y: 0.2), end = LiveInkPoint(x: 0.8, y: 0.8)
        func stroke(_ shape: LiveInkShape, reversed: Bool = false) -> LiveInkStroke {
            LiveInkStroke(points: reversed ? [end, start] : [start, end], width: 0.045, color: [1, 0, 0, 0.5], shape: shape)
        }
        func bitmap(_ mark: LiveInkStroke) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 100 * 100 * 4)
            pixels.withUnsafeMutableBytes { storage in
                let context = CGContext(data: storage.baseAddress, width: 100, height: 100, bitsPerComponent: 8,
                                        bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                LiveInkRenderer.draw([mark], in: context, size: CGSize(width: 100, height: 100))
            }
            return pixels
        }
        for shape in LiveInkShape.allCases {
            let mark = stroke(shape)
            let sample = LiveInk(strokes: [mark])
            let encoded = try JSONEncoder().encode(sample)
            precondition(LiveInk.read(encoded) == sample)
            let pixels = bitmap(mark)
            precondition(pixels.contains { $0 > 0 })
            let center = pixels[4 * (100 * 50 + 50) + 3]
            switch shape {
            case .rectangle, .ellipse: precondition(center == 0)
            default: precondition((120...135).contains(center))
            }
            if [.rectangle, .filledRectangle, .ellipse, .filledEllipse].contains(shape) {
                precondition(bitmap(stroke(shape, reversed: true)) == pixels)
            }
        }
        let line = bitmap(stroke(.line)), arrow = bitmap(stroke(.arrow))
        precondition(zip(arrow, line).contains { $0 > $1 })
        let invalid = LiveInkStroke(points: [start], width: 0.01, color: [1, 0, 0, 1], shape: .filledRectangle)
        precondition(!LiveInk(strokes: [invalid]).isValid)
        let old = Data(#"{"strokes":[{"points":[{"x":0.25,"y":0.5}],"color":[1,0,0,1],"width":0.01}]}"#.utf8)
        precondition(LiveInk.read(old)?.strokes.first?.shape == nil && LiveInk.read(old)?.strokes.count == 1)
        // A pixel in the cap corner distinguishes a flat marker from a round pen, including a single tap.
        for points in [#"[{"x":0.3,"y":0.5}]"#, #"[{"x":0.3,"y":0.5},{"x":0.7,"y":0.5}]"#] {
            func cap(_ nib: String) -> [UInt8] {
                let bytes = Data("{\"strokes\":[{\"points\":\(points),\"width\":0.2,\"color\":[1,0,0,0.5]\(nib)}]}".utf8)
                return bitmap(LiveInk.read(bytes)!.strokes[0])
            }
            let marker = cap(#", "nib":"marker""#), pen = cap("")
            let corner = 4 * (100 * 42 + 22) + 3
            precondition(marker[corner] > 120 && pen[corner] < 4, "Marker and pen need different cap corners")
            precondition((125...130).contains(marker[4 * (100 * 50 + 30) + 3]))
        }
        print("PASS legacy ink, vector wire validation, filled and outline pixels, opacity, reverse drags and arrowheads")
    }
}
