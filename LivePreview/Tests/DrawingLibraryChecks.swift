import Foundation
import PencilKit

@main @MainActor
private enum DrawingLibraryChecks {
    struct CheckFailed: Error { let message: String }

    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = DrawingLibrary(directory: directory)
        let size = CGSize(width: 100, height: 200)
        let points = [CGPoint(x: 12, y: 40), CGPoint(x: 32, y: 80)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) / 60, size: CGSize(width: 6, height: 4),
                          opacity: 0.7, force: 0.4, azimuth: 0, altitude: 1)
        }
        let native = PKStroke(ink: PKInk(.marker, color: .red),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let arrow = LiveInkStroke(points: [.init(x: 0.1, y: 0.25), .init(x: 0.9, y: 0.5)], width: 0.02,
                                  color: [0.3, 0.2, 0.1, 0.8], shape: .arrow, arrowTip: .filled)
        let box = LiveInkStroke(points: arrow.points, width: 0.04, color: arrow.color, shape: .filledRectangle, corners: .beveled)
        var double = arrow
        double.arrowTip = .double
        let board = LibraryDrawing(drawing: PKDrawing(strokes: [native]), vectors: [arrow, box, double], boardSize: size)
        let key = "Plan / 参考"
        try await library.save(board, named: "  \(key)  ")
        let file = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first!
        let reopened = DrawingLibrary(directory: directory)
        let names = try await reopened.names()
        precondition(names == [key])
        let restored = try await reopened.load(named: key)
        precondition(restored.boardSize == size && restored.vectors == board.vectors)
        let same = try restored.drawing(fittedTo: size)
        precondition(same.strokes.count == 1 && same.strokes[0].ink.inkType == .marker)
        precondition(abs(same.strokes[0].path[0].force - 0.4) < 0.01)
        let scaled = try restored.drawing(fittedTo: CGSize(width: 200, height: 100)).strokes[0]
        let location = scaled.path[0].location.applying(scaled.transform)
        precondition(abs(location.x - 24) < 0.01 && abs(location.y - 20) < 0.01)

        let empty = LibraryDrawing(drawing: PKDrawing(), vectors: [], boardSize: size)
        try await rejects(.alreadyExists) { try await reopened.save(empty, named: key) }
        try await rejects(.invalidName) { try await reopened.save(board, named: " \n ") }
        let invalidVector = LiveInkStroke(points: [.init(x: 2, y: 0)], width: 1, color: [0, 0, 0, 1], shape: .line)
        let invalid = LibraryDrawing(drawing: PKDrawing(), vectors: [invalidVector], boardSize: size)
        try await rejects(.invalidDrawing) { try await reopened.save(invalid, named: key, replacing: true) }
        let contents = try await library.load(named: key)
        precondition(contents.vectors == board.vectors && contents.drawing.strokes.count == 1)
        try await reopened.save(empty, named: "Second")
        let menuNames = try await library.names()
        precondition(Set(menuNames) == [key, "Second"])

        let originalBytes = try Data(contentsOf: file)
        let edited = "My Edited Drawing / 参考"
        try await library.rename(key, to: edited)
        try await rejects(.alreadyExists) { try await library.rename(edited, to: "Second") }
        try await rejects(.invalidName) { try await library.rename(edited, to: "\n") }
        try await library.rename("Second", to: "SECOND")
        let renamed = try await reopened.names()
        precondition(Set(renamed) == [edited, "SECOND"])
        let afterRename = try await reopened.load(named: edited)
        precondition(afterRename.vectors == board.vectors && afterRename.drawing.strokes.count == 1)
        try await reopened.delete("SECOND")
        let afterDelete = try await library.names()
        precondition(afterDelete == [edited])
        try await library.rename(edited, to: key)
        let returnedBytes = try Data(contentsOf: file)
        precondition(returnedBytes == originalBytes)

        let bytes = try Data(contentsOf: file)
        let fields = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! [String: Any]
        var legacy = fields
        legacy["vectors"] = (fields["vectors"] as! [[String: Any]]).map { stroke in
            stroke.filter { $0.key != "corners" && $0.key != "arrowTip" }
        }
        let legacyFile = directory.appendingPathComponent("Legacy.inkboard")
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0).write(to: legacyFile)
        let old = try await library.load(named: "Legacy")
        precondition(old.drawing == restored.drawing && old.vectors.map(\.shape) == board.vectors.map(\.shape))
        precondition(old.vectors.allSatisfy { $0.corners == nil && $0.arrowTip == nil })
        for (field, value, reason): (String, Any, DrawingLibrary.Failure) in [
            ("version", 999, .unknownVersion), ("pencil", Data([0xff, 0xfe, 0xfd]), .invalidDrawing)
        ] {
            var corrupt = fields
            corrupt[field] = value
            try PropertyListSerialization.data(fromPropertyList: corrupt, format: .binary, options: 0).write(to: file)
            try await rejects(reason) { _ = try await reopened.load(named: key) }
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(DrawingLibrary.maximumFileBytes + 1))
        try handle.close()
        try await rejects(.tooLarge) { _ = try await reopened.load(named: key) }
        try await reopened.save(empty, named: key, replacing: true)
        let replacement = try await library.load(named: key)
        precondition(replacement.drawing.strokes.isEmpty && replacement.vectors.isEmpty)
        print("PASS native ink with styled vectors, legacy archives, library rename and delete, collision protection and unchanged archive bytes")
    }

    static func rejects(_ expected: DrawingLibrary.Failure, _ operation: () async throws -> Void) async throws {
        do { try await operation() }
        catch let error as DrawingLibrary.Failure where error == expected { return }
        throw CheckFailed(message: "Expected \(expected)")
    }
}
