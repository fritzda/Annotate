import AppKit

@main @MainActor
private enum LaserPointerChecks {
    static func main() async throws {
        let epoch = UUID()
        let malformed = Data("""
            {"kind":"studio.laser","epoch":"\(epoch)","laser":{"phase":"begin","sequence":1,"point":{"x":1.1,"y":0.3}}}
            """.utf8)
        guard LiveStudioCommand.read(malformed, epoch: epoch) == nil else {
            print("FAIL: A pointer outside the shared display was accepted")
            exit(1)
        }

        let size = CGSize(width: 160, height: 100)
        let view = LiveMacInk.InkView(frame: CGRect(origin: .zero, size: size))
        let history = LiveInkHistory()
        let line = LiveInkStroke(points: [.init(x: 0.1, y: 0.9), .init(x: 0.9, y: 0.9)],
                                 width: 0.02, color: [0, 0.3, 1, 1], shape: .line)
        let drawing = LiveInk(strokes: [line])
        history.record(drawing)
        history.record(LiveInk(strokes: []))
        precondition(history.move(.undo))
        view.snapshot = history.drawing
        let original = raster(view)
        let pointer = LiveLaserPointer { view.laserDot = $0 }
        let a = LiveInkPoint(x: 0.25, y: 0.3), b = LiveInkPoint(x: 0.75, y: 0.6)
        try checkPaletteColors(view, pointer: pointer, epoch: UUID())
        func deliver(_ phase: LiveLaserUpdate.Phase, _ sequence: UInt64, _ point: LiveInkPoint? = nil,
                     on stream: UUID? = nil) throws {
            let scope = stream ?? epoch
            let sample = LiveLaserUpdate(phase: phase, sequence: sequence, point: point)
            let bytes = try JSONEncoder().encode(LiveStudioCommand(kind: "studio.laser", epoch: scope, laser: sample))
            precondition(LiveStudioCommand.read(bytes, epoch: nil) == nil && LiveStudioCommand.read(bytes, epoch: UUID()) == nil)
            let command = LiveStudioCommand.read(bytes, epoch: scope)!
            pointer.receive(command.laser!, epoch: command.epoch)
        }
        func isRed(_ image: [UInt8], x: Int, y: Int) -> Bool {
            let index = 4 * (160 * y + x)
            return image[index] > 220 && image[index + 1] < 100 && image[index + 2] < 100 && image[index + 3] == 255
        }

        try deliver(.begin, 1, a) // disconnected
        precondition(raster(view) == original)
        pointer.bind(to: epoch)
        try deliver(.move, 1, a) // motion alone cannot start a contact
        precondition(raster(view) == original)
        try deliver(.begin, 2, a)
        let first = raster(view)
        precondition(isRed(first, x: 40, y: 30) && !isRed(first, x: 40, y: 70))
        precondition(first[4 * (30 * 160 + 47) + 3] == 0, "The dot exceeds its local bounds")
        try deliver(.move, 3, b)
        let moved = raster(view)
        precondition(moved[4 * (30 * 160 + 40) + 3] == 0 && isRed(moved, x: 120, y: 60))
        view.annotationsVisible = false
        let hidden = raster(view)
        precondition(isRed(hidden, x: 120, y: 60) && hidden[4 * (90 * 160 + 80) + 3] == 0)
        view.annotationsVisible = true
        try deliver(.end, 5)
        try deliver(.move, 4, a)
        try deliver(.begin, 2, a)
        precondition(raster(view) == original, "An old position or duplicate touch-down resurrected a released dot")
        try deliver(.begin, 6, a)
        for sequence in 7...12 {
            try await Task.sleep(for: .milliseconds(220))
            try deliver(.move, UInt64(sequence), a)
        }
        precondition(raster(view) == first, "A stationary held point expired despite refreshes")
        try await Task.sleep(for: .milliseconds(1150))
        precondition(raster(view) == original, "A missing release left a stale point")
        try deliver(.move, 13, a)
        precondition(raster(view) == original)
        try deliver(.begin, 14, a)
        let next = UUID()
        pointer.bind(to: next)
        try deliver(.begin, 15, a)
        precondition(raster(view) == original, "A retired display epoch reached its replacement")
        try deliver(.begin, 1, b, on: next)
        precondition(isRed(raster(view), x: 120, y: 60))
        pointer.bind(to: nil)
        try deliver(.move, 2, a, on: next)
        precondition(raster(view) == original && view.snapshot == drawing)
        precondition(!history.record(view.snapshot) && history.status == LiveHistoryStatus(undoCount: 1, redoCount: 1))
        precondition(history.move(.undo) && history.drawing.strokes.isEmpty)
        print("PASS Mac laser palette pixels and contrast, bounded RGB and legacy messages, ordered release, stationary hold, expiry, display and link fences, and drawing history")
    }

    private static func checkPaletteColors(_ view: LiveMacInk.InkView, pointer: LiveLaserPointer, epoch: UUID) throws {
        pointer.bind(to: epoch)
        func packet(_ phase: String, _ sequence: Int, rgb: Any, point: Bool = true) throws -> Data {
            var laser: [String: Any] = ["phase": phase, "sequence": sequence, "rgb": rgb]
            if point { laser["point"] = ["x": 0.25, "y": 0.3] }
            return try JSONSerialization.data(withJSONObject: ["kind": "studio.laser", "epoch": epoch.uuidString, "laser": laser])
        }
        for (index, rgb) in [0x112D96, 0xFFFFFF, 0x000000].enumerated() {
            let bytes = try packet(index == 0 ? "begin" : "move", index + 1, rgb: rgb)
            let command = LiveStudioCommand.read(bytes, epoch: epoch)!
            pointer.receive(command.laser!, epoch: epoch)
            let pixels = raster(view)
            let center = 4 * (160 * 30 + 40), ring = center + 4 * 4
            let expected = [UInt8(rgb >> 16), UInt8((rgb >> 8) & 255), UInt8(rgb & 255), 255]
            precondition(Array(pixels[center..<center + 4]) == expected, "Mac dot must use the received sRGB color")
            if rgb == 0xFFFFFF { precondition(pixels[ring] < 80, "White needs a dark ring") }
            if rgb == 0 { precondition(pixels[ring] > 175, "Black needs a light ring") }
        }
        for bad: Any in [-1, 0x1000000, 0.5, true, [1, 2, 3], "00ff00"] {
            let bytes = try packet("move", 4, rgb: bad)
            precondition(LiveStudioCommand.read(bytes, epoch: epoch) == nil, "Malformed laser color reached the overlay")
        }
        let coloredEnd = try packet("end", 4, rgb: 0, point: false)
        precondition(LiveStudioCommand.read(coloredEnd, epoch: epoch) == nil)
        var oversized = try packet("begin", 5, rgb: 0)
        oversized.append(Data(repeating: 32, count: 513 - oversized.count))
        precondition(LiveStudioCommand.read(oversized, epoch: epoch) == nil)
        pointer.bind(to: nil)
    }

    private static func raster(_ view: LiveMacInk.InkView) -> [UInt8] {
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { storage in
            let cg = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            cg.translateBy(x: 0, y: CGFloat(height))
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
        return pixels
    }
}
