struct PreheatWindowTracker: Equatable, Sendable {
    struct Delta: Equatable, Sendable {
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

        var isEmpty: Bool {
            stopped == nil && started == nil
        }
    }

    private var currentWindow: Range<Int> = 0..<0
    private var currentPixelSize: Int = 0

    mutating func update(
        window rawWindow: Range<Int>,
        pixelSize: Int,
        itemCount: Int
    ) -> Delta {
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
                : Delta.Batch(ranges: [currentWindow], pixelSize: currentPixelSize)
            let started = Delta.Batch(ranges: [clampedWindow], pixelSize: pixelSize)
            currentWindow = clampedWindow
            currentPixelSize = pixelSize
            return Delta(stopped: stopped, started: started)
        }

        if clampedWindow == currentWindow {
            return Delta()
        }

        let removed = Self.subtract(currentWindow, minus: clampedWindow)
        let added = Self.subtract(clampedWindow, minus: currentWindow)
        currentWindow = clampedWindow
        return Delta(
            stopped: removed.isEmpty ? nil : Delta.Batch(ranges: removed, pixelSize: pixelSize),
            started: added.isEmpty ? nil : Delta.Batch(ranges: added, pixelSize: pixelSize)
        )
    }

    mutating func reset() -> Delta {
        guard !currentWindow.isEmpty else {
            currentPixelSize = 0
            return Delta()
        }
        let stopped = Delta.Batch(ranges: [currentWindow], pixelSize: currentPixelSize)
        currentWindow = 0..<0
        currentPixelSize = 0
        return Delta(stopped: stopped, started: nil)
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
