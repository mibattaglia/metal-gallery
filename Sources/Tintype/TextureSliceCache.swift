struct TextureSliceCache: Sendable {
    static let defaultCapacity = 256

    let capacity: Int
    private var sliceByItem: [Int: Int] = [:]
    private var leastToMostRecentItems: [Int] = []
    private var nextFreeSlice = 0

    init(capacity: Int = Self.defaultCapacity) {
        precondition(capacity >= 1, "capacity must be positive")
        self.capacity = capacity
    }

    func slice(for itemIndex: Int) -> Int? {
        sliceByItem[itemIndex]
    }

    func hasAvailableSlice(protectedIndices: Range<Int>) -> Bool {
        if nextFreeSlice < capacity {
            return true
        }
        return leastToMostRecentItems.contains { !protectedIndices.contains($0) }
    }

    mutating func markUsed(itemIndex: Int) {
        precondition(itemIndex >= 0, "itemIndex must be non-negative")
        guard sliceByItem[itemIndex] != nil else { return }
        promoteToMostRecent(itemIndex)
    }

    mutating func acquireSlice(
        for itemIndex: Int,
        protectedIndices: Range<Int> = 0..<0
    ) -> Int? {
        precondition(itemIndex >= 0, "itemIndex must be non-negative")

        if let existingSlice = sliceByItem[itemIndex] {
            promoteToMostRecent(itemIndex)
            return existingSlice
        }

        if nextFreeSlice < capacity {
            let assignedSlice = nextFreeSlice
            nextFreeSlice += 1
            sliceByItem[itemIndex] = assignedSlice
            leastToMostRecentItems.append(itemIndex)
            return assignedSlice
        }

        guard
            let victimOffset = leastToMostRecentItems.firstIndex(where: {
                !protectedIndices.contains($0)
            })
        else {
            return nil
        }

        let victimItem = leastToMostRecentItems.remove(at: victimOffset)
        guard let reusedSlice = sliceByItem.removeValue(forKey: victimItem) else {
            preconditionFailure("Resident LRU item missing from slice dictionary")
        }
        sliceByItem[itemIndex] = reusedSlice
        leastToMostRecentItems.append(itemIndex)
        return reusedSlice
    }

    mutating func reset() {
        sliceByItem.removeAll()
        leastToMostRecentItems.removeAll()
        nextFreeSlice = 0
    }

    private mutating func promoteToMostRecent(_ itemIndex: Int) {
        if leastToMostRecentItems.last == itemIndex {
            return
        }
        if let existingOffset = leastToMostRecentItems.firstIndex(of: itemIndex) {
            leastToMostRecentItems.remove(at: existingOffset)
        }
        leastToMostRecentItems.append(itemIndex)
    }
}
