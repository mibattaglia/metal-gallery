enum GridSelection {
    static func toggling<ID: Hashable>(_ id: ID, in selection: Set<ID>) -> Set<ID> {
        var updated = selection
        if !updated.insert(id).inserted {
            updated.remove(id)
        }
        return updated
    }
}

struct DragSelectionSweep<ID: Hashable & Sendable>: Equatable, Sendable {
    private let initialSelection: Set<ID>
    private let anchorIndex: Int
    private let selectsRange: Bool

    init(initialSelection: Set<ID>, anchorIndex: Int, anchorID: ID) {
        self.initialSelection = initialSelection
        self.anchorIndex = anchorIndex
        self.selectsRange = !initialSelection.contains(anchorID)
    }

    func selection(
        sweepingTo currentIndex: Int,
        in source: PhotoSource<ID>
    ) -> Set<ID> {
        guard source.count > 0 else { return initialSelection }
        let clampedAnchor = min(max(0, anchorIndex), source.count - 1)
        let clampedCurrent = min(max(0, currentIndex), source.count - 1)
        let range = min(clampedAnchor, clampedCurrent)...max(clampedAnchor, clampedCurrent)

        var updated = initialSelection
        if selectsRange {
            for index in range {
                updated.insert(source.id(at: index))
            }
        } else {
            for index in range {
                updated.remove(source.id(at: index))
            }
        }
        return updated
    }
}
