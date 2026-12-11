import Darwin
import Foundation
import PencilKit

/// The sheet keeps this identity until dismissal, including across a return to the same monitor.
struct LibraryDisplayTarget: Equatable {
    let display: UUID
    let epoch: UUID

    enum Failure: LocalizedError {
        case displayChanged, confirmationRequired
        var errorDescription: String? {
            switch self {
            case .displayChanged: "The shared display changed. Reopen the drawing library on the display you want."
            case .confirmationRequired: "Confirm that you want to replace the annotations on this display."
            }
        }
    }

    func check(_ active: Self?, hasInk: Bool = false, replacing: Bool = false) throws {
        guard self == active else { throw Failure.displayChanged }
        if hasInk && !replacing { throw Failure.confirmationRequired }
    }
}

struct LibraryDrawing: Sendable {
    let drawing: PKDrawing
    let vectors: [LiveInkStroke]
    let boardSize: CGSize

    func drawing(fittedTo size: CGSize) throws -> PKDrawing {
        guard Self.valid(size), Self.valid(boardSize) else { throw DrawingLibrary.Failure.invalidDrawing }
        if size == boardSize { return drawing }
        return drawing.transformed(using: CGAffineTransform(scaleX: size.width / boardSize.width,
                                                             y: size.height / boardSize.height))
    }

    fileprivate func validate() throws {
        guard Self.valid(boardSize), LiveInk(strokes: vectors).isValid, vectors.allSatisfy({ $0.shape != nil }),
              drawing.strokes.count <= LiveInk.maximumStrokes - vectors.count else {
            throw DrawingLibrary.Failure.invalidDrawing
        }
        // PencilKit keeps the original samples even when the live projection uses fewer points.
        var remaining = 1_000_000
        for stroke in drawing.strokes {
            guard stroke.path.count <= remaining else { throw DrawingLibrary.Failure.tooLarge }
            remaining -= stroke.path.count
        }
    }

    private static func valid(_ size: CGSize) -> Bool {
        (1...65_536).contains(size.width) && (1...65_536).contains(size.height) &&
        (1.0 / 32...32).contains(size.width / size.height)
    }
}

/// Each name owns one atomically replaced file in the app's Application Support directory.
actor DrawingLibrary {
    static let shared = DrawingLibrary(directory: URL.applicationSupportDirectory
        .appendingPathComponent("Drawing Library", isDirectory: true))
    static let maximumFileBytes = 12 * 1024 * 1024
    private static let maximumDrawings = 256
    private static let nameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
    private static let fileExtension = "inkboard"
    private let directory: URL

    enum Failure: LocalizedError {
        case invalidName, alreadyExists, libraryFull, invalidDrawing, tooLarge, unknownVersion

        var errorDescription: String? {
            switch self {
            case .invalidName: "Enter a short drawing name without line breaks or control characters."
            case .alreadyExists: "A saved drawing already has that name."
            case .libraryFull: "The library is full. Save over an existing drawing to update it."
            case .invalidDrawing: "This drawing could not be read as editable ink."
            case .tooLarge: "This drawing exceeds the drawing library’s size limit."
            case .unknownVersion: "This drawing uses an unsupported file version."
            }
        }
    }

    private struct Archive: Codable {
        let version: Int
        let pencil: Data
        let vectors: [LiveInkStroke]
        let boardSize: CGSize
    }

    init(directory: URL) { self.directory = directory }

    func names() throws -> [String] {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var readError: Error?
        guard let files = manager.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                             options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles],
                                             errorHandler: { _, error in readError = error; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        var names = [String]()
        for case let file as URL in files where file.pathExtension == Self.fileExtension {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let name = file.deletingPathExtension().lastPathComponent.removingPercentEncoding,
                  (try? url(for: name).lastPathComponent) == file.lastPathComponent else { continue }
            guard names.count < Self.maximumDrawings else { throw Failure.libraryFull }
            names.append(name)
        }
        if let readError { throw readError }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func save(_ board: LibraryDrawing, named name: String, replacing: Bool = false) throws {
        let file = try url(for: name)
        if FileManager.default.fileExists(atPath: file.path) {
            guard replacing else { throw Failure.alreadyExists }
        } else {
            guard try names().count < Self.maximumDrawings else { throw Failure.libraryFull }
        }
        try board.validate()
        let pencil = board.drawing.dataRepresentation()
        guard pencil.count <= Self.maximumFileBytes else { throw Failure.tooLarge }
        let archive = Archive(version: 1, pencil: pencil, vectors: board.vectors, boardSize: board.boardSize)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(archive)
        guard bytes.count <= Self.maximumFileBytes else { throw Failure.tooLarge }
        try bytes.write(to: file, options: .atomic)
    }

    func rename(_ name: String, to newName: String) throws {
        let source = try existingFile(named: name)
        let destination = try url(for: newName)
        if source.lastPathComponent == destination.lastPathComponent { return }
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            // On a case-insensitive volume a spelling change can resolve to the same file.
            let oldID = try manager.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
            let newID = try manager.attributesOfItem(atPath: destination.path)[.systemFileNumber] as? NSNumber
            guard let oldID, oldID == newID,
                  source.lastPathComponent.caseInsensitiveCompare(destination.lastPathComponent) == .orderedSame
            else { throw Failure.alreadyExists }
            guard Darwin.rename(source.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try manager.moveItem(at: source, to: destination)
        }
    }

    func delete(_ name: String) throws {
        try FileManager.default.removeItem(at: existingFile(named: name))
    }

    private func existingFile(named name: String) throws -> URL {
        let file = try url(for: name)
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.invalidDrawing }
        return file
    }

    func load(named name: String) throws -> LibraryDrawing {
        let file = try existingFile(named: name)
        let values = try file.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size <= Self.maximumFileBytes else { throw Failure.tooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: Self.maximumFileBytes + 1) ?? Data()
        guard bytes.count <= Self.maximumFileBytes else { throw Failure.tooLarge }
        guard !bytes.isEmpty, let archive = try? PropertyListDecoder().decode(Archive.self, from: bytes) else {
            throw Failure.invalidDrawing
        }
        guard archive.version == 1 else { throw Failure.unknownVersion }
        guard !archive.pencil.isEmpty, let drawing = try? PKDrawing(data: archive.pencil) else { throw Failure.invalidDrawing }
        let board = LibraryDrawing(drawing: drawing, vectors: archive.vectors, boardSize: archive.boardSize)
        try board.validate()
        return board
    }

    private func url(for rawName: String) throws -> URL {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        // 80 UTF-8 bytes still fit a single filesystem component when every byte is percent-escaped.
        guard !name.isEmpty, name.utf8.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil,
              let stem = name.addingPercentEncoding(withAllowedCharacters: Self.nameCharacters) else { throw Failure.invalidName }
        return directory.appendingPathComponent(stem + "." + Self.fileExtension, isDirectory: false)
    }
}
