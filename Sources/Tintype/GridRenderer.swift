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

    private struct PendingUpload {
        let tile: ThumbnailRasterizer.StagingTile
        let slice: Int
    }

    // Metal's maximum 2D texture array slice count on Apple GPUs.
    private static let maxTextureArraySlices = 2048
    // Metal's 4 KB inline vertex byte limit for setVertexBytes.
    private static let maxInlineVertexBytes = 4096
    // Triple-buffered instance ring avoids overwriting a buffer still read by an in-flight drawable frame.
    private static let inflightBufferSlotCount = 3
    private static let quadTriangleStripVertexCount = 4

    let device: any MTLDevice
    let tilePixelSize: Int
    let sliceCapacity: Int
    let colorPixelFormat: MTLPixelFormat

    private let commandQueue: any MTLCommandQueue
    private let pipelineState: any MTLRenderPipelineState
    private let textureArray: any MTLTexture

    private var pendingUploads: [PendingUpload] = []
    private var instanceBuffers: [(any MTLBuffer)?] = [nil, nil, nil]
    private var nextInstanceBufferSlot = 0

    init(
        device: any MTLDevice,
        tilePixelSize: Int = ThumbnailRasterizer.defaultTilePixelSize,
        sliceCapacity: Int = TextureSliceCache.defaultCapacity,
        colorPixelFormat: MTLPixelFormat = .bgra8Unorm
    ) throws {
        precondition(tilePixelSize >= 1, "tilePixelSize must be positive")
        precondition(
            sliceCapacity >= 1 && sliceCapacity <= Self.maxTextureArraySlices,
            "sliceCapacity must be between 1 and 2048"
        )
        assert(MemoryLayout<CellInstance>.stride == 24)

        self.device = device
        self.tilePixelSize = tilePixelSize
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

        let textureDescriptor = MTLTextureDescriptor()
        textureDescriptor.textureType = .type2DArray
        textureDescriptor.pixelFormat = .bgra8Unorm
        textureDescriptor.width = tilePixelSize
        textureDescriptor.height = tilePixelSize
        textureDescriptor.arrayLength = sliceCapacity
        textureDescriptor.mipmapLevelCount = 1
        textureDescriptor.storageMode = .private
        textureDescriptor.usage = .shaderRead
        guard let textureArray = device.makeTexture(descriptor: textureDescriptor) else {
            throw RendererError.textureArrayCreationFailed
        }
        self.textureArray = textureArray
    }

    func enqueueUpload(_ tile: ThumbnailRasterizer.StagingTile, toSlice slice: Int) {
        precondition(slice >= 0 && slice < sliceCapacity, "Texture array slice out of bounds")
        precondition(
            tile.tilePixelSize == tilePixelSize,
            "StagingTile pixel size must match GridRenderer tilePixelSize"
        )
        if let existingIndex = pendingUploads.firstIndex(where: { $0.slice == slice }) {
            pendingUploads[existingIndex] = PendingUpload(tile: tile, slice: slice)
        } else {
            pendingUploads.append(PendingUpload(tile: tile, slice: slice))
        }
    }

    func clearPendingUploads() {
        pendingUploads.removeAll(keepingCapacity: true)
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

        encodePendingUploads(into: commandBuffer)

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
            if !instances.isEmpty, viewportSize.width > 0, viewportSize.height > 0 {
                renderEncoder.setRenderPipelineState(pipelineState)
                renderEncoder.setFragmentTexture(textureArray, index: 0)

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

                if bindInstances(instances, on: renderEncoder) {
                    renderEncoder.drawPrimitives(
                        type: .triangleStrip,
                        vertexStart: 0,
                        vertexCount: Self.quadTriangleStripVertexCount,
                        instanceCount: instances.count
                    )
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
        }
        return commandBuffer
    }

    private func encodePendingUploads(into commandBuffer: any MTLCommandBuffer) {
        guard !pendingUploads.isEmpty else { return }
        if let blitEncoder = commandBuffer.makeBlitCommandEncoder() {
            let sourceSize = MTLSize(width: tilePixelSize, height: tilePixelSize, depth: 1)
            let destinationOrigin = MTLOrigin(x: 0, y: 0, z: 0)
            for upload in pendingUploads {
                let bytesPerImage = upload.tile.bytesPerRow * tilePixelSize
                blitEncoder.copy(
                    from: upload.tile.buffer,
                    sourceOffset: 0,
                    sourceBytesPerRow: upload.tile.bytesPerRow,
                    sourceBytesPerImage: bytesPerImage,
                    sourceSize: sourceSize,
                    to: textureArray,
                    destinationSlice: upload.slice,
                    destinationLevel: 0,
                    destinationOrigin: destinationOrigin
                )
            }
            blitEncoder.endEncoding()
        }
        pendingUploads.removeAll(keepingCapacity: true)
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

    private func bindInstances(
        _ instances: [CellInstance],
        on renderEncoder: any MTLRenderCommandEncoder
    ) -> Bool {
        let byteCount = instances.count * MemoryLayout<CellInstance>.stride
        if byteCount <= Self.maxInlineVertexBytes {
            instances.withUnsafeBytes { rawBuffer in
                if let baseAddress = rawBuffer.baseAddress {
                    renderEncoder.setVertexBytes(baseAddress, length: byteCount, index: 0)
                }
            }
            return true
        }

        let slot = nextInstanceBufferSlot
        nextInstanceBufferSlot = (nextInstanceBufferSlot + 1) % Self.inflightBufferSlotCount
        let existingLength = instanceBuffers[slot]?.length ?? 0
        if existingLength < byteCount {
            let grownLength = max(byteCount, max(existingLength, Self.maxInlineVertexBytes) * 2)
            instanceBuffers[slot] = device.makeBuffer(
                length: grownLength,
                options: .storageModeShared
            )
        }
        guard let instanceBuffer = instanceBuffers[slot] else {
            return false
        }
        instances.withUnsafeBytes { rawBuffer in
            if let baseAddress = rawBuffer.baseAddress {
                instanceBuffer.contents().copyMemory(from: baseAddress, byteCount: byteCount)
            }
        }
        renderEncoder.setVertexBuffer(instanceBuffer, offset: 0, index: 0)
        return true
    }
}
