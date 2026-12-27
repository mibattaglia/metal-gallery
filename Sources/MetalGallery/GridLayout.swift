import CoreGraphics

struct GridLayout: Equatable, Sendable {
    static let defaultColumns = 4

    let itemCount: Int
    let columns: Int
    let tileSize: CGFloat
    let originY: CGFloat

    init(
        itemCount: Int,
        columns: Int = Self.defaultColumns,
        viewportWidth: CGFloat,
        contentOffsetY: CGFloat = 0,
        topInset: CGFloat = 0
    ) {
        precondition(itemCount >= 0, "itemCount must be non-negative")
        precondition(columns >= 1, "columns must be positive")
        self.itemCount = itemCount
        self.columns = columns
        self.tileSize = viewportWidth > 0 ? viewportWidth / CGFloat(columns) : 0
        self.originY = topInset - contentOffsetY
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
        let column = index % columns
        let row = index / columns
        return CGRect(
            x: CGFloat(column) * tileSize,
            y: originY + CGFloat(row) * tileSize,
            width: tileSize,
            height: tileSize
        )
    }

    func itemIndex(at viewportPoint: CGPoint) -> Int? {
        guard itemCount > 0, tileSize > 0 else { return nil }
        let localX = viewportPoint.x
        let localY = viewportPoint.y - originY
        guard localX >= 0, localX < gridWidth, localY >= 0, localY < contentHeight else {
            return nil
        }
        let column = Int(localX / tileSize)
        let row = Int(localY / tileSize)
        guard column >= 0, column < columns, row >= 0 else { return nil }
        let index = row * columns + column
        return index < itemCount ? index : nil
    }

    /// Nearest valid cell index for continuous drag gestures (such as drag-to-select)
    /// so sweeping near or past screen edges does not drop the gesture.
    func clampedItemIndex(near viewportPoint: CGPoint) -> Int? {
        guard itemCount > 0, tileSize > 0 else { return nil }
        let localX = viewportPoint.x
        let localY = viewportPoint.y - originY
        let column = min(max(0, Int(floor(localX / tileSize))), columns - 1)
        let row = min(max(0, Int(floor(localY / tileSize))), rowCount - 1)
        return min(row * columns + column, itemCount - 1)
    }

    func visibleIndexRange(viewportHeight: CGFloat, overscanRows: Int = 0) -> Range<Int> {
        precondition(overscanRows >= 0, "overscanRows must be non-negative")
        guard itemCount > 0, tileSize > 0, viewportHeight > 0 else {
            return 0..<0
        }

        let localMinY = -originY
        let localMaxY = viewportHeight - originY

        let firstRow = Int(floor(localMinY / tileSize)) - overscanRows
        let lastRowExclusive = Int(ceil(localMaxY / tileSize)) + overscanRows

        let totalRows = rowCount
        let clampedFirstRow = max(0, min(totalRows, firstRow))
        let clampedLastRow = max(clampedFirstRow, min(totalRows, lastRowExclusive))

        let lower = min(itemCount, clampedFirstRow * columns)
        let upper = min(itemCount, clampedLastRow * columns)
        return lower < upper ? (lower..<upper) : (0..<0)
    }
}
