#if canImport(UIKit)
    import CoreGraphics
    import Testing
    import UIKit

    @testable import Tintype

    @Suite("Tintype UIKit Grid View")
    @MainActor
    struct TintypeGridViewTests {
        private struct StubPhotoSource: PhotoSource, Equatable {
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

        @Test("Equal PhotoSource reassignment preserves cached slices while changed source or memory warning purges")
        func photoSourceReassignmentAndCacheLifecycle() async throws {
            let view = TintypeGridView(
                source: StubPhotoSource(count: 10),
                frame: CGRect(x: 0, y: 0, width: 400, height: 250)
            )
            view.layoutIfNeeded()
            let coordinator = try #require(view.coordinator)

            for _ in 0..<200 where coordinator.slice(for: 0) == nil {
                try await Task.sleep(for: .milliseconds(5))
            }
            let residentSlice = try #require(coordinator.slice(for: 0))

            view.source = StubPhotoSource(count: 10)
            #expect(coordinator.slice(for: 0) == residentSlice)

            view.source = StubPhotoSource(count: 4)
            #expect(coordinator.slice(for: 0) == nil)
            #expect(view.scrollView.contentSize == CGSize(width: 400, height: 100))

            for _ in 0..<200 where coordinator.slice(for: 0) == nil {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(coordinator.slice(for: 0) != nil)
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            #expect(coordinator.slice(for: 0) == nil)
        }
    }
#endif
