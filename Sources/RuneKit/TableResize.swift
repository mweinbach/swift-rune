import Foundation
import Rune

/// Interior dividers trade width. Use one delta for the two columns so the
/// opposite edges remain fixed even when the pointer passes either limit.
enum TableResize {
    static func pairDelta(
        left: Float, leftMin: Float, leftMax: Float,
        right: Float, rightMin: Float, rightMax: Float, dx: Float
    ) -> Float {
        let l = left.isFinite ? left : leftMin
        let r = right.isFinite ? right : rightMin
        let lo = fmaxf(leftMin - l, r - fmaxf(rightMin, rightMax))
        let hi = fminf(fmaxf(leftMin, leftMax) - l, r - rightMin)
        return lo <= hi ? min(hi, max(lo, dx.isFinite ? dx : 0)) : 0
    }

    static func clampPair(
        left: Float, leftMin: Float, leftMax: Float,
        right: Float, rightMin: Float, rightMax: Float, dx: Float
    ) -> (Float, Float) {
        let d = pairDelta(left: left, leftMin: leftMin, leftMax: leftMax,
                          right: right, rightMin: rightMin, rightMax: rightMax, dx: dx)
        let l = left.isFinite ? left : leftMin
        let r = right.isFinite ? right : rightMin
        return (clampColumnWidth(l + d, min: leftMin, max: leftMax),
                clampColumnWidth(r - d, min: rightMin, max: rightMax))
    }
}

extension TableState {
    mutating func reportHeaderWidth(_ value: Float, tx: inout Tx) {
        let width = value.isFinite && value > 0 ? value : 0
        if headerWidth == width || widths.isEmpty { tx.liveOnly() }
        headerWidth = width
    }

    private func startResize(_ col: TableCol, fallback: Float? = nil) -> ColumnDrag {
        let current = columnWidth(col.sourceKey)
        let width = current.map(col.clamp) ?? measuredColumnWidth(col.sourceKey)
            ?? col.fixedWidth.map(col.clamp) ?? fallback ?? col.min
        return ColumnDrag(id: col.id, restore: current, from: width)
    }

    mutating func resetDividerWidths(_ left: String, _ right: String?) {
        resetColumnWidth(left)
        if let right { resetColumnWidth(right) }
    }

    private mutating func restore(_ start: ColumnDrag) {
        if let width = start.restore {
            setColumnWidth(start.id, width)
        } else {
            resetColumnWidth(start.id)
        }
    }

    private mutating func applyResize(
        _ start: ColumnDrag, left: TableCol, right: TableCol?, dx: Float
    ) {
        if let adjacent = resizeRight, let right {
            let d = TableResize.pairDelta(
                left: start.from, leftMin: left.min, leftMax: left.max,
                right: adjacent.from, rightMin: right.min, rightMax: right.max, dx: dx)
            let w1 = left.clamp(start.from + d)
            let w2 = right.clamp(adjacent.from - d)
            // A constrained drag or a return to the start must leave originally
            // flexible columns flexible instead of pinning their measured widths.
            if d == 0 || (w1 == start.from && w2 == adjacent.from) {
                restore(start)
                restore(adjacent)
                return
            }
            setColumnWidth(start.id, w1)
            setColumnWidth(adjacent.id, w2)
        } else {
            let width = left.clamp(start.from + (dx.isFinite ? dx : 0))
            if width == start.from { restore(start) }
            else { setColumnWidth(start.id, width) }
        }
    }

    mutating func resizeDrag(_ left: TableCol, right: TableCol? = nil, drag d: Drag, defaultWidth: Float? = nil) {
        switch d.phase {
        case .down:
            let start = startResize(left, fallback: defaultWidth)
            resizeRight = right.map { startResize($0) }
            resizeMoved = false
            resize.press(start, at: d.window)
        case .move:
            guard let start = resize.moved(to: d.window) else { return }
            resizeMoved = true
            applyResize(start, left: left, right: right, dx: d.delta.x)
        case .up:
            defer { resizeRight = nil; resizeMoved = false }
            guard let start = resize.release() else { return }
            if d.cancelled() {
                restore(start)
                if let adjacent = resizeRight { restore(adjacent) }
            } else if resizeMoved || (d.delta.x.isFinite && d.delta.x != 0) {
                applyResize(start, left: left, right: right, dx: d.delta.x)
            }
        }
    }
}

/// Recover the pre-drag distribution of free space after a flexible column
/// becomes fixed. Fractional grow factors need the original free-space ratio.
private struct TableFlexItem {
    let weight: Float
    let lower: Float
    let upper: Float
    let overridden: Bool
    var frozen: Float?

    /// Freeze min/max violations in the direction of the net violation
    /// (CSS Flexbox §9.7). Each pass eliminates at least one active item.
    static func freeze(_ items: inout [Self], target: (Self) -> Float) -> Bool {
        let epsilon: Float = 0.0001
        var total: Float = 0
        for item in items where item.frozen == nil {
            let width = target(item)
            let violation = min(item.upper, max(item.lower, width)) - width
            if abs(violation) > epsilon { total += violation }
        }
        var any = false
        for i in items.indices where items[i].frozen == nil {
            let width = target(items[i])
            let clamped = min(items[i].upper, max(items[i].lower, width))
            let violation = clamped - width
            guard abs(violation) > epsilon,
                  abs(total) <= epsilon || (violation > 0) == (total > 0) else { continue }
            items[i].frozen = clamped
            any = true
        }
        return any
    }

    static func solve(
        _ items: inout [Self], free: Float, fullFill: () -> Float?
    ) -> Float? {
        for _ in 0...items.count {
            var active: Float = 0
            var overridden: Float = 0
            var frozen: Float = 0
            var frozenOverrides: Float = 0
            for item in items {
                if let w = item.frozen {
                    if item.overridden { frozenOverrides += w } else { frozen += w }
                } else if item.overridden {
                    overridden += item.weight
                } else {
                    active += item.weight
                }
            }
            let remaining = free - frozen
            if active + overridden >= 1 {
                guard active > 0, remaining > 0 else { return nil }
                let unit = remaining / active
                guard unit.isFinite else { return nil }
                if !freeze(&items, target: { $0.weight * unit }) { return fullFill() }
            } else {
                guard overridden < 1 else { return nil }
                let original = (free + frozenOverrides) / (1 - overridden)
                guard original.isFinite else { return nil }
                let pool = active > 0 ? min(original * active, max(0, remaining)) : 0
                let changed = freeze(&items) { item in
                    if item.overridden { return item.weight * original }
                    return active > 0 ? item.weight / active * pool : 0
                }
                if !changed {
                    let scale = original / free
                    return scale.isFinite && scale > 1 ? min(scale, 1_000_000) : nil
                }
            }
        }
        return nil
    }
}

extension TableState {
    func normalizeVisibleFlexWeights(_ columns: inout [TableCol]) {
        for i in columns.indices { columns[i].layoutFlex = nil }
        guard !widths.isEmpty else { return }

        var items: [TableFlexItem] = []
        var remaining: Float = 0
        var overridden: Float = 0
        var minWeight: Float = .infinity
        var fixed: Float = 0
        var capped = false
        for column in columns {
            let value = columnWidth(column.sourceKey)
            if case .flex(let g) = column.width, g.isFinite, g > 0 {
                let lower = column.min.isFinite ? max(0, column.min) : 0
                let upper = column.max.isNaN ? Float.infinity : max(lower, column.max)
                items.append(.init(weight: g, lower: lower, upper: upper, overridden: value != nil))
                if let value {
                    overridden += g
                    fixed += column.clamp(value)
                    if column.max.isFinite { capped = true }
                } else {
                    remaining += g
                    minWeight = min(minWeight, g)
                }
            } else {
                fixed += column.clamp(value ?? column.fixedWidth ?? column.min)
            }
        }
        guard remaining > 0, overridden > 0 else { return }
        func fullFill() -> Float? {
            guard minWeight < 1 else { return nil }
            let reciprocal = 1 / minWeight
            if reciprocal.isFinite, (remaining * reciprocal).isFinite, reciprocal <= 1_000_000 {
                return reciprocal
            }
            guard remaining < 1 else { return nil }
            let scale = 2 / remaining
            return scale.isFinite && scale > 1 ? scale : nil
        }

        let factor: Float?
        if headerWidth.isFinite, headerWidth > 0 {
            let free = headerWidth - fixed
            guard free > 0 else { return }
            factor = TableFlexItem.solve(&items, free: free, fullFill: fullFill)
        } else if remaining + overridden >= 1 {
            factor = capped ? nil : fullFill()
        } else {
            factor = overridden < 1 ? 1 / (1 - overridden) : nil
        }
        guard let factor, factor.isFinite, factor > 1 else { return }
        for i in columns.indices where columnWidth(columns[i].sourceKey) == nil {
            guard case .flex(let g) = columns[i].width else { continue }
            let scaled = g * factor
            if scaled.isFinite, scaled > 0 { columns[i].layoutFlex = scaled }
        }
    }
}
