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
        in source: some PhotoSource<ID>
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
