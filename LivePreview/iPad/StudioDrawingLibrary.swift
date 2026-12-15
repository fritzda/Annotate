import PencilKit
import SwiftUI
import UIKit

@MainActor
final class StudioDrawingLibrary: LiveStudioFeature {
    private weak var studio: LiveStudioPad?
    init(studio: LiveStudioPad) { self.studio = studio }

    private var active: LibraryDisplayTarget? {
        guard let studio, studio.ready, !studio.replayingHistory, let display = studio.controller.activeDisplayID,
              let epoch = studio.controller.activeDisplayEpoch else { return nil }
        return LibraryDisplayTarget(display: display, epoch: epoch)
    }

    func open(saving: Bool) {
        guard let studio else { return }
        let target = active
        studio.dismissPanel { [weak self] in
            guard let self, let studio = self.studio else { return }
            studio.present(DrawingLibrarySheet(mode: saving ? .save : .restore, feature: self, target: target))
        }
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .share else { return [] }
        return [UIAction(title: "Save Drawing…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.open(saving: true)
        }, UIAction(title: "Restore Drawing…", image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.open(saving: false)
        }]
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
        let revision = native == studio.input.committedDrawing ? studio.input.nativeRevision : (native.strokes.isEmpty ? nil : UUID())
        guard let snapshot = LiveCanvasInput.fittedSnapshot(freehand, vectors: saved.vectors, isPreview: false, nativeRevision: revision)
        else { throw DrawingLibrary.Failure.tooLarge }

        // All reads and validation completed. Publish both layers together on the active epoch.
        if studio.draft != nil { studio.send("draft") }
        studio.input.restore(native, strokes: snapshot.strokes, nativeRevision: revision)
        studio.replaceVectors(saved.vectors)
    }
}

private struct DrawingLibrarySheet: View {
    enum Mode { case save, restore }
    private enum Field: Hashable { case newName, rename }
    private enum Confirmation: Identifiable {
        case overwrite(String), restore(String, LibraryDrawing), delete([String])

        var id: String {
            switch self {
            case .overwrite(let name): "overwrite-" + name
            case .restore(let name, _): "restore-" + name
            case .delete(let names): "delete-" + names.joined(separator: "\n")
            }
        }
    }

    let mode: Mode
    let feature: StudioDrawingLibrary
    let target: LibraryDisplayTarget?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Field?
    @State private var names = [String]()
    @State private var name = ""
    @State private var editing: String?
    @State private var revisedName = ""
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var confirmation: Confirmation?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                if target != nil {
                    Section("Save current drawing") {
                        TextField("Drawing name", text: $name)
                            .focused($focused, equals: .newName)
                            .accessibilityIdentifier("libraryDrawingName")
                            .submitLabel(.done)
                            .onSubmit { save(name) }
                        Button("Save") { save(name) }.disabled(isBlank(name))
                    }
                }
                Section("Saved drawings") {
                    if names.isEmpty && !busy { Text("No saved drawings").foregroundStyle(.secondary) }
                    ForEach(names, id: \.self) { saved in
                        if editing == saved {
                            VStack(alignment: .leading) {
                                TextField("Drawing name", text: $revisedName)
                                    .focused($focused, equals: .rename)
                                    .accessibilityLabel("New drawing name")
                                    .submitLabel(.done)
                                    .onSubmit { rename(saved) }
                                HStack {
                                    Button("Cancel") { editing = nil; focused = nil }
                                    Button("Rename") { rename(saved) }.disabled(isBlank(revisedName))
                                }
                                .buttonStyle(.borderless)
                            }
                        } else {
                            HStack {
                                Button { if target != nil { load(saved) } else { beginRename(saved) } } label: {
                                    Text(saved).fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Menu {
                                    if target != nil {
                                        Button("Restore", systemImage: "arrow.uturn.backward") { load(saved) }
                                        Button("Replace with Current Drawing", systemImage: "square.and.arrow.down") {
                                            confirmation = .overwrite(saved)
                                        }
                                    }
                                    Button("Rename", systemImage: "pencil") { beginRename(saved) }
                                    Button("Delete", systemImage: "trash", role: .destructive) { confirmation = .delete([saved]) }
                                } label: {
                                    Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                                }
                                .accessibilityLabel("Actions for \(saved)")
                            }
                        }
                    }
                    .onDelete { indices in
                        let selected = indices.compactMap { names.indices.contains($0) ? names[$0] : nil }
                        if !selected.isEmpty { confirmation = .delete(selected) }
                    }
                }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle("Drawing Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton().disabled(busy || names.isEmpty) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) }
            }
        }
        .interactiveDismissDisabled(busy)
        .task {
            do { names = try await DrawingLibrary.shared.names() }
            catch { errorMessage = error.localizedDescription }
            if mode == .save, target != nil, !Task.isCancelled { focused = .newName }
        }
        .alert(item: $confirmation) { choice in
            switch choice {
            case .overwrite(let name):
                Alert(title: Text("Replace saved drawing?"), message: Text(name),
                      primaryButton: .destructive(Text("Replace")) { save(name, replacing: true) }, secondaryButton: .cancel())
            case let .restore(name, drawing):
                Alert(title: Text("Replace this display’s annotations?"), message: Text(name),
                      primaryButton: .destructive(Text("Restore")) { apply(drawing, named: name, replacing: true) },
                      secondaryButton: .cancel())
            case .delete(let names):
                Alert(title: Text(names.count == 1 ? "Delete “\(names[0])”?" : "Delete \(names.count) saved drawings?"),
                      message: Text("This removes the saved copy from your iPad drawing library."),
                      primaryButton: .destructive(Text("Delete")) { remove(names) }, secondaryButton: .cancel())
            }
        }
    }

    private func isBlank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        Task {
            do { try await operation() }
            catch { errorMessage = error.localizedDescription }
            do { names = try await DrawingLibrary.shared.names() }
            catch { errorMessage = error.localizedDescription }
            busy = false
        }
    }

    private func save(_ title: String, replacing: Bool = false) {
        guard let target, !isBlank(title) else { return }
        focused = nil
        run {
            do {
                try await DrawingLibrary.shared.save(feature.snapshot(on: target), named: title, replacing: replacing)
                name = ""
            } catch DrawingLibrary.Failure.alreadyExists { confirmation = .overwrite(title) }
        }
    }

    private func beginRename(_ saved: String) {
        revisedName = saved
        editing = saved
        focused = .rename
    }

    private func rename(_ old: String) {
        guard !isBlank(revisedName) else { return }
        let new = revisedName
        run {
            try await DrawingLibrary.shared.rename(old, to: new)
            editing = nil
            focused = nil
        }
    }

    private func remove(_ selected: [String]) {
        run {
            for saved in selected { try await DrawingLibrary.shared.delete(saved) }
            editing = nil
            focused = nil
        }
    }

    private func load(_ name: String) {
        run { apply(try await DrawingLibrary.shared.load(named: name), named: name, replacing: false) }
    }

    private func apply(_ saved: LibraryDrawing, named name: String, replacing: Bool) {
        guard let target else { return }
        do {
            try feature.restore(saved, on: target, replacing: replacing)
            dismiss()
        } catch LibraryDisplayTarget.Failure.confirmationRequired { confirmation = .restore(name, saved) }
        catch { errorMessage = error.localizedDescription }
    }
}
