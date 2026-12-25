import CoreGraphics
import Metal
import Testing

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

    @Test("TextureSliceCache allocates slices, promotes LRU on markUsed, skips protected items, and resets")
    func textureSliceCacheLRUAndProtection() {
        #expect(TextureSliceCache().capacity == 256)

        var cache = TextureSliceCache(capacity: 4)
        for item in 0..<4 {
            #expect(cache.acquireSlice(for: item, protectedIndices: 0..<4) == item)
        }

        #expect(cache.slice(for: 0) == 0)
        #expect(cache.slice(for: 99) == nil)
        cache.markUsed(itemIndex: 99)
        cache.markUsed(itemIndex: 0)
        #expect(cache.acquireSlice(for: 1, protectedIndices: 0..<4) == 1)

        // LRU order is [2, 3, 0, 1]; protecting 2..<4 skips 2 and 3 to evict 0 (reusing slice 0).
        #expect(cache.acquireSlice(for: 10, protectedIndices: 2..<4) == 0)
        #expect(cache.slice(for: 0) == nil)
        #expect(cache.slice(for: 10) == 0)

        #expect(!cache.hasAvailableSlice(protectedIndices: 1..<11))
        #expect(cache.acquireSlice(for: 20, protectedIndices: 1..<11) == nil)
        #expect(cache.acquireSlice(for: 3, protectedIndices: 1..<11) == 3)

        cache.reset()
        #expect(cache.slice(for: 3) == nil)
        #expect(cache.acquireSlice(for: 50, protectedIndices: 0..<100) == 0)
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
        let unit = CGRect(x: 0, y: 0, width: 64, height: 64)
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
            try Self.makeImage { fill($0, unit, 1, 0, 0) },
            try Self.makeImage { fill($0, unit, 0, 1, 0) },
            try Self.makeImage { fill($0, unit, 0, 0, 1) },
            landscape,
            portrait,
            try Self.makeImage { fill($0, unit, 1, 1, 1) },
        ])
        let coordinator = GridTextureCoordinator(source: source, renderer: renderer)
        let layout = GridLayout(itemCount: source.count, columns: 4, viewportWidth: 400)
        let clearColor = MTLClearColor(red: 0.02, green: 0.04, blue: 0.08, alpha: 1.0)
        let draw = { (selected: (Int) -> Bool, pressed: Int?) in
            renderer.render(
                layout: layout,
                viewportSize: CGSize(width: 400, height: 200),
                sliceForItem: { coordinator.slice(for: $0) },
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

        // Unloaded cells render neutral gray placeholder; trailing empty slots on partial row render clearColor.
        _ = draw({ _ in false }, nil)
        #expect(isNear(50, 50, 41, 41, 46))
        #expect(isNear(150, 150, 41, 41, 46))
        #expect(isNear(250, 150, 5, 10, 20))
        #expect(isNear(350, 150, 5, 10, 20))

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
            coordinator.updateViewport(layout: layout, viewportHeight: 200)
        }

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
        #expect(coordinator.slice(for: 0) == nil)
        _ = draw({ _ in false }, nil)
        #expect(isNear(50, 50, 41, 41, 46))
    }
}
