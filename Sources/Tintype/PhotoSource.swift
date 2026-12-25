import CoreGraphics
import Foundation
import Photos
import os

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

struct PreheatDelta: Equatable, Sendable {
    struct Batch: Equatable, Sendable {
        let ranges: [Range<Int>]
        let pixelSize: Int

        fileprivate init(ranges: [Range<Int>], pixelSize: Int) {
            self.ranges = ranges.filter { !$0.isEmpty }
            self.pixelSize = pixelSize
        }
    }

    let stopped: Batch?
    let started: Batch?

    fileprivate init(stopped: Batch? = nil, started: Batch? = nil) {
        self.stopped = (stopped?.ranges.isEmpty == false) ? stopped : nil
        self.started = (started?.ranges.isEmpty == false) ? started : nil
    }

    fileprivate var isEmpty: Bool {
        stopped == nil && started == nil
    }
}

struct PreheatWindowTracker: Equatable, Sendable {
    private var currentWindow: Range<Int> = 0..<0
    private var currentPixelSize: Int = 0

    mutating func update(
        window rawWindow: Range<Int>,
        pixelSize: Int,
        itemCount: Int
    ) -> PreheatDelta {
        let safeCount = max(0, itemCount)
        let lower = min(max(0, rawWindow.lowerBound), safeCount)
        let upper = min(max(lower, rawWindow.upperBound), safeCount)
        let clampedWindow = (pixelSize > 0) ? (lower..<upper) : (0..<0)

        if clampedWindow.isEmpty {
            return reset()
        }

        if currentWindow.isEmpty || currentPixelSize != pixelSize {
            let stopped =
                currentWindow.isEmpty
                ? nil
                : PreheatDelta.Batch(ranges: [currentWindow], pixelSize: currentPixelSize)
            let started = PreheatDelta.Batch(ranges: [clampedWindow], pixelSize: pixelSize)
            currentWindow = clampedWindow
            currentPixelSize = pixelSize
            return PreheatDelta(stopped: stopped, started: started)
        }

        if clampedWindow == currentWindow {
            return PreheatDelta()
        }

        let removed = Self.subtract(currentWindow, minus: clampedWindow)
        let added = Self.subtract(clampedWindow, minus: currentWindow)
        currentWindow = clampedWindow
        return PreheatDelta(
            stopped: removed.isEmpty ? nil : PreheatDelta.Batch(ranges: removed, pixelSize: pixelSize),
            started: added.isEmpty ? nil : PreheatDelta.Batch(ranges: added, pixelSize: pixelSize)
        )
    }

    mutating func reset() -> PreheatDelta {
        guard !currentWindow.isEmpty else {
            currentPixelSize = 0
            return PreheatDelta()
        }
        let stopped = PreheatDelta.Batch(ranges: [currentWindow], pixelSize: currentPixelSize)
        currentWindow = 0..<0
        currentPixelSize = 0
        return PreheatDelta(stopped: stopped, started: nil)
    }

    private static func subtract(_ lhs: Range<Int>, minus rhs: Range<Int>) -> [Range<Int>] {
        guard !lhs.isEmpty else { return [] }
        if rhs.isEmpty || rhs.upperBound <= lhs.lowerBound || rhs.lowerBound >= lhs.upperBound {
            return [lhs]
        }
        var remaining: [Range<Int>] = []
        if lhs.lowerBound < rhs.lowerBound {
            remaining.append(lhs.lowerBound..<rhs.lowerBound)
        }
        if rhs.upperBound < lhs.upperBound {
            remaining.append(rhs.upperBound..<lhs.upperBound)
        }
        return remaining
    }
}

public struct PhotoSource<ID: Hashable & Sendable>: Sendable {
    let count: Int
    private let idAt: @Sendable (Int) -> ID
    private let thumbnailLoader: @Sendable (Int, Int) async -> CGImage?
    private let preheatHandler: (@Sendable (PreheatDelta) -> Void)?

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
        preheat: (@Sendable (PreheatDelta) -> Void)?
    ) {
        self.count = max(0, count)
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

    func applyPreheat(_ delta: PreheatDelta) {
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
                let options = Self.makeImageRequestOptions(pixelSize: pixelSize)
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
                            if let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool,
                                isDegraded,
                                options.deliveryMode != .fastFormat
                            {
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
                if let stopped = delta.stopped {
                    let assets = Self.assets(in: stopped.ranges, from: box.fetchResult, limit: count)
                    if !assets.isEmpty {
                        box.imageManager.stopCachingImages(
                            for: assets,
                            targetSize: CGSize(width: stopped.pixelSize, height: stopped.pixelSize),
                            contentMode: .aspectFill,
                            options: Self.makeImageRequestOptions(pixelSize: stopped.pixelSize)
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
                            options: Self.makeImageRequestOptions(pixelSize: started.pixelSize)
                        )
                    }
                }
            }
        )
    }

    private static func makeImageRequestOptions(pixelSize: Int) -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode =
            pixelSize <= TextureTier.micro.pixelSize ? .fastFormat : .highQualityFormat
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
