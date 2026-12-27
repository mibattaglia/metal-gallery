struct PhotoSourceChange<ID: Hashable & Sendable>: Sendable {
    let updatedSource: any PhotoSource<ID>
    let removedIDs: Set<ID>
    let invalidatedIDs: Set<ID>
    let requiresFullReload: Bool

    init(
        updatedSource: any PhotoSource<ID>,
        removedIDs: Set<ID> = [],
        invalidatedIDs: Set<ID> = [],
        requiresFullReload: Bool = false
    ) {
        self.updatedSource = updatedSource
        self.removedIDs = removedIDs
        self.invalidatedIDs = invalidatedIDs
        self.requiresFullReload = requiresFullReload
    }
}
