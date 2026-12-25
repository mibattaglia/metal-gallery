struct TextureSliceCache<ID: Hashable & Sendable>: Sendable {
    static var defaultCapacity: Int { 256 }

    let capacity: Int
    private var sliceByID: [ID: Int] = [:]
    private var leastToMostRecentIDs: [ID] = []
    private var reclaimedSlices: [Int] = []
    private var nextFreeSlice = 0

    init(capacity: Int = Self.defaultCapacity) {
        precondition(capacity >= 1, "capacity must be positive")
        self.capacity = capacity
    }

    func slice(for id: ID) -> Int? {
        sliceByID[id]
    }

    func hasAvailableSlice(protectedIDs: Set<ID> = []) -> Bool {
        if !reclaimedSlices.isEmpty || nextFreeSlice < capacity {
            return true
        }
        return leastToMostRecentIDs.contains { !protectedIDs.contains($0) }
    }

    mutating func markUsed(_ id: ID) {
        guard sliceByID[id] != nil else { return }
        promoteToMostRecent(id)
    }

    mutating func acquireSlice(
        for id: ID,
        protectedIDs: Set<ID> = []
    ) -> Int? {
        if let existingSlice = sliceByID[id] {
            promoteToMostRecent(id)
            return existingSlice
        }

        if let reclaimedSlice = reclaimedSlices.popLast() {
            sliceByID[id] = reclaimedSlice
            leastToMostRecentIDs.append(id)
            return reclaimedSlice
        }

        if nextFreeSlice < capacity {
            let assignedSlice = nextFreeSlice
            nextFreeSlice += 1
            sliceByID[id] = assignedSlice
            leastToMostRecentIDs.append(id)
            return assignedSlice
        }

        guard
            let victimOffset = leastToMostRecentIDs.firstIndex(where: {
                !protectedIDs.contains($0)
            })
        else {
            return nil
        }

        let victimID = leastToMostRecentIDs.remove(at: victimOffset)
        guard let reusedSlice = sliceByID.removeValue(forKey: victimID) else {
            preconditionFailure("Resident LRU item missing from slice dictionary")
        }
        sliceByID[id] = reusedSlice
        leastToMostRecentIDs.append(id)
        return reusedSlice
    }

    mutating func removeSlice(for id: ID) {
        guard let freed = sliceByID.removeValue(forKey: id) else { return }
        if let offset = leastToMostRecentIDs.firstIndex(of: id) {
            leastToMostRecentIDs.remove(at: offset)
        }
        reclaimedSlices.append(freed)
    }

    mutating func reset() {
        sliceByID.removeAll()
        leastToMostRecentIDs.removeAll()
        reclaimedSlices.removeAll()
        nextFreeSlice = 0
    }

    private mutating func promoteToMostRecent(_ id: ID) {
        if leastToMostRecentIDs.last == id {
            return
        }
        if let existingOffset = leastToMostRecentIDs.firstIndex(of: id) {
            leastToMostRecentIDs.remove(at: existingOffset)
        }
        leastToMostRecentIDs.append(id)
    }
}
