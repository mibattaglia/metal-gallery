import CoreGraphics
import Foundation
import Metal
import Testing
import os

@testable import Tintype

@Suite("Tintype Metal Pipeline")
struct TintypeMetalTests {
    private struct RGBAPixel: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let alpha: UInt8

        func isNear(
            red expectedRed: UInt8,
            green expectedGreen: UInt8,
            blue expectedBlue: UInt8,
            alpha expectedAlpha: UInt8 = 255,
            tolerance: Int = 3
        ) -> Bool {
            abs(Int(red) - Int(expectedRed)) <= tolerance
                && abs(Int(green) - Int(expectedGreen)) <= tolerance
                && abs(Int(blue) - Int(expectedBlue)) <= tolerance
                && abs(Int(alpha) - Int(expectedAlpha)) <= tolerance
        }
    }

    private struct OffscreenFramebuffer {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let texture: any MTLTexture
        let readbackBuffer: any MTLBuffer
        let commandQueue: any MTLCommandQueue

        init(device: any MTLDevice, width: Int, height: Int) throws {
            self.width = width
            self.height = height
            self.bytesPerRow = ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: width)

            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget]

            self.texture = try #require(device.makeTexture(descriptor: descriptor))
            self.readbackBuffer = try #require(
                device.makeBuffer(
                    length: bytesPerRow * height,
                    options: .storageModeShared
                )
            )
            self.commandQueue = try #require(device.makeCommandQueue())
        }

        func makeRenderPassDescriptor() -> MTLRenderPassDescriptor {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = texture
            return descriptor
        }

        func copyPixelsFromGPU() throws {
            let commandBuffer = try #require(commandQueue.makeCommandBuffer())
            let blitEncoder = try #require(commandBuffer.makeBlitCommandEncoder())
            blitEncoder.copy(
                from: texture,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: width, height: height, depth: 1),
                to: readbackBuffer,
                destinationOffset: 0,
                destinationBytesPerRow: bytesPerRow,
                destinationBytesPerImage: bytesPerRow * height
            )
            blitEncoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }

        func pixel(x: Int, y: Int) -> RGBAPixel {
            precondition(x >= 0 && x < width && y >= 0 && y < height)
            let pointer = readbackBuffer.contents().assumingMemoryBound(to: UInt8.self)
            let offset = y * bytesPerRow + x * 4
            return RGBAPixel(
                red: pointer[offset + 2],
                green: pointer[offset + 1],
                blue: pointer[offset],
                alpha: pointer[offset + 3]
            )
        }
    }

    private struct SyntheticImagePhotoSource: PhotoSource {
        let images: [CGImage?]

        var count: Int {
            images.count
        }

        func id(at index: Int) -> Int {
            index
        }

        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
            guard index >= 0, index < images.count, pixelSize > 0 else { return nil }
            return images[index]
        }
    }

    private final class GatedPreheatPhotoSource: PreheatablePhotoSource, @unchecked Sendable {
        struct RecordedDelta: Equatable {
            let stoppedRanges: [Range<Int>]?
            let startedRanges: [Range<Int>]?
            let pixelSize: Int?
        }

        private struct State {
            var arrivedOrder: [Int] = []
            var pendingLoads: [Int: CheckedContinuation<CGImage?, Never>] = [:]
            var cancelledIndices: Set<Int> = []
            var arrivalWaiter: (targetCount: Int, continuation: CheckedContinuation<Void, Never>)?
            var deltas: [RecordedDelta] = []
        }

        let count: Int
        private let thumbnail: CGImage
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(count: Int, thumbnail: CGImage) {
            self.count = count
            self.thumbnail = thumbnail
        }

        func id(at index: Int) -> Int {
            index
        }

        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
            guard !Task.isCancelled else { return nil }
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let outcome = state.withLock {
                        locked -> (resumeSelf: Bool, waiter: CheckedContinuation<Void, Never>?) in
                        locked.arrivedOrder.append(index)
                        var waiter: CheckedContinuation<Void, Never>?
                        if let existingWaiter = locked.arrivalWaiter,
                            locked.arrivedOrder.count >= existingWaiter.targetCount
                        {
                            locked.arrivalWaiter = nil
                            waiter = existingWaiter.continuation
                        }
                        if locked.cancelledIndices.remove(index) != nil {
                            return (true, waiter)
                        }
                        locked.pendingLoads[index] = continuation
                        return (false, waiter)
                    }
                    outcome.waiter?.resume()
                    if outcome.resumeSelf {
                        continuation.resume(returning: nil)
                    }
                }
            } onCancel: {
                let cancelledContinuation = state.withLock {
                    locked -> CheckedContinuation<CGImage?, Never>? in
                    if let pending = locked.pendingLoads.removeValue(forKey: index) {
                        return pending
                    }
                    locked.cancelledIndices.insert(index)
                    return nil
                }
                cancelledContinuation?.resume(returning: nil)
            }
        }

        func applyPreheat(_ delta: PreheatWindowTracker.Delta) {
            guard !delta.isEmpty else { return }
            state.withLock { locked in
                locked.deltas.append(
                    RecordedDelta(
                        stoppedRanges: delta.stopped?.ranges,
                        startedRanges: delta.started?.ranges,
                        pixelSize: delta.started?.pixelSize ?? delta.stopped?.pixelSize
                    )
                )
            }
        }

        func waitForArrivals(count targetCount: Int) async {
            await withCheckedContinuation { continuation in
                let resumeImmediately = state.withLock { locked -> Bool in
                    if locked.arrivedOrder.count >= targetCount {
                        return true
                    }
                    locked.arrivalWaiter = (targetCount, continuation)
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        }

        func release(indices: [Int]) {
            let continuations = state.withLock { locked -> [CheckedContinuation<CGImage?, Never>] in
                var collected: [CheckedContinuation<CGImage?, Never>] = []
                for index in indices {
                    if let continuation = locked.pendingLoads.removeValue(forKey: index) {
                        collected.append(continuation)
                    }
                }
                return collected
            }
            for continuation in continuations {
                continuation.resume(returning: thumbnail)
            }
        }

        func releaseAllRemaining() {
            let continuations = state.withLock { locked -> [CheckedContinuation<CGImage?, Never>] in
                let values = Array(locked.pendingLoads.values)
                locked.pendingLoads.removeAll()
                return values
            }
            for continuation in continuations {
                continuation.resume(returning: nil)
            }
        }

        var arrivedIndices: [Int] {
            state.withLock { $0.arrivedOrder }
        }

        var recordedDeltas: [RecordedDelta] {
            state.withLock { $0.deltas }
        }
    }

    private static func makeSRGBImage(
        width: Int,
        height: Int,
        colorAt: (_ column: Int, _ rowFromTop: Int) -> RGBAPixel
    ) throws -> CGImage {
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        for row in 0..<height {
            for column in 0..<width {
                let pixel = colorAt(column, row)
                let offset = row * bytesPerRow + column * 4
                bytes[offset] = pixel.red
                bytes[offset + 1] = pixel.green
                bytes[offset + 2] = pixel.blue
                bytes[offset + 3] = pixel.alpha
            }
        }

        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Big.rawValue
                | CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        )
    }

    private static func makeSolidSRGBImage(
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        size: Int = 64
    ) throws -> CGImage {
        let fill = RGBAPixel(red: red, green: green, blue: blue, alpha: 255)
        return try makeSRGBImage(width: size, height: size) { _, _ in fill }
    }

    @Test("TextureSliceCache allocates slices, promotes LRU on markUsed, skips protected visible items, and resets")
    func textureSliceCacheLRUAndProtection() {
        #expect(TextureSliceCache().capacity == 256)

        var cache = TextureSliceCache(capacity: 4)
        #expect(cache.acquireSlice(for: 0, protectedIndices: 0..<4) == 0)
        #expect(cache.acquireSlice(for: 1, protectedIndices: 0..<4) == 1)
        #expect(cache.acquireSlice(for: 2, protectedIndices: 0..<4) == 2)
        #expect(cache.acquireSlice(for: 3, protectedIndices: 0..<4) == 3)

        // Read-only lookup must not promote item 0 out of the least-recently-used slot.
        #expect(cache.slice(for: 0) == 0)
        #expect(cache.slice(for: 99) == nil)
        cache.markUsed(itemIndex: 99)

        // Promoting item 0 makes item 1 the oldest; re-acquiring resident item 1 also promotes it.
        cache.markUsed(itemIndex: 0)
        #expect(cache.acquireSlice(for: 1, protectedIndices: 0..<4) == 1)

        // Current LRU order from oldest to newest is [2, 3, 0, 1].
        // Protecting 2..<4 forces eviction to skip 2 and 3 and evict unprotected item 0 (slice 0).
        #expect(cache.acquireSlice(for: 10, protectedIndices: 2..<4) == 0)
        #expect(cache.slice(for: 0) == nil)
        #expect(cache.slice(for: 10) == 0)

        // When every resident item [2, 3, 1, 10] falls inside protectedIndices, eviction fails safely.
        #expect(!cache.hasAvailableSlice(protectedIndices: 1..<11))
        #expect(cache.acquireSlice(for: 20, protectedIndices: 1..<11) == nil)
        #expect(cache.slice(for: 2) == 2)
        #expect(cache.slice(for: 3) == 3)
        #expect(cache.slice(for: 1) == 1)
        #expect(cache.slice(for: 10) == 0)

        // Resident items still return their slice even while all capacity is pinned.
        #expect(cache.acquireSlice(for: 3, protectedIndices: 1..<11) == 3)

        // Reset clears all mappings and restores free slices starting from 0.
        cache.reset()
        #expect(cache.slice(for: 3) == nil)
        #expect(cache.slice(for: 10) == nil)
        #expect(cache.hasAvailableSlice(protectedIndices: 0..<100))
        #expect(cache.acquireSlice(for: 50, protectedIndices: 0..<100) == 0)
    }

    @Test("ThumbnailRasterizer aligns bytesPerRow to Metal 256-byte linear row alignment")
    func thumbnailRasterizerRowAlignment() {
        #expect(ThumbnailRasterizer.defaultTilePixelSize == 256)
        #expect(ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: 256) == 1024)
        #expect(ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: 1) == 256)
        #expect(ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: 64) == 256)
        #expect(ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: 65) == 512)
        #expect(ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: 100) == 512)
        #expect(ThumbnailRasterizer.alignedBytesPerRow(forTilePixelSize: 196) == 1024)
    }

    @Test("Headless Metal offscreen pipeline renders placeholders, aspect-fill crops, and selection/press badges")
    @MainActor
    func headlessMetalOffscreenRenderingAndAsyncUpload() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try GridRenderer(device: device)
        let framebuffer = try OffscreenFramebuffer(device: device, width: 400, height: 200)

        let redImage = try Self.makeSolidSRGBImage(red: 255, green: 0, blue: 0)
        let greenImage = try Self.makeSolidSRGBImage(red: 0, green: 255, blue: 0)
        let blueImage = try Self.makeSolidSRGBImage(red: 0, green: 0, blue: 255)
        let whiteImage = try Self.makeSolidSRGBImage(red: 255, green: 255, blue: 255)

        // Landscape 400x200: outer 100px left/right bars are magenta, center 200x200 square is yellow.
        let landscapeImage = try Self.makeSRGBImage(width: 400, height: 200) { column, _ in
            if column < 100 || column >= 300 {
                return RGBAPixel(red: 255, green: 0, blue: 255, alpha: 255)
            }
            return RGBAPixel(red: 255, green: 255, blue: 0, alpha: 255)
        }

        // Portrait 200x400: outer 100px top/bottom bars are red; center 200x200 has cyan upper half and green lower half.
        let portraitImage = try Self.makeSRGBImage(width: 200, height: 400) { _, rowFromTop in
            if rowFromTop < 100 || rowFromTop >= 300 {
                return RGBAPixel(red: 255, green: 0, blue: 0, alpha: 255)
            }
            if rowFromTop < 200 {
                return RGBAPixel(red: 0, green: 255, blue: 255, alpha: 255)
            }
            return RGBAPixel(red: 0, green: 255, blue: 0, alpha: 255)
        }

        let source = SyntheticImagePhotoSource(
            images: [redImage, greenImage, blueImage, landscapeImage, portraitImage, whiteImage]
        )
        let coordinator = GridTextureCoordinator(source: source, renderer: renderer)
        let layout = GridLayout(itemCount: source.count, columns: 4, viewportWidth: 400)
        let viewportSize = CGSize(width: 400, height: 200)
        let clearColor = MTLClearColor(red: 0.02, green: 0.04, blue: 0.08, alpha: 1.0)

        // 1. Before thumbnails load, visible items render the neutral placeholder while trailing empty slots render clearColor.
        _ = try #require(
            renderer.render(
                layout: layout,
                viewportSize: viewportSize,
                sliceForItem: { coordinator.slice(for: $0) },
                clearColor: clearColor,
                into: framebuffer.makeRenderPassDescriptor(),
                waitUntilCompleted: true
            )
        )
        try framebuffer.copyPixelsFromGPU()

        for itemCenter in [
            (50, 50), (150, 50), (250, 50), (350, 50),
            (50, 150), (150, 150),
        ] {
            let placeholderPixel = framebuffer.pixel(x: itemCenter.0, y: itemCenter.1)
            #expect(placeholderPixel.isNear(red: 41, green: 41, blue: 46))
        }
        #expect(framebuffer.pixel(x: 250, y: 150).isNear(red: 5, green: 10, blue: 20))
        #expect(framebuffer.pixel(x: 350, y: 150).isNear(red: 5, green: 10, blue: 20))

        // 2. Trigger coordinator load and await deterministic completion via onNeedsDisplay.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            coordinator.onNeedsDisplay = { [weak coordinator] in
                guard !resumed, let coordinator else { return }
                if (0..<source.count).allSatisfy({ coordinator.slice(for: $0) != nil }) {
                    resumed = true
                    coordinator.onNeedsDisplay = nil
                    continuation.resume()
                }
            }
            coordinator.updateViewport(layout: layout, viewportHeight: 200, displayScale: 1)
        }

        _ = try #require(
            renderer.render(
                layout: layout,
                viewportSize: viewportSize,
                sliceForItem: { coordinator.slice(for: $0) },
                clearColor: clearColor,
                into: framebuffer.makeRenderPassDescriptor(),
                waitUntilCompleted: true
            )
        )
        try framebuffer.copyPixelsFromGPU()

        // Solid tiles 0, 1, 2, 5
        #expect(framebuffer.pixel(x: 50, y: 50).isNear(red: 255, green: 0, blue: 0))
        #expect(framebuffer.pixel(x: 150, y: 50).isNear(red: 0, green: 255, blue: 0))
        #expect(framebuffer.pixel(x: 250, y: 50).isNear(red: 0, green: 0, blue: 255))
        #expect(framebuffer.pixel(x: 150, y: 150).isNear(red: 255, green: 255, blue: 255))

        // Landscape tile 3 (x: 300..<400, y: 0..<100): magenta side bars cropped out, yellow center fills edge-to-edge.
        #expect(framebuffer.pixel(x: 305, y: 50).isNear(red: 255, green: 255, blue: 0))
        #expect(framebuffer.pixel(x: 350, y: 50).isNear(red: 255, green: 255, blue: 0))
        #expect(framebuffer.pixel(x: 395, y: 50).isNear(red: 255, green: 255, blue: 0))

        // Portrait tile 4 (x: 0..<100, y: 100..<200): red top/bottom bars cropped out, cyan top half & green bottom half upright.
        #expect(framebuffer.pixel(x: 50, y: 105).isNear(red: 0, green: 255, blue: 255))
        #expect(framebuffer.pixel(x: 50, y: 125).isNear(red: 0, green: 255, blue: 255))
        #expect(framebuffer.pixel(x: 50, y: 175).isNear(red: 0, green: 255, blue: 0))
        #expect(framebuffer.pixel(x: 50, y: 195).isNear(red: 0, green: 255, blue: 0))

        // Trailing empty slots on partial row 1 remain clearColor.
        #expect(framebuffer.pixel(x: 250, y: 150).isNear(red: 5, green: 10, blue: 20))
        #expect(framebuffer.pixel(x: 350, y: 150).isNear(red: 5, green: 10, blue: 20))

        let unselectedRedCenter = framebuffer.pixel(x: 50, y: 50)
        let unselectedRedBadgeInterior = framebuffer.pixel(x: 80, y: 78)
        let unpressedWhiteCenter = framebuffer.pixel(x: 150, y: 150)

        // 3. Render with tile 0 selected and tile 5 pressed.
        _ = try #require(
            renderer.render(
                layout: layout,
                viewportSize: viewportSize,
                sliceForItem: { coordinator.slice(for: $0) },
                isItemSelected: { $0 == 0 },
                pressedItemIndex: 5,
                clearColor: clearColor,
                into: framebuffer.makeRenderPassDescriptor(),
                waitUntilCompleted: true
            )
        )
        try framebuffer.copyPixelsFromGPU()

        // Pressed white tile 5 is dimmed by 0.75 (255 * 0.75 ≈ 191).
        let pressedWhiteCenter = framebuffer.pixel(x: 150, y: 150)
        #expect(pressedWhiteCenter != unpressedWhiteCenter)
        #expect(pressedWhiteCenter.isNear(red: 191, green: 191, blue: 191))

        // Selected red tile 0 has lightened wash at center + blue/white circular checkmark badge at bottom-right.
        let selectedRedCenter = framebuffer.pixel(x: 50, y: 50)
        #expect(selectedRedCenter != unselectedRedCenter)
        #expect(selectedRedCenter.red < unselectedRedCenter.red)
        #expect(selectedRedCenter.green > 25 && selectedRedCenter.blue > 25)

        let badgeBlueFill = framebuffer.pixel(x: 80, y: 78)
        #expect(badgeBlueFill != unselectedRedBadgeInterior)
        #expect(badgeBlueFill.isNear(red: 10, green: 133, blue: 255, tolerance: 8))

        let badgeCheckmark = framebuffer.pixel(x: 82, y: 86)
        #expect(badgeCheckmark.isNear(red: 255, green: 255, blue: 255, tolerance: 8))

        let badgeRing = framebuffer.pixel(x: 77, y: 74)
        #expect(badgeRing.isNear(red: 255, green: 255, blue: 255, tolerance: 5))

        // 4. Compact cells (< 44pt) fall back to an inset blue border tint when selected.
        let compactLayout = GridLayout(itemCount: source.count, columns: 10, viewportWidth: 400)
        _ = try #require(
            renderer.render(
                layout: compactLayout,
                viewportSize: viewportSize,
                sliceForItem: { coordinator.slice(for: $0) },
                isItemSelected: { $0 == 0 },
                clearColor: clearColor,
                into: framebuffer.makeRenderPassDescriptor(),
                waitUntilCompleted: true
            )
        )
        try framebuffer.copyPixelsFromGPU()

        let compactBorderPixel = framebuffer.pixel(x: 1, y: 20)
        #expect(compactBorderPixel.isNear(red: 10, green: 133, blue: 255, tolerance: 10))

        // 5. Dense 20x10 visible grid (200 instances = 4800 bytes > 4096-byte setVertexBytes limit) exercises shared MTLBuffer ring.
        let largeGridLayout = GridLayout(itemCount: 200, columns: 20, viewportWidth: 400)
        _ = try #require(
            renderer.render(
                layout: largeGridLayout,
                viewportSize: viewportSize,
                sliceForItem: { coordinator.slice(for: $0) },
                clearColor: clearColor,
                into: framebuffer.makeRenderPassDescriptor(),
                waitUntilCompleted: true
            )
        )
        try framebuffer.copyPixelsFromGPU()
        #expect(framebuffer.pixel(x: 10, y: 10).isNear(red: 255, green: 0, blue: 0))
        #expect(framebuffer.pixel(x: 390, y: 190).isNear(red: 41, green: 41, blue: 46))
    }

    @Test(
        "GridTextureCoordinator bounds concurrency, prioritizes visible items over preheat, and forwards preheat deltas"
    )
    @MainActor
    func coordinatorBoundedConcurrencyPrioritizationAndLifecycle() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try GridRenderer(device: device)
        let thumbnail = try Self.makeSolidSRGBImage(red: 120, green: 180, blue: 240, size: 16)
        let gatedSource = GatedPreheatPhotoSource(count: 20, thumbnail: thumbnail)
        defer {
            gatedSource.releaseAllRemaining()
        }

        let coordinator = GridTextureCoordinator(
            source: gatedSource,
            renderer: renderer,
            maxConcurrentLoads: 2
        )

        // 2 columns in 200pt width -> 100x100 tiles.
        // Scrolled to contentOffsetY = 200 with viewportHeight = 100:
        // visibleRange = 4..<6 (row 2), while preheatRange (overscanRows: 4) = 0..<14.
        let scrolledLayout = GridLayout(
            itemCount: 20,
            columns: 2,
            viewportWidth: 200,
            contentOffsetY: 200
        )

        coordinator.updateViewport(layout: scrolledLayout, viewportHeight: 100, displayScale: 2)
        #expect(coordinator.activeLoadCount == 2)

        await gatedSource.waitForArrivals(count: 2)
        // Visible items [4, 5] must be scheduled ahead of earlier preheat indices [0, 1, 2, 3].
        #expect(gatedSource.arrivedIndices.sorted() == [4, 5])
        #expect(
            gatedSource.recordedDeltas == [
                GatedPreheatPhotoSource.RecordedDelta(
                    stoppedRanges: nil,
                    startedRanges: [0..<14],
                    pixelSize: 256
                )
            ]
        )

        // Completing [4, 5] uploads their slices and pumps the next 2 preheat indices [0, 1].
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            coordinator.onNeedsDisplay = { [weak coordinator] in
                guard !resumed, let coordinator else { return }
                if coordinator.slice(for: 4) != nil && coordinator.slice(for: 5) != nil {
                    resumed = true
                    coordinator.onNeedsDisplay = nil
                    continuation.resume()
                }
            }
            gatedSource.release(indices: [4, 5])
        }

        await gatedSource.waitForArrivals(count: 4)
        #expect(coordinator.activeLoadCount == 2)
        #expect(Array(gatedSource.arrivedIndices.suffix(2)).sorted() == [0, 1])

        // Purging cache cancels active tasks, forwards stop delta, and clears resident slices.
        coordinator.purgeCache()
        #expect(coordinator.activeLoadCount == 0)
        #expect(coordinator.slice(for: 4) == nil)
        #expect(coordinator.slice(for: 5) == nil)

        // Updating viewport again restarts preheating, and setSource forwards stop delta to the old source.
        coordinator.updateViewport(layout: scrolledLayout, viewportHeight: 100, displayScale: 2)
        await gatedSource.waitForArrivals(count: 6)

        let replacementSource = SyntheticImagePhotoSource(images: [thumbnail, nil])
        coordinator.setSource(replacementSource)
        #expect(coordinator.activeLoadCount == 0)
        #expect(
            gatedSource.recordedDeltas == [
                GatedPreheatPhotoSource.RecordedDelta(
                    stoppedRanges: nil,
                    startedRanges: [0..<14],
                    pixelSize: 256
                ),
                GatedPreheatPhotoSource.RecordedDelta(
                    stoppedRanges: [0..<14],
                    startedRanges: nil,
                    pixelSize: 256
                ),
                GatedPreheatPhotoSource.RecordedDelta(
                    stoppedRanges: nil,
                    startedRanges: [0..<14],
                    pixelSize: 256
                ),
                GatedPreheatPhotoSource.RecordedDelta(
                    stoppedRanges: [0..<14],
                    startedRanges: nil,
                    pixelSize: 256
                ),
            ]
        )

        // A nil thumbnail load completes cleanly without re-scheduling in an endless retry loop.
        let twoItemLayout = GridLayout(itemCount: 2, columns: 2, viewportWidth: 200)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            coordinator.onNeedsDisplay = { [weak coordinator] in
                guard !resumed, let coordinator else { return }
                if coordinator.slice(for: 0) != nil {
                    resumed = true
                    coordinator.onNeedsDisplay = nil
                    continuation.resume()
                }
            }
            coordinator.updateViewport(layout: twoItemLayout, viewportHeight: 100, displayScale: 1)
        }
        #expect(coordinator.slice(for: 0) != nil)
        #expect(coordinator.slice(for: 1) == nil)
    }
}
