import CoreGraphics

enum ThumbnailRasterizer {
    static let tilePixelSize = 256
    static let bytesPerRow = tilePixelSize * 4
    static let bytesPerTile = bytesPerRow * tilePixelSize

    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)

    @concurrent
    static func loadAndRasterize<Source: PhotoSource>(
        from source: Source,
        index: Int
    ) async -> [UInt8]? {
        guard index >= 0, index < source.count, !Task.isCancelled else {
            return nil
        }
        guard
            let image = await source.loadThumbnail(at: index, pixelSize: tilePixelSize),
            !Task.isCancelled,
            image.width > 0,
            image.height > 0,
            let colorSpace = sRGBColorSpace
        else {
            return nil
        }

        var bytes = [UInt8](repeating: 0, count: bytesPerTile)
        // Little-endian 32-bit premultipliedFirst stores bytes as [B, G, R, A], matching .bgra8Unorm.
        let bitmapInfo =
            CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let didDraw = bytes.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard
                let baseAddress = rawBuffer.baseAddress,
                let context = CGContext(
                    data: baseAddress,
                    width: tilePixelSize,
                    height: tilePixelSize,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            else {
                return false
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

            context.interpolationQuality = .medium
            context.draw(image, in: destinationRect)
            return true
        }

        guard didDraw, !Task.isCancelled else { return nil }
        return bytes
    }
}
