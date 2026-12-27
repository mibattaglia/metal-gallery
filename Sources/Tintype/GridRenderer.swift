import CoreGraphics
import Foundation
import Metal

@MainActor
final class GridRenderer {
    enum RendererError: Error {
        case commandQueueCreationFailed
        case shaderFunctionMissing
        case textureArrayCreationFailed
    }

    private enum CellFlags {
        static let selected: UInt32 = 1 << 0
        static let pressed: UInt32 = 1 << 1
    }

    private struct ViewportUniforms {
        var viewportSize: SIMD2<Float>
    }

    // Explicit 4-byte tail padding keeps Swift stride (24 bytes, 8-byte aligned) identical to MSL CellInstance.
    private struct CellInstance {
        var origin: SIMD2<Float>
        var size: Float
        var sliceIndex: Int32
        var flags: UInt32
        var padding: UInt32 = 0
    }

    // Metal's maximum 2D texture array slice count on Apple GPUs.
    private static let maxTextureArraySlices = 2048
    // Metal's 4 KB inline vertex byte limit for setVertexBytes.
    private static let maxInlineInstances = 4096 / MemoryLayout<CellInstance>.stride
    private static let quadTriangleStripVertexCount = 4

    let device: any MTLDevice
    let sliceCapacity: Int
    let colorPixelFormat: MTLPixelFormat

    private let commandQueue: any MTLCommandQueue
    private let pipelineState: any MTLRenderPipelineState
    private var textureArray: (any MTLTexture)?
    private weak var lastRenderCommandBuffer: (any MTLCommandBuffer)?

    var hasAllocatedTexture: Bool { textureArray != nil }

    init(
        device: any MTLDevice,
        sliceCapacity: Int = TextureSliceCache<Int>.defaultCapacity,
        colorPixelFormat: MTLPixelFormat = .bgra8Unorm
    ) throws {
        precondition(
            sliceCapacity >= 1 && sliceCapacity <= Self.maxTextureArraySlices,
            "sliceCapacity must be between 1 and 2048"
        )
        assert(MemoryLayout<CellInstance>.stride == 24)

        self.device = device
        self.sliceCapacity = sliceCapacity
        self.colorPixelFormat = colorPixelFormat

        guard let commandQueue = device.makeCommandQueue() else {
            throw RendererError.commandQueueCreationFailed
        }
        self.commandQueue = commandQueue

        let library = try device.makeDefaultLibrary(bundle: .module)
        guard
            let vertexFunction = library.makeFunction(name: "gridVertex"),
            let fragmentFunction = library.makeFunction(name: "gridFragment")
        else {
            throw RendererError.shaderFunctionMissing
        }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.colorAttachments[0].pixelFormat = colorPixelFormat
        self.pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
        self.textureArray = try makeTextureArray()
    }

    func releaseTexture() {
        // Metal forbids marking a texture purgeable while a committed command buffer still references it.
        lastRenderCommandBuffer?.waitUntilCompleted()
        lastRenderCommandBuffer = nil
        _ = textureArray?.setPurgeableState(.empty)
        textureArray = nil
    }

    func uploadTile(_ bytes: [UInt8], toSlice slice: Int) {
        precondition(slice >= 0 && slice < sliceCapacity, "Texture array slice out of bounds")
        precondition(bytes.count == ThumbnailRasterizer.bytesPerTile, "Tile byte count mismatch")
        guard let texture = ensureTextureArray() else { return }
        let region = MTLRegionMake2D(
            0,
            0,
            ThumbnailRasterizer.tilePixelSize,
            ThumbnailRasterizer.tilePixelSize
        )
        bytes.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            texture.replace(
                region: region,
                mipmapLevel: 0,
                slice: slice,
                withBytes: baseAddress,
                bytesPerRow: ThumbnailRasterizer.bytesPerRow,
                bytesPerImage: ThumbnailRasterizer.bytesPerTile
            )
        }
    }

    @discardableResult
    func render(
        layout: GridLayout,
        viewportSize: CGSize,
        sliceForItem: (Int) -> Int?,
        isItemSelected: (Int) -> Bool = { _ in false },
        pressedItemIndex: Int? = nil,
        clearColor: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1),
        into renderPassDescriptor: MTLRenderPassDescriptor,
        drawable: (any MTLDrawable)? = nil,
        waitUntilCompleted: Bool = false
    ) -> (any MTLCommandBuffer)? {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let colorAttachment = renderPassDescriptor.colorAttachments[0]
        colorAttachment?.loadAction = .clear
        colorAttachment?.storeAction = .store
        colorAttachment?.clearColor = clearColor

        let instances = buildVisibleInstances(
            layout: layout,
            viewportSize: viewportSize,
            sliceForItem: sliceForItem,
            isItemSelected: isItemSelected,
            pressedItemIndex: pressedItemIndex
        )

        if let renderEncoder = commandBuffer.makeRenderCommandEncoder(
            descriptor: renderPassDescriptor
        ) {
            if !instances.isEmpty, viewportSize.width > 0, viewportSize.height > 0,
                let texture = ensureTextureArray()
            {
                renderEncoder.setRenderPipelineState(pipelineState)
                renderEncoder.setFragmentTexture(texture, index: 0)

                var uniforms = ViewportUniforms(
                    viewportSize: SIMD2<Float>(
                        Float(viewportSize.width),
                        Float(viewportSize.height)
                    )
                )
                renderEncoder.setVertexBytes(
                    &uniforms,
                    length: MemoryLayout<ViewportUniforms>.stride,
                    index: 1
                )

                instances.withUnsafeBufferPointer { buffer in
                    guard let baseAddress = buffer.baseAddress else { return }
                    for start in stride(from: 0, to: buffer.count, by: Self.maxInlineInstances) {
                        let count = min(Self.maxInlineInstances, buffer.count - start)
                        renderEncoder.setVertexBytes(
                            baseAddress + start,
                            length: count * MemoryLayout<CellInstance>.stride,
                            index: 0
                        )
                        renderEncoder.drawPrimitives(
                            type: .triangleStrip,
                            vertexStart: 0,
                            vertexCount: Self.quadTriangleStripVertexCount,
                            instanceCount: count
                        )
                    }
                }
            }
            renderEncoder.endEncoding()
        }

        if let drawable {
            commandBuffer.present(drawable)
        }
        commandBuffer.commit()
        if waitUntilCompleted {
            commandBuffer.waitUntilCompleted()
            lastRenderCommandBuffer = nil
        } else {
            lastRenderCommandBuffer = commandBuffer
        }
        return commandBuffer
    }

    private func buildVisibleInstances(
        layout: GridLayout,
        viewportSize: CGSize,
        sliceForItem: (Int) -> Int?,
        isItemSelected: (Int) -> Bool,
        pressedItemIndex: Int?
    ) -> [CellInstance] {
        guard viewportSize.width > 0, viewportSize.height > 0 else {
            return []
        }
        let visibleRange = layout.visibleIndexRange(viewportHeight: viewportSize.height)
        guard !visibleRange.isEmpty else {
            return []
        }

        var instances: [CellInstance] = []
        instances.reserveCapacity(visibleRange.count)

        for itemIndex in visibleRange {
            let rect = layout.rect(forItemAt: itemIndex)
            let resolvedSlice: Int32
            if let slice = sliceForItem(itemIndex), slice >= 0, slice < sliceCapacity {
                resolvedSlice = Int32(slice)
            } else {
                resolvedSlice = -1
            }

            var flags: UInt32 = 0
            if isItemSelected(itemIndex) {
                flags |= CellFlags.selected
            }
            if pressedItemIndex == itemIndex {
                flags |= CellFlags.pressed
            }

            instances.append(
                CellInstance(
                    origin: SIMD2<Float>(Float(rect.origin.x), Float(rect.origin.y)),
                    size: Float(rect.width),
                    sliceIndex: resolvedSlice,
                    flags: flags
                )
            )
        }
        return instances
    }

    private func makeTextureArray() throws -> any MTLTexture {
        let textureDescriptor = MTLTextureDescriptor()
        textureDescriptor.textureType = .type2DArray
        textureDescriptor.pixelFormat = .bgra8Unorm
        textureDescriptor.width = ThumbnailRasterizer.tilePixelSize
        textureDescriptor.height = ThumbnailRasterizer.tilePixelSize
        textureDescriptor.arrayLength = sliceCapacity
        textureDescriptor.mipmapLevelCount = 1
        textureDescriptor.storageMode = .shared
        textureDescriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
            throw RendererError.textureArrayCreationFailed
        }
        return texture
    }

    private func ensureTextureArray() -> (any MTLTexture)? {
        if let textureArray {
            return textureArray
        }
        guard let texture = try? makeTextureArray() else {
            return nil
        }
        textureArray = texture
        return texture
    }
}
