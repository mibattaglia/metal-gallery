import CoreGraphics
import Foundation
import Photos
import os

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

public struct PhotosPhotoSource: PhotoSource {
    // PHFetchResult is an immutable snapshot and PHCachingImageManager is thread-safe for concurrent requests.
    private struct Storage: @unchecked Sendable {
        let fetchResult: PHFetchResult<PHAsset>
        let imageManager: PHCachingImageManager
    }

    private struct PhotoRequestGate {
        var continuation: CheckedContinuation<CGImage?, Never>?
        var requestID: PHImageRequestID?
        var isCancelled = false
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
        let asset = storage.fetchResult.object(at: index)
        let targetSize = CGSize(width: pixelSize, height: pixelSize)
        let options = Self.makeImageRequestOptions()
        let gate = OSAllocatedUnfairLock(initialState: PhotoRequestGate())
        let storage = self.storage

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyCancelled = gate.withLock { state -> Bool in
                    if state.isCancelled {
                        return true
                    }
                    state.continuation = continuation
                    return false
                }

                if alreadyCancelled {
                    continuation.resume(returning: nil)
                    return
                }

                let requestID = storage.imageManager.requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: .aspectFill,
                    options: options
                ) { image, info in
                    if let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool, isDegraded {
                        return
                    }
                    let cgImage = Self.extractCGImage(from: image)
                    let pending = gate.withLock { state -> CheckedContinuation<CGImage?, Never>? in
                        let current = state.continuation
                        state.continuation = nil
                        return current
                    }
                    pending?.resume(returning: cgImage)
                }

                let cancelNow = gate.withLock { state -> Bool in
                    if state.isCancelled {
                        return true
                    }
                    state.requestID = requestID
                    return false
                }

                if cancelNow {
                    storage.imageManager.cancelImageRequest(requestID)
                }
            }
        } onCancel: {
            let (pendingContinuation, requestID) = gate.withLock {
                state -> (CheckedContinuation<CGImage?, Never>?, PHImageRequestID?) in
                state.isCancelled = true
                let current = state.continuation
                state.continuation = nil
                return (current, state.requestID)
            }
            if let requestID {
                storage.imageManager.cancelImageRequest(requestID)
            }
            pendingContinuation?.resume(returning: nil)
        }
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
