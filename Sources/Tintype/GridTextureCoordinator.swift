import CoreGraphics

@MainActor
final class GridTextureCoordinator<ID: Hashable & Sendable> {
    private struct ActiveLoad {
        let id: UInt64
        let task: Task<Void, Never>
    }

    nonisolated private static var defaultMaxConcurrentLoads: Int { 6 }
    nonisolated private static var preheatOverscanRows: Int { 4 }

    let renderer: GridRenderer
    let maxConcurrentLoads: Int
    private(set) var source: any PhotoSource<ID>
    var onNeedsDisplay: (() -> Void)?

    private var sliceCache: TextureSliceCache
    private var preheatTracker = PreheatWindowTracker()
    private var activeLoads: [Int: ActiveLoad] = [:]
    private var failedIndices: Set<Int> = []
    private var nextTaskID: UInt64 = 0
    private var visibleRange: Range<Int> = 0..<0
    private var preheatRange: Range<Int> = 0..<0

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
    }

    var activeLoadCount: Int {
        activeLoads.count
    }

    func slice(for itemIndex: Int) -> Int? {
        sliceCache.slice(for: itemIndex)
    }

    func setSource(_ newSource: any PhotoSource<ID>) {
        cancelAllLoads()
        let stopDelta = preheatTracker.reset()
        forwardPreheat(stopDelta, to: source)
        sliceCache.reset()
        renderer.clearPendingUploads()
        failedIndices.removeAll()
        visibleRange = 0..<0
        preheatRange = 0..<0
        source = newSource
    }

    func purgeCache() {
        cancelAllLoads()
        let stopDelta = preheatTracker.reset()
        forwardPreheat(stopDelta, to: source)
        sliceCache.reset()
        renderer.clearPendingUploads()
        failedIndices.removeAll()
        visibleRange = 0..<0
        preheatRange = 0..<0
    }

    func updateViewport(
        layout: GridLayout,
        viewportHeight: CGFloat
    ) {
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
            pixelSize: renderer.tilePixelSize,
            itemCount: itemCount
        )
        forwardPreheat(delta, to: source)

        for index in visibleRange where sliceCache.slice(for: index) != nil {
            sliceCache.markUsed(itemIndex: index)
        }

        for (index, activeLoad) in activeLoads where !preheatRange.contains(index) {
            activeLoad.task.cancel()
            activeLoads.removeValue(forKey: index)
        }
        if !failedIndices.isEmpty {
            failedIndices = failedIndices.filter { preheatRange.contains($0) }
        }

        schedulePendingLoads()
    }

    private func schedulePendingLoads() {
        guard
            activeLoads.count < maxConcurrentLoads,
            sliceCache.hasAvailableSlice(protectedIndices: visibleRange)
        else {
            return
        }

        for index in visibleRange where needsLoad(for: index) {
            startLoad(for: index)
            if activeLoads.count >= maxConcurrentLoads {
                return
            }
        }

        for index in preheatRange where !visibleRange.contains(index) && needsLoad(for: index) {
            startLoad(for: index)
            if activeLoads.count >= maxConcurrentLoads {
                return
            }
        }
    }

    private func needsLoad(for index: Int) -> Bool {
        sliceCache.slice(for: index) == nil
            && activeLoads[index] == nil
            && !failedIndices.contains(index)
    }

    private func startLoad(for index: Int) {
        nextTaskID &+= 1
        let taskID = nextTaskID
        let currentSource = source
        let tilePixelSize = renderer.tilePixelSize
        let device = renderer.device

        let task = Task { [weak self] in
            let stagingTile = await ThumbnailRasterizer.loadAndRasterize(
                from: currentSource,
                index: index,
                tilePixelSize: tilePixelSize,
                device: device
            )
            self?.handleCompletedLoad(
                index: index,
                taskID: taskID,
                wasCancelled: Task.isCancelled,
                stagingTile: stagingTile
            )
        }
        activeLoads[index] = ActiveLoad(id: taskID, task: task)
    }

    private func handleCompletedLoad(
        index: Int,
        taskID: UInt64,
        wasCancelled: Bool,
        stagingTile: ThumbnailRasterizer.StagingTile?
    ) {
        guard activeLoads[index]?.id == taskID else { return }
        activeLoads.removeValue(forKey: index)

        if !wasCancelled, preheatRange.contains(index) {
            if let stagingTile {
                if let slice = sliceCache.acquireSlice(for: index, protectedIndices: visibleRange) {
                    renderer.enqueueUpload(stagingTile, toSlice: slice)
                    onNeedsDisplay?()
                }
            } else {
                failedIndices.insert(index)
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
