import Foundation

/// Owned by one authenticated connection. A fresh epoch distinguishes even A → B → A.
struct LivePadDisplaySelection {
    private(set) var catalog: [LiveDisplayDescriptor] = []
    private(set) var active: LiveDisplayDescriptor?
    private(set) var lastEpoch: UUID?
    private(set) var pending: UUID?

    mutating func replaceCatalog(_ rows: [LiveDisplayDescriptor]) {
        catalog = rows
        if let active, !rows.contains(active) { suspend() }
        if let pending, !rows.contains(where: { $0.id == pending }) { suspend() }
    }

    mutating func activate(_ id: UUID, epoch: UUID) -> LiveDisplayDescriptor? {
        guard epoch != lastEpoch, let row = catalog.first(where: { $0.id == id }) else { return nil }
        active = row
        pending = nil
        lastEpoch = epoch
        return row
    }

    mutating func request(_ id: UUID) -> LiveDisplayControl? {
        guard let lastEpoch, pending == nil, active?.id != id, catalog.contains(where: { $0.id == id }) else { return nil }
        active = nil
        pending = id
        return .select(display: id, epoch: lastEpoch)
    }

    mutating func suspend() {
        active = nil
        pending = nil
    }

    mutating func awaitSelection(epoch: UUID) {
        suspend()
        lastEpoch = epoch
    }

    func accepts(_ epoch: UUID) -> Bool { active != nil && lastEpoch == epoch }
}
