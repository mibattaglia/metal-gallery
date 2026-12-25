import CoreGraphics

struct GridZoomSteps: Equatable, Sendable {
    static let applePhotosDefault = GridZoomSteps([1, 3, 5, 9, 13])

    struct PinchBracket: Equatable, Sendable {
        let coarseColumns: Int
        let denseColumns: Int
        let tileSize: CGFloat
        let progress: CGFloat

        var isTransitioning: Bool {
            coarseColumns != denseColumns && progress > 0 && progress < 1
        }

        var coarseAlpha: CGFloat {
            guard isTransitioning else { return 1 }
            let t = min(max(progress / 0.75, 0), 1)
            let smooth = t * t * (3 - 2 * t)
            return 1 - smooth
        }
    }

    let values: [Int]

    init(_ steps: [Int]) {
        let valid = Set(steps.filter { $0 >= 1 }).sorted()
        self.values = valid.isEmpty ? [1, 3, 5, 9, 13] : valid
    }

    private var minColumns: Int { values[0] }
    private var maxColumns: Int { values[values.count - 1] }

    func nearestStep(to requestedColumns: Int) -> Int {
        var best = values[0]
        var bestDistance = abs(best - requestedColumns)
        for step in values.dropFirst() {
            let distance = abs(step - requestedColumns)
            if distance < bestDistance {
                best = step
                bestDistance = distance
            }
        }
        return best
    }

    func tileSize(forColumns columns: Int, viewportWidth: CGFloat) -> CGFloat {
        guard viewportWidth > 0, columns > 0 else { return 0 }
        return viewportWidth / CGFloat(columns)
    }

    func clampedTileSize(_ rawTileSize: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        guard viewportWidth > 0 else { return 0 }
        let minTile = viewportWidth / CGFloat(maxColumns)
        let maxTile = viewportWidth / CGFloat(minColumns)
        return min(max(rawTileSize, minTile), maxTile)
    }

    func bracket(forTileSize rawTileSize: CGFloat, viewportWidth: CGFloat) -> PinchBracket {
        guard viewportWidth > 0 else {
            return PinchBracket(
                coarseColumns: minColumns,
                denseColumns: minColumns,
                tileSize: 0,
                progress: 0
            )
        }

        let clamped = clampedTileSize(rawTileSize, viewportWidth: viewportWidth)
        let epsilon: CGFloat = 1e-4

        for index in values.indices {
            let step = values[index]
            let stepTile = viewportWidth / CGFloat(step)
            if abs(clamped - stepTile) <= epsilon {
                return PinchBracket(
                    coarseColumns: step,
                    denseColumns: step,
                    tileSize: stepTile,
                    progress: 0
                )
            }
            if index + 1 < values.count {
                let nextStep = values[index + 1]
                let nextTile = viewportWidth / CGFloat(nextStep)
                if clamped < stepTile && clamped > nextTile {
                    let progress = (stepTile - clamped) / (stepTile - nextTile)
                    return PinchBracket(
                        coarseColumns: step,
                        denseColumns: nextStep,
                        tileSize: clamped,
                        progress: progress
                    )
                }
            }
        }

        return PinchBracket(
            coarseColumns: maxColumns,
            denseColumns: maxColumns,
            tileSize: clamped,
            progress: 0
        )
    }

    func snapColumns(
        forTileSize rawTileSize: CGFloat,
        scaleVelocity: CGFloat = 0,
        viewportWidth: CGFloat
    ) -> Int {
        let velocityFactor = 1 + min(max(scaleVelocity * 0.12, -0.35), 0.35)
        let projected = bracket(
            forTileSize: rawTileSize * velocityFactor,
            viewportWidth: viewportWidth
        )
        guard projected.isTransitioning else { return projected.coarseColumns }
        return projected.progress < 0.5 ? projected.coarseColumns : projected.denseColumns
    }
}

struct GridLayerLayout: Equatable, Sendable {
    let itemCount: Int
    let columns: Int
    let tileSize: CGFloat
    let origin: CGPoint
    let alpha: CGFloat

    init(
        itemCount: Int,
        columns: Int,
        tileSize: CGFloat,
        origin: CGPoint = .zero,
        alpha: CGFloat = 1
    ) {
        self.itemCount = max(0, itemCount)
        self.columns = max(1, columns)
        self.tileSize = max(0, tileSize)
        self.origin = origin
        self.alpha = min(max(alpha, 0), 1)
    }

    static func scrolled(
        itemCount: Int,
        columns: Int,
        viewportWidth: CGFloat,
        contentOffsetY: CGFloat,
        topInset: CGFloat = 0
    ) -> GridLayerLayout {
        let safeColumns = max(1, columns)
        let tileSize = viewportWidth > 0 ? viewportWidth / CGFloat(safeColumns) : 0
        return GridLayerLayout(
            itemCount: itemCount,
            columns: safeColumns,
            tileSize: tileSize,
            origin: CGPoint(x: 0, y: topInset - contentOffsetY),
            alpha: 1
        )
    }

    static func anchored(
        itemCount: Int,
        columns: Int,
        tileSize: CGFloat,
        anchorIndex: Int,
        anchorViewportPoint: CGPoint,
        viewportSize: CGSize,
        clampHorizontalToViewport: Bool,
        alpha: CGFloat = 1
    ) -> GridLayerLayout {
        let safeColumns = max(1, columns)
        let safeTile = max(0, tileSize)
        let safeCount = max(0, itemCount)

        guard safeCount > 0, safeTile > 0 else {
            return GridLayerLayout(
                itemCount: safeCount,
                columns: safeColumns,
                tileSize: safeTile,
                origin: .zero,
                alpha: alpha
            )
        }

        let clampedAnchor = min(max(0, anchorIndex), safeCount - 1)
        let col = clampedAnchor % safeColumns
        let row = clampedAnchor / safeColumns

        var originX = anchorViewportPoint.x - (CGFloat(col) + 0.5) * safeTile
        var originY = anchorViewportPoint.y - (CGFloat(row) + 0.5) * safeTile

        let gridWidth = CGFloat(safeColumns) * safeTile
        if clampHorizontalToViewport, viewportSize.width > 0 {
            if gridWidth >= viewportSize.width {
                originX = min(0, max(viewportSize.width - gridWidth, originX))
            } else {
                originX = min(viewportSize.width - gridWidth, max(0, originX))
            }
        }

        let rowCount = (safeCount + safeColumns - 1) / safeColumns
        let contentHeight = CGFloat(rowCount) * safeTile
        if viewportSize.height > 0 {
            if contentHeight >= viewportSize.height {
                originY = min(0, max(viewportSize.height - contentHeight, originY))
            } else {
                originY = 0
            }
        }

        return GridLayerLayout(
            itemCount: safeCount,
            columns: safeColumns,
            tileSize: safeTile,
            origin: CGPoint(x: originX, y: originY),
            alpha: alpha
        )
    }

    var rowCount: Int {
        guard itemCount > 0 else { return 0 }
        return (itemCount + columns - 1) / columns
    }

    private var gridWidth: CGFloat {
        CGFloat(columns) * tileSize
    }

    var contentHeight: CGFloat {
        CGFloat(rowCount) * tileSize
    }

    func rect(forItemAt index: Int) -> CGRect {
        precondition(index >= 0 && index < itemCount, "Index out of bounds")
        let col = index % columns
        let row = index / columns
        return CGRect(
            x: origin.x + CGFloat(col) * tileSize,
            y: origin.y + CGFloat(row) * tileSize,
            width: tileSize,
            height: tileSize
        )
    }

    func itemIndex(at viewportPoint: CGPoint) -> Int? {
        guard itemCount > 0, tileSize > 0 else { return nil }
        let localX = viewportPoint.x - origin.x
        let localY = viewportPoint.y - origin.y
        guard localX >= 0, localX < gridWidth, localY >= 0, localY < contentHeight else {
            return nil
        }
        let col = Int(localX / tileSize)
        let row = Int(localY / tileSize)
        guard col >= 0, col < columns, row >= 0 else { return nil }
        let index = row * columns + col
        return index < itemCount ? index : nil
    }

    /// Nearest valid cell index for continuous drag gestures (such as drag-to-select)
    /// so sweeping near or past screen edges does not drop the gesture.
    func clampedItemIndex(near viewportPoint: CGPoint) -> Int? {
        guard itemCount > 0, tileSize > 0 else { return nil }
        let localX = viewportPoint.x - origin.x
        let localY = viewportPoint.y - origin.y
        let col = min(max(0, Int(floor(localX / tileSize))), columns - 1)
        let row = min(max(0, Int(floor(localY / tileSize))), rowCount - 1)
        return min(row * columns + col, itemCount - 1)
    }

    func visibleIndexRange(in viewportSize: CGSize, overscanRows: Int = 0) -> Range<Int> {
        guard
            itemCount > 0,
            tileSize > 0,
            viewportSize.width > 0,
            viewportSize.height > 0,
            origin.x < viewportSize.width,
            origin.x + gridWidth > 0
        else {
            return 0..<0
        }

        let overscan = max(0, overscanRows)
        let localMinY = -origin.y
        let localMaxY = viewportSize.height - origin.y

        let firstRow = Int(floor(localMinY / tileSize)) - overscan
        let lastRowExclusive = Int(ceil(localMaxY / tileSize)) + overscan

        let totalRows = rowCount
        let clampedFirstRow = max(0, min(totalRows, firstRow))
        let clampedLastRow = max(clampedFirstRow, min(totalRows, lastRowExclusive))

        let lower = min(itemCount, clampedFirstRow * columns)
        let upper = min(itemCount, clampedLastRow * columns)
        return lower..<upper
    }

    func contentOffsetY(
        keepingAnchor index: Int,
        atViewportY viewportY: CGFloat,
        viewportHeight: CGFloat,
        topInset: CGFloat = 0
    ) -> CGFloat {
        guard itemCount > 0, tileSize > 0 else { return -topInset }
        let clampedIndex = min(max(0, index), itemCount - 1)
        let row = clampedIndex / columns
        let rawOffset = topInset + (CGFloat(row) + 0.5) * tileSize - viewportY
        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight - viewportHeight)
        return min(max(rawOffset, minOffset), maxOffset)
    }
}
