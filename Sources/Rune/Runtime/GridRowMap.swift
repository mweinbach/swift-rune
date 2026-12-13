/// Sparse index of the item and logical row of each full-width break.
/// Ordinary grids need no entries. Both directions take O(log sections).
internal struct GridRowMap: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let item: Int
        let row: Int
        let height: Float?
    }
    private(set) var breaks: [Entry] = []
    private(set) var totalRows = 0

    init() {}

    init(count: Int, columns: Int, fullRows: [GridFullRow]?) {
        guard count > 0, columns > 0, let fullRows, !fullRows.isEmpty else { return }
        var next = 0
        for entry in fullRows {
            if entry.item >= count { break }
            guard entry.item >= next else { continue }
            totalRows += Self.rows(for: entry.item - next, columns: columns)
            breaks.append(Entry(item: entry.item, row: totalRows, height: entry.height))
            totalRows += 1
            next = entry.item + 1
        }
        if isActive { totalRows += Self.rows(for: count - next, columns: columns) }
    }

    private static func rows(for count: Int, columns: Int) -> Int {
        guard columns > 0, count > 0 else { return count }
        return 1 + (count - 1) / columns
    }

    var isActive: Bool { !breaks.isEmpty }
    var estimatedBytes: Int { breaks.capacity * MemoryLayout<Entry>.stride }

    func rowCount(count: Int, columns: Int) -> Int {
        isActive ? totalRows : Self.rows(for: count, columns: columns)
    }

    private func partition(_ less: (Entry) -> Bool) -> Int {
        var lo = 0, hi = breaks.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if less(breaks[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func row(of item: Int, columns: Int) -> Int {
        guard isActive else { return item / max(1, columns) }
        let index = partition { $0.item < item }
        if index < breaks.count, breaks[index].item == item { return breaks[index].row }
        if index == 0 { return item / max(1, columns) }
        let base = breaks[index - 1]
        return base.row + 1 + (item - base.item - 1) / max(1, columns)
    }

    func items(on row: Int, count: Int, columns: Int) -> Range<Int> {
        let cols = max(1, columns)
        guard row >= 0, row < rowCount(count: count, columns: cols) else { return count..<count }
        guard isActive else {
            let start = row * cols
            return start..<(start + min(count - start, cols))
        }
        let index = partition { $0.row < row }
        if index < breaks.count, breaks[index].row == row {
            let item = breaks[index].item
            return item..<(item + 1)
        }
        let first = index == 0 ? 0 : breaks[index - 1].item + 1
        let firstRow = index == 0 ? 0 : breaks[index - 1].row + 1
        let limit = index < breaks.count ? breaks[index].item : count
        let start = first + (row - firstRow) * cols
        return start..<(start + min(limit - start, cols))
    }

    func fullRow(_ row: Int) -> Entry? {
        let index = partition { $0.row < row }
        return index < breaks.count && breaks[index].row == row ? breaks[index] : nil
    }

    func nextFullRow(after row: Int) -> Int? {
        let index = partition { $0.row <= row }
        return index < breaks.count ? breaks[index].row : nil
    }
}
