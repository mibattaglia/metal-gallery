import CoreGraphics

@MainActor
final class GridTextureCoordinator<ID: Hashable & Sendable> {
    private struct ActiveLoad: Sendable {
        let id: UInt64
        let task: Task<Void, Never>
    }

    private struct ViewportSnapshot {
        let columns: Int
        let viewportWidth: CGFloat
        let contentOffsetY: CGFloat
        let viewportHeight: CGFloat
    }

    nonisolated private static var defaultMaxConcurrentLoads: Int { 6 }
    nonisolated private static var preheatOverscanRows: Int { 4 }

    let renderer: GridRenderer
    let maxConcurrentLoads: Int
    var onNeedsDisplay: (() -> Void)?
    var onSourceChange: ((PhotoSourceChange<ID>) -> Void)?

    private(set) var source: any PhotoSource<ID>
    private var sliceCache: TextureSliceCache<ID>
    private var preheatTracker = PreheatWindowTracker()
    private var activeLoads: [ID: ActiveLoad] = [:]
    private var failedIDs: Set<ID> = []
    private var nextTaskID: UInt64 = 0
    private var visibleRange: Range<Int> = 0..<0
    private var preheatRange: Range<Int> = 0..<0
    private var visibleIDs: Set<ID> = []
    private var preheatIDs: Set<ID> = []
    private var lastViewport: ViewportSnapshot?
    private var observationTask: Task<Void, Never>?

    init(
        source: any PhotoSource<ID>,
        renderer: GridRenderer,
        maxConcurrentLoads: Int = GridTextureCoordinator.defaultMaxConcurrentLoads
    ) {
        precondition(maxConcurrentLoads >= 1, "maxConcurrentLoads must be positive")
        self.source = source
        self.renderer = renderer
        self.maxConcurrentLoads = maxConcurrentLoads
        self.sliceCache = TextureSliceCache(capacity: renderer.sliceCapacity)

        if let observing = source as? any ObservingPhotoSource<ID> {
            let stream = observing.makeChangeStream()
            observationTask = Task { [weak self] in
                for await change in stream {
                    guard let self else { break }
                    self.applySourceChange(change)
                }
            }
        }
    }

    deinit {
        observationTask?.cancel()
        for activeLoad in activeLoads.values {
            activeLoad.task.cancel()
        }
    }

    func slice(for id: ID) -> Int? {
        sliceCache.slice(for: id)
    }

    func slice(forItemAt index: Int) -> Int? {
        guard index >= 0, index < source.count else { return nil }
        return sliceCache.slice(for: source.id(at: index))
    }

    func purgeCache() {
        cancelAllLoads()
        let stopDelta = preheatTracker.reset()
        forwardPreheat(stopDelta, to: source)
        sliceCache.reset()
        renderer.releaseTexture()
        failedIDs.removeAll()
        visibleRange = 0..<0
        preheatRange = 0..<0
        visibleIDs.removeAll()
        preheatIDs.removeAll()
        lastViewport = nil
    }

    func updateViewport(
        layout: GridLayout,
        viewportHeight: CGFloat
    ) {
        lastViewport = ViewportSnapshot(
            columns: layout.columns,
            viewportWidth: CGFloat(layout.columns) * layout.tileSize,
            contentOffsetY: -layout.originY,
            viewportHeight: viewportHeight
        )

        let itemCount = min(layout.itemCount, source.count)
        let rawVisible = layout.visibleIndexRange(viewportHeight: viewportHeight, overscanRows: 0)
        let rawPreheat = layout.visibleIndexRange(
            viewportHeight: viewportHeight,
            overscanRows: Self.preheatOverscanRows
        )
        visibleRange = Self.clampRange(rawVisible, limit: itemCount)
        preheatRange = Self.clampRange(rawPreheat, limit: itemCount)

        let delta = preheatTracker.update(
            window: preheatRange,
            pixelSize: ThumbnailRasterizer.tilePixelSize,
            itemCount: itemCount
        )
        forwardPreheat(delta, to: source)

        var nextVisibleIDs = Set<ID>(minimumCapacity: visibleRange.count)
        for index in visibleRange {
            let id = source.id(at: index)
            nextVisibleIDs.insert(id)
            if sliceCache.slice(for: id) != nil {
                sliceCache.markUsed(id)
            }
        }
        visibleIDs = nextVisibleIDs

        var nextPreheatIDs = Set<ID>(minimumCapacity: preheatRange.count)
        for index in preheatRange {
            nextPreheatIDs.insert(source.id(at: index))
        }
        preheatIDs = nextPreheatIDs

        for (id, activeLoad) in activeLoads where !preheatIDs.contains(id) {
            activeLoad.task.cancel()
            activeLoads.removeValue(forKey: id)
        }
        if !failedIDs.isEmpty {
            failedIDs.formIntersection(preheatIDs)
        }

        schedulePendingLoads()
    }

    private func applySourceChange(_ change: PhotoSourceChange<ID>) {
        let stopDelta = preheatTracker.reset()
        forwardPreheat(stopDelta, to: source)

        source = change.updatedSource

        if change.requiresFullReload {
            cancelAllLoads()
            sliceCache.reset()
            failedIDs.removeAll()
        } else {
            for id in change.removedIDs.union(change.invalidatedIDs) {
                if let activeLoad = activeLoads.removeValue(forKey: id) {
                    activeLoad.task.cancel()
                }
                sliceCache.removeSlice(for: id)
                failedIDs.remove(id)
            }
        }

        if let onSourceChange {
            onSourceChange(change)
        } else if let lastViewport {
            let updatedLayout = GridLayout(
                itemCount: source.count,
                columns: lastViewport.columns,
                viewportWidth: lastViewport.viewportWidth,
                contentOffsetY: lastViewport.contentOffsetY
            )
            updateViewport(layout: updatedLayout, viewportHeight: lastViewport.viewportHeight)
            onNeedsDisplay?()
        }
    }

    private func schedulePendingLoads() {
        guard
            activeLoads.count < maxConcurrentLoads,
            sliceCache.hasAvailableSlice(protectedIDs: visibleIDs)
        else {
            return
        }

        for index in visibleRange {
            let id = source.id(at: index)
            guard needsLoad(for: id) else { continue }
            startLoad(for: id, at: index)
            if activeLoads.count >= maxConcurrentLoads {
                return
            }
        }

        for index in preheatRange where !visibleRange.contains(index) {
            let id = source.id(at: index)
            guard needsLoad(for: id) else { continue }
            startLoad(for: id, at: index)
            if activeLoads.count >= maxConcurrentLoads {
                return
            }
        }
    }

    private func needsLoad(for id: ID) -> Bool {
        sliceCache.slice(for: id) == nil
            && activeLoads[id] == nil
            && !failedIDs.contains(id)
    }

    private func startLoad(for id: ID, at index: Int) {
        nextTaskID &+= 1
        let taskID = nextTaskID
        let currentSource = source

        let task = Task { [weak self] in
            let tileBytes = await ThumbnailRasterizer.loadAndRasterize(
                from: currentSource,
                index: index
            )
            self?.handleCompletedLoad(
                id: id,
                taskID: taskID,
                wasCancelled: Task.isCancelled,
                tileBytes: tileBytes
            )
        }
        activeLoads[id] = ActiveLoad(id: taskID, task: task)
    }

    private func handleCompletedLoad(
        id: ID,
        taskID: UInt64,
        wasCancelled: Bool,
        tileBytes: [UInt8]?
    ) {
        guard activeLoads[id]?.id == taskID else { return }
        activeLoads.removeValue(forKey: id)

        if !wasCancelled, preheatIDs.contains(id) {
            if let tileBytes {
                if let slice = sliceCache.acquireSlice(for: id, protectedIDs: visibleIDs) {
                    renderer.uploadTile(tileBytes, toSlice: slice)
                    onNeedsDisplay?()
                }
            } else {
                failedIDs.insert(id)
            }
        }

        schedulePendingLoads()
    }

    private func cancelAllLoads() {
        for activeLoad in activeLoads.values {
            activeLoad.task.cancel()
        }
        activeLoads.removeAll()
    }

    private func forwardPreheat(
        _ delta: PreheatWindowTracker.Delta,
        to targetSource: any PhotoSource<ID>
    ) {
        guard !delta.isEmpty, let preheatable = targetSource as? any PreheatablePhotoSource else {
            return
        }
        preheatable.applyPreheat(delta)
    }

    private static func clampRange(_ range: Range<Int>, limit: Int) -> Range<Int> {
        guard limit > 0, !range.isEmpty else { return 0..<0 }
        let lower = min(max(0, range.lowerBound), limit)
        let upper = min(max(lower, range.upperBound), limit)
        return lower < upper ? (lower..<upper) : (0..<0)
    }
}
