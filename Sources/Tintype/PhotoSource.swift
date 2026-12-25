import CoreGraphics
import Foundation
import Photos
import os

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

public struct PhotoSource<ID: Hashable & Sendable>: Sendable {
    let count: Int
    private let idAt: @Sendable (Int) -> ID
    private let thumbnailLoader: @Sendable (Int, Int) async -> CGImage?
    private let preheatHandler: (@Sendable (PreheatWindowTracker.Delta) -> Void)?

    public init(
        count: Int,
        idAt: @escaping @Sendable (Int) -> ID,
        loadThumbnail: @escaping @Sendable (Int, Int) async -> CGImage?
    ) {
        self.init(count: count, idAt: idAt, loadThumbnail: loadThumbnail, preheat: nil)
    }

    init(
        count: Int,
        idAt: @escaping @Sendable (Int) -> ID,
        loadThumbnail: @escaping @Sendable (Int, Int) async -> CGImage?,
        preheat: (@Sendable (PreheatWindowTracker.Delta) -> Void)?
    ) {
        precondition(count >= 0, "PhotoSource count must be non-negative")
        self.count = count
        self.idAt = idAt
        self.thumbnailLoader = loadThumbnail
        self.preheatHandler = preheat
    }

    func id(at index: Int) -> ID {
        precondition(index >= 0 && index < count, "PhotoSource index out of bounds")
        return idAt(index)
    }

    func loadThumbnail(at index: Int, pixelSize: Int) async -> CGImage? {
        guard index >= 0, index < count, pixelSize > 0 else { return nil }
        return await thumbnailLoader(index, pixelSize)
    }

    func applyPreheat(_ delta: PreheatWindowTracker.Delta) {
        guard !delta.isEmpty else { return }
        preheatHandler?(delta)
    }
}

extension PhotoSource where ID == String {
    private struct PhotoKitBox: @unchecked Sendable {
        let fetchResult: PHFetchResult<PHAsset>
        let imageManager: PHCachingImageManager
    }

    private struct PhotoRequestGate {
        var continuation: CheckedContinuation<CGImage?, Never>?
        var requestID: PHImageRequestID?
        var isCancelled = false
    }

    public static func photos(
        _ fetchResult: PHFetchResult<PHAsset>,
        imageManager: PHCachingImageManager = PHCachingImageManager()
    ) -> Self {
        let box = PhotoKitBox(fetchResult: fetchResult, imageManager: imageManager)
        let count = fetchResult.count

        return PhotoSource(
            count: count,
            idAt: { index in
                box.fetchResult.object(at: index).localIdentifier
            },
            loadThumbnail: { index, pixelSize in
                guard !Task.isCancelled else { return nil }
                let asset = box.fetchResult.object(at: index)
                let targetSize = CGSize(width: pixelSize, height: pixelSize)
                let options = Self.makeImageRequestOptions()
                let gate = OSAllocatedUnfairLock(initialState: PhotoRequestGate())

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

                        let requestID = box.imageManager.requestImage(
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
                            box.imageManager.cancelImageRequest(requestID)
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
                        box.imageManager.cancelImageRequest(requestID)
                    }
                    pendingContinuation?.resume(returning: nil)
                }
            },
            preheat: { delta in
                let options = Self.makeImageRequestOptions()
                if let stopped = delta.stopped {
                    let assets = Self.assets(in: stopped.ranges, from: box.fetchResult, limit: count)
                    if !assets.isEmpty {
                        box.imageManager.stopCachingImages(
                            for: assets,
                            targetSize: CGSize(width: stopped.pixelSize, height: stopped.pixelSize),
                            contentMode: .aspectFill,
                            options: options
                        )
                    }
                }
                if let started = delta.started {
                    let assets = Self.assets(in: started.ranges, from: box.fetchResult, limit: count)
                    if !assets.isEmpty {
                        box.imageManager.startCachingImages(
                            for: assets,
                            targetSize: CGSize(width: started.pixelSize, height: started.pixelSize),
                            contentMode: .aspectFill,
                            options: options
                        )
                    }
                }
            }
        )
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
