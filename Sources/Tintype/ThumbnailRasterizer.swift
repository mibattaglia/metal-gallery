import CoreGraphics
import Metal

enum ThumbnailRasterizer {
    // 256px * 4 bytes/pixel = 1024 bytes/row, an exact multiple of Metal's 256-byte linear texture row alignment.
    static let defaultTilePixelSize = 256

    private static let bytesPerPixel = 4
    private static let linearTextureRowAlignment = 256
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)

    // Staging buffer bytes are written once before returning and only read by MTLBlitCommandEncoder afterward.
    struct StagingTile: @unchecked Sendable {
        let buffer: any MTLBuffer
        let tilePixelSize: Int
        let bytesPerRow: Int
    }

    static func alignedBytesPerRow(forTilePixelSize tilePixelSize: Int) -> Int {
        precondition(tilePixelSize >= 1, "tilePixelSize must be positive")
        let unalignedBytes = tilePixelSize * bytesPerPixel
        let alignedBytes =
            ((unalignedBytes + linearTextureRowAlignment - 1) / linearTextureRowAlignment)
            * linearTextureRowAlignment
        assert(alignedBytes.isMultiple(of: linearTextureRowAlignment))
        return alignedBytes
    }

    @concurrent
    static func loadAndRasterize<Source: PhotoSource>(
        from source: Source,
        index: Int,
        tilePixelSize: Int = Self.defaultTilePixelSize,
        device: any MTLDevice
    ) async -> StagingTile? {
        precondition(tilePixelSize >= 1, "tilePixelSize must be positive")
        guard index >= 0, index < source.count, !Task.isCancelled else {
            return nil
        }
        guard
            let image = await source.loadThumbnail(at: index, pixelSize: tilePixelSize),
            !Task.isCancelled
        else {
            return nil
        }
        return rasterize(image, tilePixelSize: tilePixelSize, device: device)
    }

    private static func rasterize(
        _ image: CGImage,
        tilePixelSize: Int,
        device: any MTLDevice
    ) -> StagingTile? {
        guard image.width > 0, image.height > 0, let colorSpace = sRGBColorSpace else {
            return nil
        }

        let bytesPerRow = alignedBytesPerRow(forTilePixelSize: tilePixelSize)
        let bufferLength = bytesPerRow * tilePixelSize
        guard let buffer = device.makeBuffer(length: bufferLength, options: .storageModeShared)
        else {
            return nil
        }

        // Little-endian 32-bit premultipliedFirst stores bytes as [B, G, R, A], matching .bgra8Unorm.
        let bitmapInfo =
            CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard
            let context = CGContext(
                data: buffer.contents(),
                width: tilePixelSize,
                height: tilePixelSize,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else {
            return nil
        }

        let tileDimension = CGFloat(tilePixelSize)
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let fillScale = max(tileDimension / imageWidth, tileDimension / imageHeight)
        let scaledWidth = imageWidth * fillScale
        let scaledHeight = imageHeight * fillScale
        let destinationRect = CGRect(
            x: (tileDimension - scaledWidth) * 0.5,
            y: (tileDimension - scaledHeight) * 0.5,
            width: scaledWidth,
            height: scaledHeight
        )

        context.clear(CGRect(x: 0, y: 0, width: tileDimension, height: tileDimension))
        context.interpolationQuality = .medium
        context.draw(image, in: destinationRect)

        guard !Task.isCancelled else { return nil }
        return StagingTile(
            buffer: buffer,
            tilePixelSize: tilePixelSize,
            bytesPerRow: bytesPerRow
        )
    }
}
