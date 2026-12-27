import CoreGraphics
import Metal
import Testing
import os

@testable import Tintype

@Suite("Tintype Metal Pipeline")
struct TintypeMetalTests {
    private struct ImagePhotoSource: PhotoSource {
        let images: [CGImage]
        var count: Int { images.count }
        func id(at index: Int) -> Int { index }
        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
            images.indices.contains(index) ? images[index] : nil
        }
    }

    private struct TestObservingPhotoSource: ObservingPhotoSource {
        let items: [(id: String, image: CGImage)]
        let loadCounts: OSAllocatedUnfairLock<[String: Int]>
        let stream: AsyncStream<PhotoSourceChange<String>>

        var count: Int { items.count }
        func id(at index: Int) -> String { items[index].id }

        func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
            guard items.indices.contains(index) else { return nil }
            let item = items[index]
            loadCounts.withLock { $0[item.id, default: 0] += 1 }
            return item.image
        }

        func makeChangeStream() -> AsyncStream<PhotoSourceChange<String>> {
            stream
        }
    }

    private static func readPixel(_ tex: any MTLTexture, _ x: Int, _ y: Int) -> [UInt8] {
        var bgra = [UInt8](repeating: 0, count: 4)
        tex.getBytes(&bgra, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return [bgra[2], bgra[1], bgra[0], bgra[3]]
    }

    private static func makeImage(
        _ w: Int = 64,
        _ h: Int = 64,
        _ draw: (CGContext) -> Void
    ) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        draw(context)
        return try #require(context.makeImage())
    }

    private static func solidImage(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) throws -> CGImage {
        try makeImage { ctx in
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
    }

    @Test("TextureSliceCache keys by ID, promotes LRU, protects visible IDs, reclaims removed slices, and resets")
    func textureSliceCacheLRUAndProtection() {
        #expect(TextureSliceCache<String>().capacity == 256)

        var cache = TextureSliceCache<String>(capacity: 4)
        let initialProtected: Set<String> = ["id-0", "id-1", "id-2", "id-3"]
        for item in 0..<4 {
            #expect(cache.acquireSlice(for: "id-\(item)", protectedIDs: initialProtected) == item)
        }

        #expect(cache.slice(for: "id-0") == 0)
        #expect(cache.slice(for: "missing") == nil)
        cache.markUsed("missing")
        cache.markUsed("id-0")
        #expect(cache.acquireSlice(for: "id-1", protectedIDs: initialProtected) == 1)

        // LRU order is ["id-2", "id-3", "id-0", "id-1"]; protecting ["id-2", "id-3"] evicts "id-0" (slice 0).
        #expect(cache.acquireSlice(for: "id-10", protectedIDs: ["id-2", "id-3"]) == 0)
        #expect(cache.slice(for: "id-0") == nil)
        #expect(cache.slice(for: "id-10") == 0)

        let allResident: Set<String> = ["id-1", "id-2", "id-3", "id-10"]
        #expect(!cache.hasAvailableSlice(protectedIDs: allResident))
        #expect(cache.acquireSlice(for: "id-20", protectedIDs: allResident) == nil)
        #expect(cache.acquireSlice(for: "id-3", protectedIDs: allResident) == 3)

        // Removing an ID recycles its GPU slice slot immediately on the next acquireSlice.
        cache.removeSlice(for: "missing")
        #expect(!cache.hasAvailableSlice(protectedIDs: allResident))
        cache.removeSlice(for: "id-2")
        #expect(cache.slice(for: "id-2") == nil)
        let survivingProtected: Set<String> = ["id-1", "id-3", "id-10"]
        #expect(cache.hasAvailableSlice(protectedIDs: survivingProtected))
        #expect(cache.acquireSlice(for: "id-99", protectedIDs: survivingProtected) == 2)

        cache.reset()
        #expect(cache.slice(for: "id-3") == nil)
        #expect(cache.acquireSlice(for: "a") == 0)
        #expect(cache.acquireSlice(for: "b") == 1)
        cache.removeSlice(for: "a")
        // Reuses reclaimed slice 0 before bumping nextFreeSlice to 2.
        #expect(cache.acquireSlice(for: "c") == 0)
        #expect(cache.acquireSlice(for: "d") == 2)
    }

    @Test("Metal pipeline renders placeholders, aspect-fill crops, selection/press states, and cache purge")
    @MainActor
    func endToEndMetalGridPipeline() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try GridRenderer(device: device)

        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 400,
            height: 200,
            mipmapped: false
        )
        targetDescriptor.storageMode = .shared
        targetDescriptor.usage = [.renderTarget]
        let target = try #require(device.makeTexture(descriptor: targetDescriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target

        func fill(_ ctx: CGContext, _ rect: CGRect, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            ctx.fill(rect)
        }
        let landscape = try Self.makeImage(400, 200) {
            fill($0, CGRect(x: 0, y: 0, width: 400, height: 200), 1, 0, 1)
            fill($0, CGRect(x: 100, y: 0, width: 200, height: 200), 1, 1, 0)
        }
        let portrait = try Self.makeImage(200, 400) {
            fill($0, CGRect(x: 0, y: 0, width: 200, height: 400), 1, 0, 0)
            fill($0, CGRect(x: 0, y: 100, width: 200, height: 100), 0, 1, 0)
            fill($0, CGRect(x: 0, y: 200, width: 200, height: 100), 0, 1, 1)
        }
        let source = ImagePhotoSource(images: [
            try Self.solidImage(1, 0, 0),
            try Self.solidImage(0, 1, 0),
            try Self.solidImage(0, 0, 1),
            landscape,
            portrait,
            try Self.solidImage(1, 1, 1),
        ])
        let coordinator = GridTextureCoordinator(source: source, renderer: renderer)
        let layout = GridLayout(itemCount: source.count, columns: 4, viewportWidth: 400)
        let clearColor = MTLClearColor(red: 0.02, green: 0.04, blue: 0.08, alpha: 1.0)
        let draw = { (selected: (Int) -> Bool, pressed: Int?) in
            renderer.render(
                layout: layout,
                viewportSize: CGSize(width: 400, height: 200),
                sliceForItem: { coordinator.slice(forItemAt: $0) },
                isItemSelected: selected,
                pressedItemIndex: pressed,
                clearColor: clearColor,
                into: pass,
                waitUntilCompleted: true
            )
        }

        func isNear(_ x: Int, _ y: Int, _ r: Int, _ g: Int, _ b: Int, tol: Int = 3) -> Bool {
            let p = Self.readPixel(target, x, y)
            return abs(Int(p[0]) - r) <= tol && abs(Int(p[1]) - g) <= tol
                && abs(Int(p[2]) - b) <= tol && p[3] == 255
        }

        func waitForAllSlices() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumed = false
                coordinator.onNeedsDisplay = { [weak coordinator] in
                    guard !resumed, let coordinator else { return }
                    if (0..<source.count).allSatisfy({ coordinator.slice(forItemAt: $0) != nil }) {
                        resumed = true
                        coordinator.onNeedsDisplay = nil
                        continuation.resume()
                    }
                }
                coordinator.updateViewport(layout: layout, viewportHeight: 200)
            }
        }

        // Unloaded cells render neutral gray placeholder; trailing empty slots on partial row render clearColor.
        #expect(renderer.hasAllocatedTexture)
        _ = draw({ _ in false }, nil)
        #expect(isNear(50, 50, 41, 41, 46))
        #expect(isNear(150, 150, 41, 41, 46))
        #expect(isNear(250, 150, 5, 10, 20))
        #expect(isNear(350, 150, 5, 10, 20))

        await waitForAllSlices()

        _ = draw({ $0 == 0 }, 5)

        // Solid colors + aspect-fill center crops (outer magenta/red bars cropped out) + pressed 0.75x dimming.
        #expect(isNear(150, 50, 0, 255, 0))
        #expect(isNear(250, 50, 0, 0, 255))
        #expect(isNear(305, 50, 255, 255, 0))
        #expect(isNear(395, 50, 255, 255, 0))
        #expect(isNear(50, 105, 0, 255, 255))
        #expect(isNear(50, 195, 0, 255, 0))
        #expect(isNear(150, 150, 191, 191, 191))

        // Selected tile 0 renders lightened wash + blue/white circular checkmark badge.
        let selectedRedWash = Self.readPixel(target, 50, 50)
        #expect(selectedRedWash[0] < 255 && selectedRedWash[1] > 25 && selectedRedWash[2] > 25)
        #expect(isNear(80, 78, 10, 133, 255, tol: 8))
        #expect(isNear(82, 86, 255, 255, 255, tol: 8))
        #expect(isNear(77, 74, 255, 255, 255, tol: 5))

        coordinator.purgeCache()
        #expect(coordinator.slice(forItemAt: 0) == nil)
        #expect(!renderer.hasAllocatedTexture)

        await waitForAllSlices()
        #expect(renderer.hasAllocatedTexture)
        _ = draw({ _ in false }, nil)
        #expect(isNear(50, 50, 255, 0, 0))
        #expect(isNear(150, 50, 0, 255, 0))
        #expect(isNear(250, 50, 0, 0, 255))

        // Non-blocking render immediately followed by purge drains in-flight GPU work before setPurgeableState(.empty).
        _ = renderer.render(
            layout: layout,
            viewportSize: CGSize(width: 400, height: 200),
            sliceForItem: { coordinator.slice(forItemAt: $0) },
            clearColor: clearColor,
            into: pass,
            waitUntilCompleted: false
        )
        coordinator.purgeCache()
        #expect(!renderer.hasAllocatedTexture)
        _ = draw({ _ in false }, nil)
        #expect(renderer.hasAllocatedTexture)
        #expect(isNear(50, 50, 41, 41, 46))
    }

    @Test("ObservingPhotoSource incremental change preserves surviving GPU slices and reloads invalidated tiles")
    @MainActor
    func observingPhotoSourceIncrementalSlicePreservationAndInvalidation() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try GridRenderer(device: device, sliceCapacity: 4)

        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 400,
            height: 100,
            mipmapped: false
        )
        targetDescriptor.storageMode = .shared
        targetDescriptor.usage = [.renderTarget]
        let target = try #require(device.makeTexture(descriptor: targetDescriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target

        let red = try Self.solidImage(1, 0, 0)
        let green = try Self.solidImage(0, 1, 0)
        let blue = try Self.solidImage(0, 0, 1)
        let yellow = try Self.solidImage(1, 1, 0)
        let magenta = try Self.solidImage(1, 0, 1)
        let cyan = try Self.solidImage(0, 1, 1)

        let loadCounts = OSAllocatedUnfairLock(initialState: [String: Int]())
        let (stream, changeContinuation) = AsyncStream<PhotoSourceChange<String>>.makeStream()
        let initialSource = TestObservingPhotoSource(
            items: [("a", red), ("b", green), ("c", blue), ("d", yellow)],
            loadCounts: loadCounts,
            stream: stream
        )

        let coordinator = GridTextureCoordinator(source: initialSource, renderer: renderer)
        let initialLayout = GridLayout(itemCount: initialSource.count, columns: 4, viewportWidth: 400)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            coordinator.onNeedsDisplay = { [weak coordinator] in
                guard !resumed, let coordinator else { return }
                if ["a", "b", "c", "d"].allSatisfy({ coordinator.slice(for: $0) != nil }) {
                    resumed = true
                    coordinator.onNeedsDisplay = nil
                    continuation.resume()
                }
            }
            coordinator.updateViewport(layout: initialLayout, viewportHeight: 100)
        }

        let originalSliceB = try #require(coordinator.slice(for: "b"))
        let originalSliceD = try #require(coordinator.slice(for: "d"))

        func isNear(_ x: Int, _ y: Int, _ r: Int, _ g: Int, _ b: Int, tol: Int = 3) -> Bool {
            let p = Self.readPixel(target, x, y)
            return abs(Int(p[0]) - r) <= tol && abs(Int(p[1]) - g) <= tol
                && abs(Int(p[2]) - b) <= tol && p[3] == 255
        }

        _ = renderer.render(
            layout: initialLayout,
            viewportSize: CGSize(width: 400, height: 100),
            sliceForItem: { coordinator.slice(forItemAt: $0) },
            into: pass,
            waitUntilCompleted: true
        )
        #expect(isNear(50, 50, 255, 0, 0))
        #expect(isNear(150, 50, 0, 255, 0))
        #expect(isNear(250, 50, 0, 0, 255))
        #expect(isNear(350, 50, 255, 255, 0))

        // Delete "a", shift "b"/"c"/"d" to indices 0..2, invalidate "c" (blue -> magenta), and append "e" (cyan).
        let updatedSource = TestObservingPhotoSource(
            items: [("b", green), ("c", magenta), ("d", yellow), ("e", cyan)],
            loadCounts: loadCounts,
            stream: stream
        )
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            coordinator.onNeedsDisplay = { [weak coordinator] in
                guard !resumed, let coordinator else { return }
                if coordinator.source.count == 4,
                    coordinator.source.id(at: 0) == "b",
                    ["b", "c", "d", "e"].allSatisfy({ coordinator.slice(for: $0) != nil })
                {
                    resumed = true
                    coordinator.onNeedsDisplay = nil
                    continuation.resume()
                }
            }
            changeContinuation.yield(
                PhotoSourceChange(
                    updatedSource: updatedSource,
                    removedIDs: ["a"],
                    invalidatedIDs: ["c"]
                )
            )
        }
        changeContinuation.finish()

        #expect(coordinator.slice(for: "a") == nil)
        #expect(coordinator.slice(for: "b") == originalSliceB)
        #expect(coordinator.slice(for: "d") == originalSliceD)

        let counts = loadCounts.withLock { $0 }
        #expect(counts["b"] == 1)
        #expect(counts["d"] == 1)
        #expect(counts["c"] == 2)
        #expect(counts["e"] == 1)

        let updatedLayout = GridLayout(itemCount: coordinator.source.count, columns: 4, viewportWidth: 400)
        _ = renderer.render(
            layout: updatedLayout,
            viewportSize: CGSize(width: 400, height: 100),
            sliceForItem: { coordinator.slice(forItemAt: $0) },
            into: pass,
            waitUntilCompleted: true
        )
        #expect(isNear(50, 50, 0, 255, 0))
        #expect(isNear(150, 50, 255, 0, 255))
        #expect(isNear(250, 50, 255, 255, 0))
        #expect(isNear(350, 50, 0, 255, 255))
    }
}
