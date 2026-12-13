extension ScrollAnchor {
    static func capture(
        in index: RowExtentIndex, origin: Double, padding: Double = 0,
        keyAt: (Int) -> String?
    ) -> Self? {
        guard origin.isFinite, padding.isFinite else { return nil }
        let row = index.firstEnding(after: origin, padding: padding)
        guard row < index.count, let key = keyAt(row) else { return nil }
        return Self(key, localOffset: origin - (padding + index.offset(of: row)))
    }

    func resolve(
        in index: RowExtentIndex, padding: Double = 0, indexOf: (String) -> Int?
    ) -> Double? {
        guard padding.isFinite, localOffset.isFinite,
              let row = indexOf(key), (0..<index.count).contains(row) else { return nil }
        return max(0, padding + index.offset(of: row) + localOffset)
    }

    func delta(
        in index: RowExtentIndex, origin: Double, padding: Double = 0,
        indexOf: (String) -> Int?
    ) -> Double {
        guard origin.isFinite, let target = resolve(in: index, padding: padding, indexOf: indexOf) else { return 0 }
        return target - origin
    }
}
