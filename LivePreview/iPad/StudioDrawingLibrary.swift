import PencilKit
import SwiftUI
import UIKit

@MainActor
final class StudioDrawingLibrary: LiveStudioFeature {
    private weak var studio: LiveStudioPad?
    init(studio: LiveStudioPad) { self.studio = studio }

    private var active: LibraryDisplayTarget? {
        guard let studio, studio.ready, let display = studio.controller.activeDisplayID,
              let epoch = studio.controller.activeDisplayEpoch else { return nil }
        return LibraryDisplayTarget(display: display, epoch: epoch)
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .share else { return [] }
        let target = active
        return [DrawingLibrarySheet.Mode.save, .restore].map { mode in
            UIAction(title: mode.title + "…", image: UIImage(systemName: mode.symbol),
                     attributes: target == nil ? .disabled : []) { [weak self] _ in
                guard let self, let target else { return }
                studio?.present(DrawingLibrarySheet(mode: mode, feature: self, target: target))
            }
        }
    }

    fileprivate func snapshot(on target: LibraryDisplayTarget) throws -> LibraryDrawing {
        try target.check(active)
        guard let studio else { throw LibraryDisplayTarget.Failure.displayChanged }
        return LibraryDrawing(drawing: studio.canvas.drawing, vectors: studio.vectors,
                              boardSize: studio.canvas.bounds.size)
    }

    fileprivate func restore(_ saved: LibraryDrawing, on target: LibraryDisplayTarget, replacing: Bool) throws {
        guard let studio else { throw LibraryDisplayTarget.Failure.displayChanged }
        let occupied = !studio.canvas.drawing.strokes.isEmpty || !studio.vectors.isEmpty
        try target.check(active, hasInk: occupied, replacing: replacing)
        let size = studio.canvas.bounds.size
        let native = try saved.drawing(fittedTo: size)
        let freehand = CanvasInk.committed(native, in: size)
        guard let snapshot = LiveCanvasInput.fittedSnapshot(freehand, vectors: saved.vectors, isPreview: false)
        else { throw DrawingLibrary.Failure.tooLarge }

        // All reads and validation completed. Publish both layers together on the active epoch.
        if studio.draft != nil { studio.send("draft") }
        studio.input.restore(native, strokes: snapshot.strokes)
        studio.replaceVectors(saved.vectors)
    }
}

private struct DrawingLibrarySheet: View {
    enum Mode {
        case save, restore
        var title: String { self == .save ? "Save Drawing" : "Restore Drawing" }
        var symbol: String { self == .save ? "square.and.arrow.down" : "folder" }
    }

    private enum Confirmation: Identifiable {
        case overwrite(String)
        case restore(String, LibraryDrawing)
        var id: Int {
            switch self { case .overwrite: 0; case .restore: 1 }
        }
    }

    let mode: Mode
    let feature: StudioDrawingLibrary
    let target: LibraryDisplayTarget
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @State private var names: [String]?
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var confirmation: Confirmation?

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                if mode == .save {
                    TextField("Drawing name", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .accessibilityIdentifier("libraryDrawingName")
                } else if let names {
                    if names.isEmpty {
                        Text("No saved drawings").foregroundStyle(.secondary)
                    } else {
                        ForEach(names, id: \.self) { name in Button(name) { load(name) } }
                    }
                }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                if mode == .save {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(name, replacing: false) }
                            .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task {
            if mode == .save {
                nameFocused = true
                return
            }
            busy = true
            defer { busy = false }
            do { names = try await DrawingLibrary.shared.names() }
            catch { errorMessage = error.localizedDescription }
        }
        .alert(item: $confirmation) { choice in
            switch choice {
            case .overwrite(let name):
                Alert(title: Text("Replace saved drawing?"), message: Text("Replace “\(name)” in your library."),
                      primaryButton: .destructive(Text("Replace")) { save(name, replacing: true) }, secondaryButton: .cancel())
            case let .restore(name, saved):
                Alert(title: Text("Replace this display’s annotations?"), message: Text("Restore “\(name)” on this display."),
                      primaryButton: .destructive(Text("Restore")) { apply(saved, named: name, replacing: true) },
                      secondaryButton: .cancel())
            }
        }
    }

    private func save(_ name: String, replacing: Bool) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let board = try feature.snapshot(on: target)
                try await DrawingLibrary.shared.save(board, named: name, replacing: replacing)
                dismiss()
            } catch DrawingLibrary.Failure.alreadyExists {
                confirmation = .overwrite(name)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func load(_ name: String) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do { apply(try await DrawingLibrary.shared.load(named: name), named: name, replacing: false) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func apply(_ drawing: LibraryDrawing, named name: String, replacing: Bool) {
        do {
            try feature.restore(drawing, on: target, replacing: replacing)
            dismiss()
        } catch LibraryDisplayTarget.Failure.confirmationRequired {
            confirmation = .restore(name, drawing)
        } catch { errorMessage = error.localizedDescription }
    }
}
