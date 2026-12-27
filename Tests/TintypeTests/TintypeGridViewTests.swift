#if canImport(UIKit)
    import CoreGraphics
    import Testing
    import UIKit

    @testable import Tintype

    private struct ObservingStubPhotoSource: ObservingPhotoSource {
        private static let thumbnail: CGImage? = UIGraphicsImageRenderer(
            size: CGSize(width: 2, height: 2)
        ).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }.cgImage

        let ids: [String]
        let stream: AsyncStream<PhotoSourceChange<String>>

        var count: Int { ids.count }
        func id(at index: Int) -> String { ids[index] }
        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? { Self.thumbnail }
        func makeChangeStream() -> AsyncStream<PhotoSourceChange<String>> { stream }
    }

    @Suite("Tintype UIKit Grid View", .serialized)
    @MainActor
    struct TintypeGridViewTests {
        private struct StubPhotoSource: PhotoSource {
            private static let thumbnail: CGImage? = UIGraphicsImageRenderer(
                size: CGSize(width: 2, height: 2)
            ).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            }.cgImage

            let count: Int
            func id(at index: Int) -> String { "photo-\(index)" }
            func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? { Self.thumbnail }
        }

        @Test("Layout computes 4-column contentSize and resolves viewport taps across scroll and insets")
        func layoutAndTapHitTesting() {
            let view = TintypeGridView(
                source: StubPhotoSource(count: 10),
                frame: CGRect(x: 0, y: 0, width: 400, height: 250)
            )
            view.layoutIfNeeded()
            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 300))

            var tapped: [(Int, String)] = []
            view.onTap = { tapped.append(($0, $1)) }

            view.handleTap(at: CGPoint(x: 50, y: 50))
            #expect(tapped.last?.0 == 0 && tapped.last?.1 == "photo-0")

            // Scroll down by 100pt: row 2 (items 8 and 9 + two empty slots) sits at viewport y 100..<200.
            view.scrollView.contentOffset = CGPoint(x: 0, y: 100)
            view.handleTap(at: CGPoint(x: 150, y: 150))
            #expect(tapped.count == 2 && tapped.last?.0 == 9 && tapped.last?.1 == "photo-9")
            view.handleTap(at: CGPoint(x: 250, y: 150))
            #expect(tapped.count == 2)

            // Top inset rest offset (-50) shifts row 0 down to viewport y 50..<150.
            view.scrollView.contentOffset = CGPoint(x: 0, y: -50)
            view.handleTap(at: CGPoint(x: 50, y: 25))
            #expect(tapped.count == 2)
            view.handleTap(at: CGPoint(x: 50, y: 75))
            #expect(tapped.count == 3 && tapped.last?.0 == 0)
        }

        @Test("Multi-select toggles on tap and sweeps/reverts selection during horizontal drag")
        func multiSelectTapAndDragSweep() {
            let view = TintypeGridView(
                source: StubPhotoSource(count: 10),
                frame: CGRect(x: 0, y: 0, width: 400, height: 250)
            )
            view.layoutIfNeeded()

            var tapCount = 0
            var selectionHistory: [Set<String>] = []
            view.onTap = { _, _ in tapCount += 1 }
            view.onSelectionChange = { selectionHistory.append($0) }
            view.isMultiSelectEnabled = true

            view.handleTap(at: CGPoint(x: 50, y: 50))
            #expect(tapCount == 0 && view.selectedIDs == ["photo-0"])
            #expect(selectionHistory.last == ["photo-0"])

            view.handleDragSelect(state: .began, at: CGPoint(x: 150, y: 50))
            #expect(view.selectedIDs == ["photo-0", "photo-1"])
            view.handleDragSelect(state: .changed, at: CGPoint(x: 350, y: 50))
            #expect(view.selectedIDs == ["photo-0", "photo-1", "photo-2", "photo-3"])
            view.handleDragSelect(state: .changed, at: CGPoint(x: 250, y: 50))
            #expect(view.selectedIDs == ["photo-0", "photo-1", "photo-2"])
            view.handleDragSelect(state: .ended, at: CGPoint(x: 250, y: 50))
            #expect(selectionHistory.last == ["photo-0", "photo-1", "photo-2"])
        }

        @Test("Edge auto-scroll during drag-select extends sweep downward and reverts upward")
        func dragSelectEdgeAutoScroll() {
            let view = TintypeGridView(
                source: StubPhotoSource(count: 40),
                frame: CGRect(x: 0, y: 0, width: 400, height: 250)
            )
            view.layoutIfNeeded()
            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 1000))
            #expect(view.autoScrollVelocity(at: CGPoint(x: 200, y: 125)) == 0)
            #expect(view.autoScrollVelocity(at: CGPoint(x: 200, y: 245)) > 0)
            #expect(view.autoScrollVelocity(at: CGPoint(x: 200, y: 5)) < 0)

            var selectionHistory: [Set<String>] = []
            view.onSelectionChange = { selectionHistory.append($0) }
            view.isMultiSelectEnabled = true

            view.handleDragSelect(state: .began, at: CGPoint(x: 50, y: 50))
            #expect(view.selectedIDs == ["photo-0"])

            view.handleDragSelect(state: .changed, at: CGPoint(x: 350, y: 245))
            #expect(view.selectedIDs == Set((0...11).map { "photo-\($0)" }))

            view.stepAutoScroll(dt: 0.25)
            let firstStepOffsetY = view.scrollView.contentOffset.y
            #expect(firstStepOffsetY > 0)
            #expect(view.selectedIDs == Set((0...15).map { "photo-\($0)" }))

            view.stepAutoScroll(dt: 0.25)
            let secondStepOffsetY = view.scrollView.contentOffset.y
            #expect(secondStepOffsetY > firstStepOffsetY)
            #expect(view.selectedIDs == Set((0...23).map { "photo-\($0)" }))

            view.handleDragSelect(state: .changed, at: CGPoint(x: 350, y: 5))
            #expect(view.selectedIDs == Set((0...15).map { "photo-\($0)" }))

            view.stepAutoScroll(dt: 0.25)
            #expect(view.scrollView.contentOffset.y < secondStepOffsetY)
            #expect(view.selectedIDs == Set((0...7).map { "photo-\($0)" }))

            view.stepAutoScroll(dt: 0.25)
            #expect(view.scrollView.contentOffset.y == 0)
            #expect(view.selectedIDs == Set((0...3).map { "photo-\($0)" }))
            #expect(selectionHistory.last == view.selectedIDs)

            view.handleDragSelect(state: .ended, at: CGPoint(x: 350, y: 5))
        }

        private func waitForSliceZero(
            on coordinator: GridTextureCoordinator<String>,
            trigger: () -> Void
        ) async {
            let previousOnNeedsDisplay = coordinator.onNeedsDisplay
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumed = false
                coordinator.onNeedsDisplay = { [weak coordinator] in
                    previousOnNeedsDisplay?()
                    guard !resumed, coordinator?.slice(forItemAt: 0) != nil else { return }
                    resumed = true
                    coordinator?.onNeedsDisplay = previousOnNeedsDisplay
                    continuation.resume()
                }
                trigger()
            }
        }

        @Test("Memory warning purges off-window texture and reloads active mounted grid")
        func memoryWarningPurgesCachedSlices() async throws {
            let view = TintypeGridView(source: StubPhotoSource(count: 4))
            let coordinator = try #require(view.coordinator)

            await waitForSliceZero(on: coordinator) {
                view.frame = CGRect(x: 0, y: 0, width: 400, height: 250)
                view.layoutIfNeeded()
            }

            #expect(coordinator.slice(forItemAt: 0) != nil)
            #expect(coordinator.renderer.hasAllocatedTexture)
            NotificationCenter.default.post(
                name: UIApplication.didReceiveMemoryWarningNotification,
                object: nil
            )
            #expect(coordinator.slice(forItemAt: 0) == nil)
            #expect(!coordinator.renderer.hasAllocatedTexture)

            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 250))
            await waitForSliceZero(on: coordinator) {
                window.addSubview(view)
            }
            #expect(coordinator.slice(forItemAt: 0) != nil)
            #expect(coordinator.renderer.hasAllocatedTexture)

            await waitForSliceZero(on: coordinator) {
                NotificationCenter.default.post(
                    name: UIApplication.didReceiveMemoryWarningNotification,
                    object: nil
                )
                #expect(coordinator.slice(forItemAt: 0) == nil)
                #expect(!coordinator.renderer.hasAllocatedTexture)
            }
            #expect(coordinator.slice(forItemAt: 0) != nil)
            #expect(coordinator.renderer.hasAllocatedTexture)
            view.removeFromSuperview()
        }

        @Test("Backgrounding releases GPU texture and foregrounding reloads visible slices")
        func backgroundPurgesTextureAndForegroundReloads() async throws {
            let view = TintypeGridView(source: StubPhotoSource(count: 4))
            let coordinator = try #require(view.coordinator)

            await waitForSliceZero(on: coordinator) {
                view.frame = CGRect(x: 0, y: 0, width: 400, height: 250)
                view.layoutIfNeeded()
            }

            #expect(coordinator.slice(forItemAt: 0) != nil)
            #expect(coordinator.renderer.hasAllocatedTexture)

            NotificationCenter.default.post(
                name: UIApplication.didEnterBackgroundNotification,
                object: nil
            )
            #expect(coordinator.slice(forItemAt: 0) == nil)
            #expect(!coordinator.renderer.hasAllocatedTexture)

            await waitForSliceZero(on: coordinator) {
                NotificationCenter.default.post(
                    name: UIApplication.willEnterForegroundNotification,
                    object: nil
                )
            }
            #expect(coordinator.slice(forItemAt: 0) != nil)
            #expect(coordinator.renderer.hasAllocatedTexture)
        }

        @Test(
            "ObservingPhotoSource changes prune deleted selections, update contentSize, and preserve or clamp scroll offset"
        )
        func observingPhotoSourceReconcilesSelectionAndScrollOffset() async throws {
            let (stream, changeContinuation) = AsyncStream<PhotoSourceChange<String>>.makeStream()
            let initialIDs = (0..<40).map { "photo-\($0)" }
            let view = TintypeGridView(
                source: ObservingStubPhotoSource(ids: initialIDs, stream: stream),
                frame: CGRect(x: 0, y: 0, width: 400, height: 250)
            )
            view.layoutIfNeeded()
            let coordinator = try #require(view.coordinator)

            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 1000))
            view.selectedIDs = ["photo-1", "photo-5", "photo-30"]
            view.scrollView.contentOffset = CGPoint(x: 0, y: 200)

            var selectionHistory: [Set<String>] = []
            view.onSelectionChange = { selectionHistory.append($0) }

            func emit(_ change: PhotoSourceChange<String>) async {
                let previousOnSourceChange = coordinator.onSourceChange
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    coordinator.onSourceChange = { received in
                        previousOnSourceChange?(received)
                        coordinator.onSourceChange = previousOnSourceChange
                        continuation.resume()
                    }
                    changeContinuation.yield(change)
                }
            }

            // Remove 16 items (including selected "photo-1"); 24 items -> 6 rows -> 600pt height (maxOffsetY = 350).
            let phase1Removed = Set((0..<17).map { "photo-\($0)" }).subtracting(["photo-5"])
            let phase1IDs = initialIDs.filter { !phase1Removed.contains($0) }
            await emit(
                PhotoSourceChange(
                    updatedSource: ObservingStubPhotoSource(ids: phase1IDs, stream: stream),
                    removedIDs: phase1Removed
                )
            )

            #expect(view.selectedIDs == ["photo-5", "photo-30"])
            #expect(selectionHistory == [["photo-5", "photo-30"]])
            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 600))
            #expect(view.scrollView.contentOffset.y == 200)

            var tappedID: String?
            view.onTap = { _, id in tappedID = id }
            view.handleTap(at: CGPoint(x: 50, y: 50))
            #expect(tappedID == phase1IDs[8])

            // Scroll near bottom (340 <= 350), then delete 12 more items -> 12 items -> 300pt height (maxOffsetY = 50).
            view.scrollView.contentOffset = CGPoint(x: 0, y: 340)
            let phase2IDs = Array(phase1IDs.suffix(12))
            let phase2Removed = Set(phase1IDs.prefix(12))
            await emit(
                PhotoSourceChange(
                    updatedSource: ObservingStubPhotoSource(ids: phase2IDs, stream: stream),
                    removedIDs: phase2Removed
                )
            )

            #expect(view.selectedIDs == ["photo-30"])
            #expect(selectionHistory.last == ["photo-30"])
            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 300))
            #expect(view.scrollView.contentOffset.y == 50)

            // Full reload shrinking to 4 items (100pt height < 250pt viewport) prunes missing selections and clamps to 0.
            let phase3IDs = (100..<104).map { "photo-\($0)" }
            await emit(
                PhotoSourceChange(
                    updatedSource: ObservingStubPhotoSource(ids: phase3IDs, stream: stream),
                    requiresFullReload: true
                )
            )
            changeContinuation.finish()

            #expect(view.selectedIDs.isEmpty)
            #expect(selectionHistory.last == [])
            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 100))
            #expect(view.scrollView.contentOffset.y == 0)
        }
    }
#endif
