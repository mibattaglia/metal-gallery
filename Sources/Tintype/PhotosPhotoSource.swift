import CoreGraphics
import Foundation
import Photos

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

public struct PhotosPhotoSource: PhotoSource, Equatable {
    // PHFetchResult is an immutable snapshot and PHCachingImageManager is thread-safe for concurrent requests.
    private struct Storage: @unchecked Sendable, Equatable {
        let fetchResult: PHFetchResult<PHAsset>
        let imageManager: PHCachingImageManager

        static func == (lhs: Storage, rhs: Storage) -> Bool {
            lhs.fetchResult === rhs.fetchResult && lhs.imageManager === rhs.imageManager
        }
    }

    private let storage: Storage
    public let count: Int

    init(
        fetchResult: PHFetchResult<PHAsset>,
        imageManager: PHCachingImageManager = PHCachingImageManager()
    ) {
        self.storage = Storage(fetchResult: fetchResult, imageManager: imageManager)
        self.count = fetchResult.count
    }

    public func id(at index: Int) -> String {
        precondition(index >= 0 && index < count, "PhotosPhotoSource index out of bounds")
        return storage.fetchResult.object(at: index).localIdentifier
    }

    public func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
        guard index >= 0, index < count, pixelSize > 0, !Task.isCancelled else { return nil }
        let (stream, continuation) = AsyncStream<CGImage?>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        let requestID = storage.imageManager.requestImage(
            for: storage.fetchResult.object(at: index),
            targetSize: CGSize(width: pixelSize, height: pixelSize),
            contentMode: .aspectFill,
            options: Self.makeImageRequestOptions()
        ) { image, info in
            if info?[PHImageResultIsDegradedKey] as? Bool == true {
                return
            }
            continuation.yield(Self.extractCGImage(from: image))
            continuation.finish()
        }
        continuation.onTermination = { [storage] termination in
            if case .cancelled = termination {
                storage.imageManager.cancelImageRequest(requestID)
            }
        }
        for await image in stream {
            return image
        }
        return nil
    }

    private static func makeImageRequestOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        return options
    }

    private static func assets(
        in ranges: [Range<Int>],
        from fetchResult: PHFetchResult<PHAsset>,
        limit: Int
    ) -> [PHAsset] {
        var indexSet = IndexSet()
        for range in ranges {
            let lower = min(max(0, range.lowerBound), limit)
            let upper = min(max(lower, range.upperBound), limit)
            if lower < upper {
                indexSet.insert(integersIn: lower..<upper)
            }
        }
        guard !indexSet.isEmpty else { return [] }
        return fetchResult.objects(at: indexSet)
    }

    #if canImport(UIKit)
        private static func extractCGImage(from image: UIImage?) -> CGImage? {
            image?.cgImage
        }
    #elseif canImport(AppKit)
        private static func extractCGImage(from image: NSImage?) -> CGImage? {
            image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    #endif
}

extension PhotosPhotoSource: PreheatablePhotoSource {
    func applyPreheat(_ delta: PreheatWindowTracker.Delta) {
        guard !delta.isEmpty else { return }
        let options = Self.makeImageRequestOptions()
        if let stopped = delta.stopped {
            let assets = Self.assets(in: stopped.ranges, from: storage.fetchResult, limit: count)
            if !assets.isEmpty {
                storage.imageManager.stopCachingImages(
                    for: assets,
                    targetSize: CGSize(width: stopped.pixelSize, height: stopped.pixelSize),
                    contentMode: .aspectFill,
                    options: options
                )
            }
        }
        if let started = delta.started {
            let assets = Self.assets(in: started.ranges, from: storage.fetchResult, limit: count)
            if !assets.isEmpty {
                storage.imageManager.startCachingImages(
                    for: assets,
                    targetSize: CGSize(width: started.pixelSize, height: started.pixelSize),
                    contentMode: .aspectFill,
                    options: options
                )
            }
        }
    }
}

extension PhotoSource where Self == PhotosPhotoSource {
    public static func photos(
        _ fetchResult: PHFetchResult<PHAsset>,
        imageManager: PHCachingImageManager = PHCachingImageManager()
    ) -> PhotosPhotoSource {
        PhotosPhotoSource(fetchResult: fetchResult, imageManager: imageManager)
    }
}
