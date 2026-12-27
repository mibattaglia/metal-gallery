import CoreGraphics
import Foundation
import Photos

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

public struct PhotosPhotoSource: PhotoSource {
    // PHFetchResult is an immutable snapshot and PHCachingImageManager is thread-safe for concurrent requests.
    private struct Storage: @unchecked Sendable {
        let fetchResult: PHFetchResult<PHAsset>?
        let imageManager: PHCachingImageManager
        let requestsAuthorizationIfNeeded: Bool
    }

    private let storage: Storage
    public let count: Int

    init(imageManager: PHCachingImageManager = PHCachingImageManager()) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .authorized || status == .limited {
            self.init(
                fetchResult: Self.fetchDefaultLibraryAssets(),
                imageManager: imageManager,
                requestsAuthorizationIfNeeded: false
            )
        } else {
            self.init(
                fetchResult: nil,
                imageManager: imageManager,
                requestsAuthorizationIfNeeded: status == .notDetermined
            )
        }
    }

    init(
        fetchResult: PHFetchResult<PHAsset>?,
        imageManager: PHCachingImageManager = PHCachingImageManager(),
        requestsAuthorizationIfNeeded: Bool = false
    ) {
        self.storage = Storage(
            fetchResult: fetchResult,
            imageManager: imageManager,
            requestsAuthorizationIfNeeded: requestsAuthorizationIfNeeded
        )
        self.count = fetchResult?.count ?? 0
    }

    public func id(at index: Int) -> String {
        guard let fetchResult = storage.fetchResult, index >= 0, index < count else {
            preconditionFailure("PhotosPhotoSource index out of bounds")
        }
        return fetchResult.object(at: index).localIdentifier
    }

    public func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
        guard
            let fetchResult = storage.fetchResult,
            index >= 0,
            index < count,
            pixelSize > 0,
            !Task.isCancelled
        else {
            return nil
        }
        let (stream, continuation) = AsyncStream<CGImage?>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        let requestID = storage.imageManager.requestImage(
            for: fetchResult.object(at: index),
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

    private static func fetchDefaultLibraryAssets() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return PHAsset.fetchAssets(with: .image, options: options)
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
        guard !delta.isEmpty, let fetchResult = storage.fetchResult else { return }
        let options = Self.makeImageRequestOptions()
        if let stopped = delta.stopped {
            let assets = Self.assets(in: stopped.ranges, from: fetchResult, limit: count)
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
            let assets = Self.assets(in: started.ranges, from: fetchResult, limit: count)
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
        imageManager: PHCachingImageManager = PHCachingImageManager()
    ) -> PhotosPhotoSource {
        PhotosPhotoSource(imageManager: imageManager)
    }

    public static func photos(
        _ fetchResult: PHFetchResult<PHAsset>,
        imageManager: PHCachingImageManager = PHCachingImageManager()
    ) -> PhotosPhotoSource {
        PhotosPhotoSource(fetchResult: fetchResult, imageManager: imageManager)
    }
}

extension PhotosPhotoSource: ObservingPhotoSource {
    private final class ChangeForwarder: NSObject, PHPhotoLibraryChangeObserver, Sendable {
        private let continuation: AsyncStream<PHChange>.Continuation
        init(continuation: AsyncStream<PHChange>.Continuation) { self.continuation = continuation }
        func photoLibraryDidChange(_ changeInstance: PHChange) { continuation.yield(changeInstance) }
    }

    func makeChangeStream() -> AsyncStream<PhotoSourceChange<String>> {
        let storage = self.storage
        return AsyncStream { continuation in
            let task = Task {
                if storage.fetchResult == nil {
                    guard storage.requestsAuthorizationIfNeeded else {
                        continuation.finish()
                        return
                    }
                    let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    guard !Task.isCancelled, granted == .authorized || granted == .limited else {
                        continuation.finish()
                        return
                    }
                } else {
                    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    guard !Task.isCancelled, status == .authorized || status == .limited else {
                        continuation.finish()
                        return
                    }
                }

                let (rawChanges, rawContinuation) = AsyncStream<PHChange>.makeStream()
                let forwarder = ChangeForwarder(continuation: rawContinuation)
                PHPhotoLibrary.shared().register(forwarder)
                defer { PHPhotoLibrary.shared().unregisterChangeObserver(forwarder) }

                var fetchResult: PHFetchResult<PHAsset>
                if let existing = storage.fetchResult {
                    fetchResult = existing
                } else {
                    let fetched = Self.fetchDefaultLibraryAssets()
                    fetchResult = fetched
                    continuation.yield(
                        PhotoSourceChange(
                            updatedSource: PhotosPhotoSource(
                                fetchResult: fetched,
                                imageManager: storage.imageManager
                            ),
                            requiresFullReload: true
                        )
                    )
                }

                for await changeInstance in rawChanges {
                    guard let details = changeInstance.changeDetails(for: fetchResult) else {
                        continue
                    }
                    fetchResult = details.fetchResultAfterChanges
                    let updatedSource = PhotosPhotoSource(
                        fetchResult: fetchResult,
                        imageManager: storage.imageManager
                    )
                    if details.hasIncrementalChanges {
                        let removedIDs = Set(details.removedObjects.map(\.localIdentifier))
                        let invalidatedIDs = Set(
                            details.changedObjects.lazy
                                .filter { changeInstance.changeDetails(for: $0)?.assetContentChanged == true }
                                .map(\.localIdentifier)
                        )
                        continuation.yield(
                            PhotoSourceChange(
                                updatedSource: updatedSource,
                                removedIDs: removedIDs,
                                invalidatedIDs: invalidatedIDs
                            )
                        )
                    } else {
                        continuation.yield(
                            PhotoSourceChange(
                                updatedSource: updatedSource,
                                requiresFullReload: true
                            )
                        )
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
