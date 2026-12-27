import CoreGraphics
import Photos
import Testing
import os

@testable import MetalGallery

@Suite("MetalGallery Core Data Types")
struct MetalGalleryCoreTests {
    private struct StringPhotoSource: PhotoSource {
        let count: Int

        func id(at index: Int) -> String {
            "photo-\(index)"
        }

        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
            nil
        }
    }

    private struct RecordingPreheatSource: PreheatablePhotoSource {
        struct RecordedDelta: Equatable {
            let stoppedRanges: [Range<Int>]?
            let stoppedPixelSize: Int?
            let startedRanges: [Range<Int>]?
            let startedPixelSize: Int?
        }

        let count: Int
        let deltas = OSAllocatedUnfairLock(initialState: [RecordedDelta]())

        func id(at index: Int) -> Int {
            index
        }

        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
            nil
        }

        func applyPreheat(_ delta: PreheatWindowTracker.Delta) {
            guard !delta.isEmpty else { return }
            deltas.withLock {
                $0.append(
                    RecordedDelta(
                        stoppedRanges: delta.stopped?.ranges,
                        stoppedPixelSize: delta.stopped?.pixelSize,
                        startedRanges: delta.started?.ranges,
                        startedPixelSize: delta.started?.pixelSize
                    )
                )
            }
        }
    }

    @Test("GridLayout defaults to 4 columns and handles empty or zero-width viewports safely")
    func gridLayoutDefaultsAndZeroWidth() {
        let layout = GridLayout(itemCount: 10, viewportWidth: 400)
        #expect(GridLayout.defaultColumns == 4)
        #expect(layout.columns == 4)
        #expect(layout.tileSize == 100)
        #expect(layout.rowCount == 3)
        #expect(layout.contentHeight == 300)
        #expect(layout.rect(forItemAt: 0) == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(layout.rect(forItemAt: 9) == CGRect(x: 100, y: 200, width: 100, height: 100))

        // Zero-width viewport occurs before UIKit's first layout pass and stays safe at runtime
        let zeroWidth = GridLayout(itemCount: 10, viewportWidth: 0)
        #expect(zeroWidth.tileSize == 0)
        #expect(zeroWidth.visibleIndexRange(viewportHeight: 300) == 0..<0)
        #expect(zeroWidth.itemIndex(at: CGPoint(x: 10, y: 10)) == nil)
        #expect(zeroWidth.clampedItemIndex(near: CGPoint(x: 10, y: 10)) == nil)
    }

    @Test("Flush grid layout computes visible ranges, hit-tests partial final rows, and clamps drags")
    func gridLayoutRangesAndHitTesting() {
        // 10 items in 4 columns -> 3 rows (last row has items 8 and 9 in columns 0 and 1), 100x100 tiles
        let scrolled = GridLayout(
            itemCount: 10,
            viewportWidth: 400,
            contentOffsetY: 100
        )
        #expect(scrolled.rowCount == 3)
        #expect(scrolled.contentHeight == 300)

        // Viewport height 150 at offset 100 sees rows 1 and 2 -> items 4..<10 (row 0 is strictly above)
        #expect(scrolled.visibleIndexRange(viewportHeight: 150) == 4..<10)
        #expect(scrolled.visibleIndexRange(viewportHeight: 150, overscanRows: 1) == 0..<10)

        // Rubber-banding completely above top or below bottom returns empty visible range
        let rubberBandedTop = GridLayout(
            itemCount: 10,
            viewportWidth: 400,
            contentOffsetY: -300
        )
        #expect(rubberBandedTop.visibleIndexRange(viewportHeight: 250) == 0..<0)

        let rubberBandedBottom = GridLayout(
            itemCount: 10,
            viewportWidth: 400,
            contentOffsetY: 400
        )
        #expect(rubberBandedBottom.visibleIndexRange(viewportHeight: 250) == 0..<0)

        // Item 9 occupies x: 100..<200 on row 2 (viewport y: 100..<200 when scrolled by 100)
        #expect(scrolled.itemIndex(at: CGPoint(x: 150, y: 150)) == 9)
        // Empty trailing slot on partial last row returns nil for tap, but clamps to last item for drag
        #expect(scrolled.itemIndex(at: CGPoint(x: 250, y: 150)) == nil)
        #expect(scrolled.clampedItemIndex(near: CGPoint(x: 450, y: 150)) == 9)
        #expect(scrolled.clampedItemIndex(near: CGPoint(x: -40, y: 10)) == 4)

        // Top inset shifts row 0 down into the viewport
        let inset = GridLayout(
            itemCount: 10,
            viewportWidth: 400,
            contentOffsetY: 0,
            topInset: 50
        )
        #expect(inset.rect(forItemAt: 0) == CGRect(x: 0, y: 50, width: 100, height: 100))
        #expect(inset.itemIndex(at: CGPoint(x: 50, y: 25)) == nil)
        #expect(inset.itemIndex(at: CGPoint(x: 50, y: 75)) == 0)
    }

    @Test("Drag selection sweep works with generic and existential PhotoSource and reverts cleanly")
    func dragSelectionSweepReversibility() {
        let source = StringPhotoSource(count: 8)
        let existentialSource: any PhotoSource<String> = source

        let initial: Set<String> = ["photo-0", "photo-4"]
        #expect(GridSelection.toggling("photo-4", in: initial) == ["photo-0"])
        #expect(GridSelection.toggling("photo-2", in: initial) == ["photo-0", "photo-2", "photo-4"])

        // Starting on unselected item 2 selects swept range; backing up from 5 to 3 preserves pre-selected photo-4!
        let addSweep = DragSelectionSweep(
            initialSelection: initial,
            anchorIndex: 2,
            anchorID: source.id(at: 2)
        )
        #expect(
            addSweep.selection(sweepingTo: 5, in: source)
                == ["photo-0", "photo-2", "photo-3", "photo-4", "photo-5"]
        )
        #expect(
            addSweep.selection(sweepingTo: 3, in: existentialSource)
                == ["photo-0", "photo-2", "photo-3", "photo-4"]
        )

        // Starting on already-selected item 4 deselects swept range; backing up restores photo-0
        let removeSweep = DragSelectionSweep(
            initialSelection: initial,
            anchorIndex: 4,
            anchorID: existentialSource.id(at: 4)
        )
        #expect(removeSweep.selection(sweepingTo: 0, in: source) == [])
        #expect(removeSweep.selection(sweepingTo: 2, in: existentialSource) == ["photo-0"])
    }

    @Test("PreheatWindowTracker diffs scroll windows and stops old pixelSize on viewport resize")
    func preheatWindowDiffingAndSourceForwarding() {
        var tracker = PreheatWindowTracker()
        let source = RecordingPreheatSource(count: 100)

        let first = tracker.update(window: 0..<30, pixelSize: 196, itemCount: source.count)
        source.applyPreheat(first)

        // Scroll down with overlap: stops 0..<10, starts 30..<45 at 196px
        let scrolled = tracker.update(window: 10..<45, pixelSize: 196, itemCount: source.count)
        source.applyPreheat(scrolled)

        // Repeat identical window: empty delta, not forwarded
        let unchanged = tracker.update(window: 10..<45, pixelSize: 196, itemCount: source.count)
        source.applyPreheat(unchanged)

        // Viewport resize changes target pixelSize to 256: stops 10..<45 at OLD 196px, starts 15..<25 at NEW 256px
        let resized = tracker.update(window: 15..<25, pixelSize: 256, itemCount: source.count)
        source.applyPreheat(resized)

        // Clearing the window stops the active preheat range
        let cleared = tracker.reset()
        source.applyPreheat(cleared)

        #expect(
            source.deltas.withLock { $0 } == [
                RecordingPreheatSource.RecordedDelta(
                    stoppedRanges: nil,
                    stoppedPixelSize: nil,
                    startedRanges: [0..<30],
                    startedPixelSize: 196
                ),
                RecordingPreheatSource.RecordedDelta(
                    stoppedRanges: [0..<10],
                    stoppedPixelSize: 196,
                    startedRanges: [30..<45],
                    startedPixelSize: 196
                ),
                RecordingPreheatSource.RecordedDelta(
                    stoppedRanges: [10..<45],
                    stoppedPixelSize: 196,
                    startedRanges: [15..<25],
                    startedPixelSize: 256
                ),
                RecordingPreheatSource.RecordedDelta(
                    stoppedRanges: [15..<25],
                    stoppedPixelSize: 256,
                    startedRanges: nil,
                    startedPixelSize: nil
                ),
            ]
        )
    }

    @Test("PhotosPhotoSource supports static member lookup in generic and existential contexts and guards bounds")
    func photosPhotoSourceStaticLookupAndBounds() async {
        func countGeneric(_ source: some PhotoSource<String>) -> Int {
            source.count
        }

        func countExistential(_ source: any PhotoSource<String>) -> Int {
            source.count
        }

        let emptyFetchResult = PHFetchResult<PHAsset>()
        #expect(countGeneric(.photos()) >= 0)
        #expect(countExistential(.photos()) >= 0)
        #expect(countGeneric(.photos(emptyFetchResult)) == 0)
        #expect(countExistential(.photos(emptyFetchResult)) == 0)

        let defaultExistential: any PhotoSource<String> = .photos()
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != .authorized && status != .limited {
            #expect(defaultExistential.count == 0)
        }
        #expect(await defaultExistential.loadThumbnail(at: -1, pixelSize: 196) == nil)
        #expect(await defaultExistential.loadThumbnail(at: defaultExistential.count, pixelSize: 196) == nil)

        let uninitialized = PhotosPhotoSource(fetchResult: nil, requestsAuthorizationIfNeeded: false)
        #expect(uninitialized.count == 0)
        #expect(await uninitialized.loadThumbnail(at: 0, pixelSize: 196) == nil)
        var preheatTracker = PreheatWindowTracker()
        uninitialized.applyPreheat(
            preheatTracker.update(window: 0..<4, pixelSize: 196, itemCount: 4)
        )
        var yieldedChanges = 0
        for await _ in uninitialized.makeChangeStream() {
            yieldedChanges += 1
        }
        #expect(yieldedChanges == 0)

        let fetchedSource = PhotosPhotoSource(fetchResult: emptyFetchResult)
        let streamTask = Task {
            var count = 0
            for await _ in fetchedSource.makeChangeStream() {
                count += 1
            }
            return count
        }
        if status == .authorized || status == .limited {
            streamTask.cancel()
        }
        #expect(await streamTask.value == 0)

        let existential: any PhotoSource<String> = .photos(emptyFetchResult)
        #expect(await existential.loadThumbnail(at: -1, pixelSize: 196) == nil)
        #expect(await existential.loadThumbnail(at: 0, pixelSize: 196) == nil)
        #expect(await existential.loadThumbnail(at: 0, pixelSize: 0) == nil)
    }
}
