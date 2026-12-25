import CoreGraphics
import Testing
import os

@testable import Tintype

@Suite("Tintype Core Data Types")
struct TintypeCoreTests {
    @Test("Zoom steps sanitize input, bracket continuous pinch, and snap with velocity")
    func zoomStepsBracketingAndSnapping() {
        let steps = GridZoomSteps([9, 0, -3, 3, 5, 3, 1, 13])
        #expect(steps.values == [1, 3, 5, 9, 13])
        #expect(steps.nearestStep(to: 4) == 3)
        #expect(steps.nearestStep(to: 8) == 9)

        let width: CGFloat = 390
        let exactThree = steps.bracket(forTileSize: 130, viewportWidth: width)
        #expect(exactThree.coarseColumns == 3)
        #expect(exactThree.denseColumns == 3)
        #expect(!exactThree.isTransitioning)
        #expect(exactThree.coarseAlpha == 1)

        // Halfway between 3 cols (130pt) and 5 cols (78pt) -> 104pt
        let mid = steps.bracket(forTileSize: 104, viewportWidth: width)
        #expect(mid.coarseColumns == 3)
        #expect(mid.denseColumns == 5)
        #expect(mid.isTransitioning)
        #expect(abs(mid.progress - 0.5) < 0.0001)
        #expect(mid.coarseAlpha > 0 && mid.coarseAlpha < 1)

        // Continues seamlessly into 5..9 bracket (78pt..43.33pt) in one continuous gesture
        let denser = steps.bracket(forTileSize: 60, viewportWidth: width)
        #expect(denser.coarseColumns == 5)
        #expect(denser.denseColumns == 9)
        #expect(denser.isTransitioning)

        // Velocity nudges snap across midpoint
        #expect(steps.snapColumns(forTileSize: 110, scaleVelocity: -2.0, viewportWidth: width) == 5)
        #expect(steps.snapColumns(forTileSize: 98, scaleVelocity: 2.0, viewportWidth: width) == 3)
    }

    @Test("Flush grid layout computes visible ranges, hit-tests partial final rows, and clamps drags")
    func gridLayoutRangesAndHitTesting() {
        // 10 items in 3 columns -> 4 rows (last row has only item 9 in column 0), 100x100 tiles
        let scrolled = GridLayerLayout.scrolled(
            itemCount: 10,
            columns: 3,
            viewportWidth: 300,
            contentOffsetY: 100
        )
        #expect(scrolled.rowCount == 4)
        #expect(scrolled.contentHeight == 400)

        // Viewport 300x250 at offset 100 sees rows 1, 2, 3 -> items 3..<10 (row 0 is strictly above)
        #expect(scrolled.visibleIndexRange(in: CGSize(width: 300, height: 250)) == 3..<10)
        #expect(scrolled.visibleIndexRange(in: CGSize(width: 300, height: 150), overscanRows: 1) == 0..<10)

        // Rubber-banding completely above top returns empty visible range
        let rubberBanded = GridLayerLayout.scrolled(
            itemCount: 10,
            columns: 3,
            viewportWidth: 300,
            contentOffsetY: -300
        )
        #expect(rubberBanded.visibleIndexRange(in: CGSize(width: 300, height: 250)) == 0..<0)

        // Item 9 occupies x: 0..<100 on the last row (viewport y: 200..<300 when scrolled by 100)
        #expect(scrolled.itemIndex(at: CGPoint(x: 50, y: 250)) == 9)
        // Empty trailing slot on partial last row returns nil for tap, but clamps to last item for drag
        #expect(scrolled.itemIndex(at: CGPoint(x: 150, y: 250)) == nil)
        #expect(scrolled.clampedItemIndex(near: CGPoint(x: 350, y: 250)) == 9)
        #expect(scrolled.clampedItemIndex(near: CGPoint(x: -40, y: 10)) == 3)
    }

    @Test("Anchored pinch layers stay full-bleed on dense pass and hand off exact scroll offset")
    func anchoredPinchAndScrollHandoff() {
        let viewport = CGSize(width: 390, height: 800)
        let focal = CGPoint(x: 65, y: 320)

        // Dense 5-col layer during 3<->5 pinch at tileSize = 110 (gridWidth = 550 >= 390)
        let dense = GridLayerLayout.anchored(
            itemCount: 200,
            columns: 5,
            tileSize: 110,
            anchorIndex: 44,
            anchorViewportPoint: focal,
            viewportSize: viewport,
            clampHorizontalToViewport: true
        )
        // Must cover [0, 390] horizontally with zero left/right gutters
        #expect(dense.origin.x <= 0)
        #expect(dense.origin.x + CGFloat(dense.columns) * dense.tileSize >= viewport.width)

        // Post-pinch handoff to 5-col resting grid keeps anchorIndex at exact focal.y
        let settled = GridLayerLayout.scrolled(
            itemCount: 200,
            columns: 5,
            viewportWidth: viewport.width,
            contentOffsetY: 0
        )
        let handoffOffsetY = settled.contentOffsetY(
            keepingAnchor: 44,
            atViewportY: focal.y,
            viewportHeight: viewport.height
        )
        let handedOff = GridLayerLayout.scrolled(
            itemCount: 200,
            columns: 5,
            viewportWidth: viewport.width,
            contentOffsetY: handoffOffsetY
        )
        #expect(abs(handedOff.rect(forItemAt: 44).midY - focal.y) < 0.0001)
    }

    @Test("Drag selection sweep adds or removes across range and reverts cleanly when backing up")
    func dragSelectionSweepReversibility() {
        let source = PhotoSource<String>(
            count: 8,
            idAt: { "photo-\($0)" },
            loadThumbnail: { _, _ in nil }
        )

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
            addSweep.selection(sweepingTo: 3, in: source)
                == ["photo-0", "photo-2", "photo-3", "photo-4"]
        )

        // Starting on already-selected item 4 deselects swept range; backing up restores photo-0
        let removeSweep = DragSelectionSweep(
            initialSelection: initial,
            anchorIndex: 4,
            anchorID: source.id(at: 4)
        )
        #expect(removeSweep.selection(sweepingTo: 0, in: source) == [])
        #expect(removeSweep.selection(sweepingTo: 2, in: source) == ["photo-0"])
    }

    @Test("Texture tier selection and resident LOD fallback priority")
    func textureTierFallback() {
        #expect(TextureTier.target(forDisplayedPixelSize: 91) == .micro)
        #expect(TextureTier.target(forDisplayedPixelSize: 131) == .micro)
        #expect(TextureTier.target(forDisplayedPixelSize: 236) == .standard)
        #expect(TextureTier.target(forDisplayedPixelSize: 393) == .hero)

        let empty: TextureTierMask = []
        #expect(empty.bestAvailable(for: .standard) == nil)

        // Progressive blurry fallback when zooming in before standard finishes decoding
        let microOnly: TextureTierMask = [.micro]
        #expect(microOnly.bestAvailable(for: .standard) == .micro)

        // Free downsample if hero is already resident when zooming out to standard
        let microAndHero: TextureTierMask = [.micro, .hero]
        #expect(microAndHero.bestAvailable(for: .standard) == .hero)

        // Exact match wins when resident
        let allTiers: TextureTierMask = [.micro, .standard, .hero]
        #expect(allTiers.bestAvailable(for: .standard) == .standard)
    }

    @Test("PreheatWindowTracker diffs scroll windows and stops old pixelSize on zoom tier change")
    func preheatWindowDiffingAndSourceForwarding() async {
        struct RecordedDelta: Equatable {
            let stoppedRanges: [Range<Int>]?
            let stoppedPixelSize: Int?
            let startedRanges: [Range<Int>]?
            let startedPixelSize: Int?
        }

        var tracker = PreheatWindowTracker()
        let recordedDeltas = OSAllocatedUnfairLock(initialState: [RecordedDelta]())

        let source = PhotoSource<Int>(
            count: 100,
            idAt: { $0 },
            loadThumbnail: { _, _ in nil },
            preheat: { delta in
                recordedDeltas.withLock {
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
        )

        let first = tracker.update(window: 0..<30, pixelSize: 128, itemCount: source.count)
        source.applyPreheat(first)

        // Scroll down with overlap: stops 0..<10, starts 30..<45 at 128px
        let scrolled = tracker.update(window: 10..<45, pixelSize: 128, itemCount: source.count)
        source.applyPreheat(scrolled)

        // Repeat identical window: empty delta, not forwarded
        let unchanged = tracker.update(window: 10..<45, pixelSize: 128, itemCount: source.count)
        source.applyPreheat(unchanged)

        // Pinch zoom changes target pixelSize to 256: stops 10..<45 at OLD 128px, starts 15..<25 at NEW 256px
        let zoomed = tracker.update(window: 15..<25, pixelSize: 256, itemCount: source.count)
        source.applyPreheat(zoomed)

        #expect(
            recordedDeltas.withLock { $0 } == [
                RecordedDelta(
                    stoppedRanges: nil,
                    stoppedPixelSize: nil,
                    startedRanges: [0..<30],
                    startedPixelSize: 128
                ),
                RecordedDelta(
                    stoppedRanges: [0..<10],
                    stoppedPixelSize: 128,
                    startedRanges: [30..<45],
                    startedPixelSize: 128
                ),
                RecordedDelta(
                    stoppedRanges: [10..<45],
                    stoppedPixelSize: 128,
                    startedRanges: [15..<25],
                    startedPixelSize: 256
                ),
            ]
        )

        // Out-of-bounds thumbnail requests safely return nil without invoking loader
        #expect(await source.loadThumbnail(at: -1, pixelSize: 128) == nil)
        #expect(await source.loadThumbnail(at: 100, pixelSize: 128) == nil)
        #expect(await source.loadThumbnail(at: 0, pixelSize: 0) == nil)
    }
}
