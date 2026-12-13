import RuneMotion

/// A native tooltip tag is valid only for its original rectangle and text.
/// A duplicate declaration consumes just one previously registered tag.
enum MacHelpRegions {
    struct Item: Equatable {
        let rect: SIMD4<Float>
        let text: String
    }

    private struct Key: Hashable {
        let rect: SIMD4<UInt32>
        let text: String

        init?(_ item: Item) {
            var packed = SIMD4<UInt32>.zero
            for i in 0..<4 {
                let value = item.rect[i]
                if value.isNaN { return nil }
                packed[i] = value == 0 ? 0 : value.bitPattern
            }
            rect = packed
            text = item.text
        }
    }

    static func snapped(_ rect: MotionRect, text: String, zoom: Float, scale: Float) -> Item? {
        let raw = SIMD4(rect.x, rect.y, rect.x + rect.width, rect.y + rect.height)
        let pixels = (raw * zoom * scale).rounded(.toNearestOrAwayFromZero) / scale
        guard pixels.z > pixels.x, pixels.w > pixels.y,
              pixels.x.isFinite, pixels.y.isFinite, pixels.z.isFinite, pixels.w.isFinite else { return nil }
        return Item(rect: pixels, text: text)
    }

    /// Most redraws leave every registered region in place. Check in paint
    /// order without allocating a second copy or building a hash table.
    static func matchesInOrder(
        count: Int, current: (Int) -> Item,
        raw: [(MotionRect, String)], zoom: Float = 1, scale: Float
    ) -> Bool {
        var index = 0
        for (rect, text) in raw {
            guard let item = snapped(rect, text: text, zoom: zoom, scale: scale) else { continue }
            guard index < count, current(index) == item else { return false }
            index += 1
        }
        return index == count
    }

    static func match(have: [Item], want: [Item]) -> [Int?] {
        var result = [Int?](repeating: nil, count: have.count)
        if have.isEmpty || want.isEmpty { return result }
        var heads = [Key: Int](minimumCapacity: want.count)
        var next = [Int](repeating: -1, count: want.count)
        for i in want.indices.reversed() {
            if let key = Key(want[i]) {
                next[i] = heads.updateValue(i, forKey: key) ?? -1
            }
        }
        for i in have.indices {
            guard let key = Key(have[i]), let target = heads[key], target >= 0 else { continue }
            result[i] = target
            heads[key] = next[target]
        }
        return result
    }
}
