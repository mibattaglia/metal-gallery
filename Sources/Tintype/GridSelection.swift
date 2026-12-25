enum GridSelection {
    static func toggling<ID: Hashable>(_ id: ID, in selection: Set<ID>) -> Set<ID> {
        var updated = selection
        if !updated.insert(id).inserted {
            updated.remove(id)
        }
        return updated
    }
}
