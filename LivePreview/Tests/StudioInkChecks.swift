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
        func styled(_ shape: String, _ fields: String = "") -> LiveInk? {
            let points = shape == "arrow" ? #"[{"x":0.1,"y":0.5},{"x":0.9,"y":0.5}]"#
                                          : #"[{"x":0.2,"y":0.2},{"x":0.8,"y":0.8}]"#
            return LiveInk.read(Data("""
                {"strokes":[{"shape":"\(shape)","points":\(points),"width":0.065,"color":[1,0,0,0.5]\(fields)}]}
                """.utf8))
        }
        func alpha(_ pixels: [UInt8], _ x: Int, _ y: Int) -> UInt8 { pixels[4 * (100 * y + x) + 3] }
        for shape in ["rectangle", "filledRectangle"] {
            let rounded = bitmap(styled(shape)!.strokes[0])
            for style in ["square", "beveled"] {
                let archive = styled(shape, ", \"corners\":\"\(style)\"")!
                precondition(bitmap(archive.strokes[0]) == rounded, "Archived rectangles use the same curved path")
                let encoded = try JSONEncoder().encode(archive)
                precondition(LiveInk.read(encoded) == archive)
            }
            if shape == "filledRectangle" {
                precondition(alpha(rounded, 21, 21) < 5 && alpha(rounded, 25, 24) >= 120)
            } else {
                precondition(alpha(rounded, 18, 18) < 5 && alpha(rounded, 23, 23) >= 120)
            }
        }
        let originalArrow = bitmap(styled("arrow")!.strokes[0])
        precondition(originalArrow == bitmap(styled("arrow", #", "arrowTip":"open""#)!.strokes[0]))
        let solid = styled("arrow", #", "arrowTip":"filled""#)!
        let solidPixels = bitmap(solid.strokes[0])
        let filledOnly = stride(from: 3, to: solidPixels.count, by: 4).filter {
            solidPixels[$0] > 120 && originalArrow[$0] < 5
        }
        precondition(!filledOnly.isEmpty && alpha(solidPixels, 79, 50) >= 120)
        precondition(stride(from: 3, to: solidPixels.count, by: 4).allSatisfy { solidPixels[$0] <= 129 },
                     "A translucent arrowhead and its shaft must have uniform opacity")
        let doubleArrow = styled("arrow", #", "arrowTip":"double""#)!
        let doublePixels = bitmap(doubleArrow.strokes[0])
        for y in 0..<100 {
            for x in 50..<100 { precondition(alpha(doublePixels, x, y) == alpha(originalArrow, x, y)) }
        }
        precondition(alpha(doublePixels, 29, 61) > 120 && alpha(originalArrow, 29, 61) < 5,
                     "Double needs a second open arrowhead at the start of the shaft")
        let doubleBytes = try JSONEncoder().encode(doubleArrow)
        precondition(LiveInk.read(doubleBytes) == doubleArrow)
        precondition(styled("ellipse", #", "corners":"beveled""#) == nil)
        precondition(styled("line", #", "arrowTip":"filled""#) == nil)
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
        print("PASS legacy ink, vector wire validation, uniform rounded rectangles from current and archived drawings, uniform opacity, reverse drags and open, filled and double arrowheads")
    }
}
