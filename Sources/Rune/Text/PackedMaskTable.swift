// Keep the persisted 40-byte key and 56-byte record layout independent of
// the compact lookup table. Display profile is part of identity in Swift;
// storing its two bytes beside the flags avoids rounding every key to 40.
extension MaskCache {
    struct PackedKey: Hashable, Sendable {
        let font: UInt64
        let coords: UInt64
        let size: UInt32
        let dilation: UInt32
        let meta: UInt64

        init?(_ key: StableKey) {
            guard key.isRepresentable else { return nil }
            font = key.font
            coords = key.coords
            size = key.size
            dilation = key.dilation
            var bits = UInt64(key.glyph & StableKey.glyphMask)
            bits |= UInt64(key.index) << 24
            bits |= UInt64(key.subpx) << 40
            bits |= UInt64(key.subpy) << 46
            bits |= UInt64(key.apple) << 48
            bits |= UInt64(key.skew) << 56
            if key.bold { bits |= 1 << 62 }
            if key.color { bits |= 1 << 63 }
            meta = bits
        }

        func stable(profile: UInt16) -> StableKey {
            let glyph = font == iconFont ? UInt32(coords >> 32) : UInt32(truncatingIfNeeded: meta) & StableKey.glyphMask
            return StableKey(
                font: font, index: UInt32((meta >> 24) & 0xffff), glyph: glyph, size: size,
                coords: coords, dilation: dilation, subpx: UInt8((meta >> 40) & 63),
                subpy: UInt8((meta >> 46) & 3), apple: UInt8(truncatingIfNeeded: meta >> 48),
                skew: UInt8((meta >> 56) & 63), bold: (meta & (1 << 62)) != 0,
                color: (meta >> 63) != 0, displayProfileBits: profile
            )
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(font)
            hasher.combine(coords)
            hasher.combine(UInt64(size) | UInt64(dilation) << 32)
            hasher.combine(meta)
        }
    }

    struct PackedEntry: Equatable, Sendable {
        let offset: UInt32
        let width: UInt16
        let height: UInt16
        let left: Int16
        let top: Int16
        let profile: UInt16
        let flags: UInt8

        init?(_ entry: Entry, profile: UInt16) {
            guard let at = UInt32(exactly: entry.offset), let w = UInt16(exactly: entry.width),
                  let h = UInt16(exactly: entry.height), let l = Int16(exactly: entry.left),
                  let t = Int16(exactly: entry.top) else { return nil }
            offset = at
            width = w
            height = h
            left = l
            top = t
            self.profile = profile
            flags = (entry.lcd ? 1 : 0) | (entry.color ? 2 : 0) | (entry.verticalLcd ? 4 : 0)
        }

        var entry: Entry {
            Entry(width: UInt32(width), height: UInt32(height), left: Int32(left), top: Int32(top),
                  lcd: flags & 1 != 0, verticalLcd: flags & 4 != 0, color: flags & 2 != 0,
                  offset: Int(offset))
        }
    }

    /// Rows stay in their on-disk order so merging a previous launch does
    /// not require a second copy of the keys. Slots hold one-based indices.
    struct PackedTable: Sendable, Equatable {
        struct Row: Sendable, Equatable {
            let key: PackedKey
            let value: PackedEntry
            var stable: StableKey { key.stable(profile: value.profile) }
        }

        private(set) var rows: [Row] = []
        private var slots: [UInt32] = []

        init(capacity: Int = 0) {
            guard capacity > 0 else { return }
            rows.reserveCapacity(capacity)
            var slotCount = 2
            while slotCount < capacity + (capacity + 1) / 2 { slotCount *= 2 }
            slots = [UInt32](repeating: 0, count: slotCount)
        }

        private func index(of key: PackedKey, profile: UInt16) -> Int {
            var hash = Hasher()
            key.hash(into: &hash)
            hash.combine(profile)
            let mask = slots.count - 1
            var index = hash.finalize() & mask
            while slots[index] != 0 {
                let row = rows[Int(slots[index]) - 1]
                if row.key == key, row.value.profile == profile { return index }
                index = (index + 1) & mask
            }
            return index
        }

        mutating func insert(_ key: PackedKey, _ value: PackedEntry) -> Bool {
            guard rows.count + 1 < slots.count else { return false }
            let i = index(of: key, profile: value.profile)
            guard slots[i] == 0 else { return false }
            rows.append(Row(key: key, value: value))
            slots[i] = UInt32(rows.count)
            return true
        }

        func lookup(_ key: StableKey) -> Entry? {
            guard !rows.isEmpty, let packed = PackedKey(key) else { return nil }
            let row = slots[index(of: packed, profile: key.displayProfileBits)]
            return row == 0 ? nil : rows[Int(row) - 1].value.entry
        }

        var retainedBytes: Int {
            rows.capacity * MemoryLayout<Row>.stride + slots.capacity * MemoryLayout<UInt32>.stride
        }
    }
}
