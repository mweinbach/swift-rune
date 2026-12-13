import Foundation
#if os(Windows)
import WinSDK
#endif

/// Persisted Windfoil mask cache format (`RUNEMSK1`, format v2), bounded LRU-by-recency encode/decode,
/// font-identity hashing, and background save cadence machine (`rune::text::mask_cache`).
public struct MaskCache: Sendable, Equatable {
    /// Magic header (`"RUNEMSK1"`).
    public static let magic: [UInt8] = Array("RUNEMSK1".utf8)
    /// Binary format version.
    public static let format: UInt32 = 2
    /// Default serialized mask byte budget (1 MiB).
    public static let budget: Int = 1 << 20
    /// Seconds after the first frame before the first write.
    public static let settleInterval: TimeInterval = 3.0
    /// Seconds between subsequent writes when new masks are placed.
    public static let betweenInterval: TimeInterval = 30.0
    /// Sentinel font identity (`"runeicon"` little-endian) under which cached icon masks are stored (`mask_cache.rs`, upstream #1685).
    public static let iconFont: UInt64 = 0x6e6f_6369_656e_7572

    internal static let keyBytes = 40
    public static let entryBytes = 56

    /// Stable cross-launch mask key (`rune::text::mask_cache::StableKey`).
    public struct StableKey: Hashable, Sendable, Equatable {
        public var font: UInt64
        public var index: UInt32
        public var glyph: UInt32
        public var size: UInt32
        public var coords: UInt64
        public var dilation: UInt32
        public var subpx: UInt8
        public var subpy: UInt8
        public var apple: UInt8
        public var skew: UInt8
        public var bold: Bool
        public var color: Bool
        /// Packed display-profile discriminator (subpixel layout, FIR filter mode, OLED mode,
        /// and quantized gamma/contrast bucket). Encoded in the two formerly reserved bytes
        /// (offsets `38...39`, little-endian), keeping full binary compatibility when `0`.
        public var displayProfileBits: UInt16

        public init(
            font: UInt64,
            index: UInt32 = 0,
            glyph: UInt32,
            size: UInt32,
            coords: UInt64 = 0,
            dilation: UInt32 = 0,
            subpx: UInt8 = 0,
            subpy: UInt8 = 0,
            apple: UInt8 = 0,
            skew: UInt8 = 0,
            bold: Bool = false,
            color: Bool = false,
            displayProfileBits: UInt16 = 0
        ) {
            self.font = font
            self.index = index
            self.glyph = glyph
            self.size = size
            self.coords = coords
            self.dilation = dilation
            self.subpx = subpx
            self.subpy = subpy
            self.apple = apple
            self.skew = skew
            self.bold = bold
            self.color = color
            self.displayProfileBits = displayProfileBits
        }

        /// Stable cross-launch key for a monochrome `SVGIcon` at packed `size` word (canvas, shortfall,
        /// facing) and a separate quantized stroke scale.
        public static func icon(_ icon: SVGIcon, size: UInt32) -> StableKey {
            self.icon(icon, size: size, strokeScaleQ: SVGStrokeScale.defaultQ)
        }

        public static func icon(_ icon: SVGIcon, size: UInt32, strokeScaleQ: UInt16) -> StableKey {
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            @inline(__always) func mix(_ byte: UInt8) {
                h ^= UInt64(byte)
                h &*= 0x0000_0100_0000_01b3
            }
            if let body = icon.body {
                mix(1)
                for b in body.utf8 { mix(b) }
            } else {
                mix(0)
                for p in icon.paths {
                    for b in p.utf8 { mix(b) }
                    mix(0xFF)
                }
                if let sw = icon.strokeWidth {
                    var bits = sw.bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { for b in $0 { mix(b) } }
                }
            }
            var vbBits = icon.viewBox.bitPattern.littleEndian
            withUnsafeBytes(of: &vbBits) { for b in $0 { mix(b) } }
            return StableKey(
                font: MaskCache.iconFont,
                index: UInt32(strokeScaleQ),
                glyph: UInt32(truncatingIfNeeded: h >> 32),
                size: size,
                coords: h,
                dilation: 0,
                subpx: 0,
                subpy: 0,
                apple: 0,
                skew: 0,
                bold: false,
                color: false,
                displayProfileBits: 0
            )
        }

        // Format 2 kept the full symbol digest in the glyph field. The
        // packed runtime key only needs 24 bits, and the other eight can
        // always be recovered from coords. Reject inconsistent records so
        // narrowing an untrusted key can never alias a valid cache entry.
        internal static let glyphMask: UInt32 = 0x00ff_ffff

        internal var isRepresentable: Bool {
            guard index <= UInt32(UInt16.max), subpx < 64, subpy < 4, skew < 64 else { return false }
            if font == MaskCache.iconFont {
                return glyph == UInt32(truncatingIfNeeded: coords >> 32)
            }
            return glyph <= Self.glyphMask
        }

        internal func encode(into out: inout [UInt8]) {
            appendLE(font, to: &out)
            appendLE(coords, to: &out)
            appendLE(index, to: &out)
            appendLE(glyph, to: &out)
            appendLE(size, to: &out)
            appendLE(dilation, to: &out)
            out.append(subpx)
            out.append(subpy)
            out.append(apple)
            out.append(skew)
            out.append(bold ? 1 : 0)
            out.append(color ? 1 : 0)
            out.append(UInt8(truncatingIfNeeded: displayProfileBits))
            out.append(UInt8(truncatingIfNeeded: displayProfileBits >> 8))
        }

        internal static func decode(from slice: ArraySlice<UInt8>) -> StableKey? {
            guard slice.count >= keyBytes else { return nil }
            let base = slice.startIndex
            let key = StableKey(
                font: readU64LE(slice, at: base),
                index: readU32LE(slice, at: base + 16),
                glyph: readU32LE(slice, at: base + 20),
                size: readU32LE(slice, at: base + 24),
                coords: readU64LE(slice, at: base + 8),
                dilation: readU32LE(slice, at: base + 28),
                subpx: slice[base + 32],
                subpy: slice[base + 33],
                apple: slice[base + 34],
                skew: slice[base + 35],
                bold: slice[base + 36] != 0,
                color: slice[base + 37] != 0,
                displayProfileBits: UInt16(slice[base + 38]) | (UInt16(slice[base + 39]) << 8)
            )
            return key.isRepresentable ? key : nil
        }
    }

    /// Stored mask metadata and offset inside `data`.
    ///
    /// `width` and `height` are **packed atlas texel dimensions**:
    /// - Grayscale (`!lcd && !color`): `width × height` R8 bytes (`1` byte/texel).
    /// - Horizontal LCD (`lcd && !verticalLcd`): `width = 3 * logicalWidth`, `height = logicalHeight`
    ///   R8 bytes in spatial `[left, center, right]` order.
    /// - Vertical LCD (`lcd && verticalLcd`): `width = logicalWidth`, `height = 3 * logicalHeight`
    ///   R8 bytes in spatial `[top, center, bottom]` order.
    /// - Color (`color`): `width × height × 4` RGBA8 bytes.
    public struct Entry: Sendable, Equatable {
        public var width: UInt32
        public var height: UInt32
        public var left: Int32
        public var top: Int32
        public var lcd: Bool
        /// True when `lcd` is packed 3× vertically (`width × 3*logicalHeight`, VRGB/VBGR) instead
        /// of 3× horizontally (`3*logicalWidth × height`, RGB/BGR). Stored in bit 31 of the
        /// serialized `height` word (`0` for all legacy horizontal/grayscale/color entries).
        public var verticalLcd: Bool
        public var color: Bool
        public var offset: Int

        /// Logical pixel width (dividing packed `width` by 3 for horizontal LCD masks).
        public var logicalWidth: UInt32 {
            (lcd && !verticalLcd) ? (width / 3) : width
        }

        /// Logical pixel height (dividing packed `height` by 3 for vertical LCD masks).
        public var logicalHeight: UInt32 {
            (lcd && verticalLcd) ? (height / 3) : height
        }

        /// Byte length of this entry's rasterized mask, saturated to avoid arithmetic overflow
        /// on corrupt cache files (`mask_cache.rs::Entry::len`). Because `width` and `height`
        /// store packed atlas texel dimensions (already 3× on the subpixel axis for LCD entries),
        /// the R8 payload size is `width * height`, and RGBA color payload size is `width * height * 4`.
        public var byteCount: Int {
            guard let w = Int(exactly: width), let h = Int(exactly: height) else { return Int.max }
            let (texels, of1) = w.multipliedReportingOverflow(by: h)
            if of1 { return Int.max }
            let (total, of2) = texels.multipliedReportingOverflow(by: color ? 4 : 1)
            return of2 ? Int.max : total
        }

        public init(
            width: UInt32,
            height: UInt32,
            left: Int32,
            top: Int32,
            lcd: Bool = false,
            verticalLcd: Bool = false,
            color: Bool = false,
            offset: Int = 0
        ) {
            self.width = width
            self.height = height
            self.left = left
            self.top = top
            self.lcd = lcd
            self.verticalLcd = verticalLcd
            self.color = color
            self.offset = offset
        }
    }

    /// Input entry used when serializing a snapshot.
    ///
    /// `width` and `height` use the same packed atlas texel dimensions as `Entry`.
    public struct SnapshotEntry: Sendable, Equatable {
        public var key: StableKey
        public var width: UInt32
        public var height: UInt32
        public var left: Int32
        public var top: Int32
        public var lcd: Bool
        public var verticalLcd: Bool
        public var color: Bool
        public var bytes: [UInt8]

        public init(
            key: StableKey,
            width: UInt32,
            height: UInt32,
            left: Int32,
            top: Int32,
            lcd: Bool = false,
            verticalLcd: Bool = false,
            color: Bool = false,
            bytes: [UInt8]
        ) {
            self.key = key
            self.width = width
            self.height = height
            self.left = left
            self.top = top
            self.lcd = lcd
            self.verticalLcd = verticalLcd
            self.color = color
            self.bytes = bytes
        }

        /// Validated constructor for a horizontal 3×-wide LCD mask (`3 * logicalWidth × logicalHeight` R8 bytes).
        public static func horizontalLCD(
            key: StableKey,
            logicalWidth: UInt32,
            logicalHeight: UInt32,
            left: Int32,
            top: Int32,
            bytes: [UInt8]
        ) -> SnapshotEntry? {
            let (packedW, ofW) = logicalWidth.multipliedReportingOverflow(by: 3)
            guard !ofW, packedW <= UInt32(GlyphAtlas.atlasSize), logicalHeight <= UInt32(GlyphAtlas.atlasSize) else {
                return nil
            }
            let (expected, ofLen) = Int(packedW).multipliedReportingOverflow(by: Int(logicalHeight))
            guard !ofLen, bytes.count == expected else { return nil }
            return SnapshotEntry(
                key: key,
                width: packedW,
                height: logicalHeight,
                left: left,
                top: top,
                lcd: true,
                verticalLcd: false,
                color: false,
                bytes: bytes
            )
        }

        /// Validated constructor for a vertical 3×-tall LCD mask (`logicalWidth × 3 * logicalHeight` R8 bytes).
        public static func verticalLCD(
            key: StableKey,
            logicalWidth: UInt32,
            logicalHeight: UInt32,
            left: Int32,
            top: Int32,
            bytes: [UInt8]
        ) -> SnapshotEntry? {
            let (packedH, ofH) = logicalHeight.multipliedReportingOverflow(by: 3)
            guard !ofH, logicalWidth <= UInt32(GlyphAtlas.atlasSize), packedH <= UInt32(GlyphAtlas.atlasSize) else {
                return nil
            }
            let (expected, ofLen) = Int(logicalWidth).multipliedReportingOverflow(by: Int(packedH))
            guard !ofLen, bytes.count == expected else { return nil }
            return SnapshotEntry(
                key: key,
                width: logicalWidth,
                height: packedH,
                left: left,
                top: top,
                lcd: true,
                verticalLcd: true,
                color: false,
                bytes: bytes
            )
        }
    }

    private let table: PackedTable
    public let data: [UInt8]
    public let hasColor: Bool

    /// Materialize the public collection views on demand. The renderer and
    /// the next save use the packed table directly.
    public var entries: [StableKey: Entry] {
        Dictionary(uniqueKeysWithValues: table.rows.lazy.map { ($0.stable, $0.value.entry) })
    }
    public var order: [StableKey] { table.rows.map { $0.stable } }

    public init() {
        self.init(table: PackedTable(), data: [], hasColor: false)
    }

    private init(table: PackedTable, data: [UInt8], hasColor: Bool) {
        self.table = table
        self.data = data
        self.hasColor = hasColor
    }

    public var count: Int { table.rows.count }
    public var isEmpty: Bool { table.rows.isEmpty }
    internal var retainedBytes: Int { table.retainedBytes + data.capacity }
    internal func lookup(_ key: StableKey) -> Entry? { table.lookup(key) }

    public func bytes(for key: StableKey) -> ArraySlice<UInt8>? {
        guard let e = table.lookup(key) else { return nil }
        return bytes(for: e)
    }

    /// Whitespace has an empty rectangle. Nonempty alpha, LCD and RGBA
    /// rectangles containing only zeros came from a missing outline and
    /// cannot be reused as a successful rasterization.
    static func hasInk(width: UInt32, height: UInt32, bytes: ArraySlice<UInt8>) -> Bool {
        width == 0 || height == 0 || bytes.contains { $0 != 0 }
    }

    internal func bytes(for e: Entry) -> ArraySlice<UInt8>? {
        let (end, overflow) = e.offset.addingReportingOverflow(e.byteCount)
        guard !overflow, e.offset >= 0, end <= data.count else { return nil }
        let bytes = data[e.offset..<end]
        return Self.hasInk(width: e.width, height: e.height, bytes: bytes) ? bytes : nil
    }

    /// Decodes `bytes` against `buildStamp()` (returns an empty cache when disabled or mismatched).
    public static func decode(_ bytes: [UInt8]) -> MaskCache {
        decode(bytes, stamp: buildStamp()) ?? MaskCache()
    }

    /// Decodes `bytes` against an explicit `stamp`, returning `nil` on header/stamp/length mismatch.
    public static func decode(_ bytes: [UInt8], stamp: UInt64?) -> MaskCache? {
        guard let stamp else { return nil }
        let headerSize = magic.count + 4 + 8 + 4
        guard bytes.count >= headerSize else { return nil }
        guard Array(bytes[0..<magic.count]) == magic else { return nil }
        let restOffset = magic.count
        guard readU32LE(bytes[...], at: restOffset) == format else { return nil }
        guard readU64LE(bytes[...], at: restOffset + 4) == stamp else { return nil }
        guard let count = Int(exactly: readU32LE(bytes[...], at: restOffset + 12)) else { return nil }
        let tableStart = headerSize
        // A count or an entry larger than the bytes that hold it is no cache: checked arithmetic
        // prevents corrupt files from overflowing table or mask sizes (`46dfcd834`).
        let (tableLen, tableMulOF) = count.multipliedReportingOverflow(by: entryBytes)
        guard !tableMulOF else { return nil }
        let (tableEnd, tableAddOF) = tableStart.addingReportingOverflow(tableLen)
        guard !tableAddOF, tableEnd <= bytes.count else { return nil }

        var table = PackedTable(capacity: count)
        var hasColor = false

        var offset = 0
        for idx in 0..<count {
            let recStart = tableStart + idx * entryBytes
            let metaBase = recStart + keyBytes
            let wl = readU32LE(bytes[...], at: metaBase)
            let hl = readU32LE(bytes[...], at: metaBase + 4)
            let left = Int32(bitPattern: readU32LE(bytes[...], at: metaBase + 8))
            let top = Int32(bitPattern: readU32LE(bytes[...], at: metaBase + 12))
            let w = wl & 0x3FFF_FFFF
            let lcd = (wl >> 31) != 0
            let color = ((wl >> 30) & 1) != 0
            let h = hl & 0x7FFF_FFFF
            let verticalLcd = (hl >> 31) != 0
            guard !(verticalLcd && !lcd), !(lcd && color) else {
                return nil
            }
            // A mask wider or taller than an atlas page is no cache, whatever the file claims.
            guard w <= UInt32(GlyphAtlas.atlasSize), h <= UInt32(GlyphAtlas.atlasSize) else {
                return nil
            }

            let entry = Entry(
                width: w,
                height: h,
                left: left,
                top: top,
                lcd: lcd,
                verticalLcd: verticalLcd,
                color: color,
                offset: offset
            )
            let byteCount = entry.byteCount
            guard byteCount >= 0 else { return nil }
            let (nextOffset, offsetOF) = offset.addingReportingOverflow(byteCount)
            guard !offsetOF, nextOffset <= bytes.count - tableEnd else { return nil }
            // A stale key or bearing from an older build only invalidates
            // that mask. Advance its payload offset even when skipping it.
            if hasInk(width: w, height: h, bytes: bytes[(tableEnd + offset)..<(tableEnd + nextOffset)]),
               let stable = StableKey.decode(from: bytes[recStart..<(recStart + keyBytes)]),
               let key = PackedKey(stable), let value = PackedEntry(entry, profile: stable.displayProfileBits) {
                guard table.insert(key, value) else { return nil }
                hasColor = hasColor || color
            }
            offset = nextOffset
        }

        let payload = Array(bytes[tableEnd...])
        guard offset == payload.count else { return nil }
        return MaskCache(table: table, data: payload, hasColor: hasColor)
    }

    /// Encodes `items` followed by unseen `earlier` entries up to `budget`.
    public static func encode(
        stamp: UInt64,
        items: [SnapshotEntry],
        earlier: MaskCache? = nil,
        budget: Int = Self.budget
    ) -> [UInt8] {
        var table: [UInt8] = []
        var data: [UInt8] = []
        var seen: Set<StableKey> = []

        func add(
            key: StableKey,
            width: UInt32,
            height: UInt32,
            left: Int32,
            top: Int32,
            lcd: Bool,
            verticalLcd: Bool,
            color: Bool,
            bytes: ArraySlice<UInt8>
        ) {
            guard !(verticalLcd && !lcd), !(lcd && color) else { return }
            guard width <= UInt32(GlyphAtlas.atlasSize), height <= UInt32(GlyphAtlas.atlasSize) else { return }
            guard key.isRepresentable, Int16(exactly: left) != nil, Int16(exactly: top) != nil,
                  UInt32(exactly: data.count) != nil, table.count / entryBytes < UInt32.max,
                  table.count <= budget, Self.entryBytes <= budget - table.count,
                  data.count <= budget - table.count - Self.entryBytes,
                  bytes.count <= budget - table.count - Self.entryBytes - data.count else { return }
            guard hasInk(width: width, height: height, bytes: bytes), seen.insert(key).inserted else { return }
            key.encode(into: &table)
            let wFlags = (width & 0x3FFF_FFFF)
                | (lcd ? (UInt32(1) << 31) : 0)
                | (color ? (UInt32(1) << 30) : 0)
            let hFlags = (height & 0x7FFF_FFFF)
                | (verticalLcd ? (UInt32(1) << 31) : 0)
            appendLE(wFlags, to: &table)
            appendLE(hFlags, to: &table)
            appendLE(UInt32(bitPattern: left), to: &table)
            appendLE(UInt32(bitPattern: top), to: &table)
            data.append(contentsOf: bytes)
        }

        for item in items {
            let expectedLen = Entry(
                width: item.width,
                height: item.height,
                left: item.left,
                top: item.top,
                lcd: item.lcd,
                verticalLcd: item.verticalLcd,
                color: item.color
            ).byteCount
            guard expectedLen != Int.max, item.bytes.count == expectedLen else { continue }
            add(
                key: item.key,
                width: item.width,
                height: item.height,
                left: item.left,
                top: item.top,
                lcd: item.lcd,
                verticalLcd: item.verticalLcd,
                color: item.color,
                bytes: item.bytes[...]
            )
        }

        if let earlier {
            for row in earlier.table.rows {
                let e = row.value.entry
                guard let slice = earlier.bytes(for: e) else { continue }
                add(
                    key: row.stable,
                    width: e.width,
                    height: e.height,
                    left: e.left,
                    top: e.top,
                    lcd: e.lcd,
                    verticalLcd: e.verticalLcd,
                    color: e.color,
                    bytes: slice
                )
            }
        }

        let count = UInt32(table.count / entryBytes)
        var out: [UInt8] = []
        out.reserveCapacity(magic.count + 16 + table.count + data.count)
        out.append(contentsOf: magic)
        appendLE(format, to: &out)
        appendLE(stamp, to: &out)
        appendLE(count, to: &out)
        out.append(contentsOf: table)
        out.append(contentsOf: data)
        return out
    }

    // MARK: - Process-Wide Handoff & Build Stamp

    private final class GlobalStorage: @unchecked Sendable {
        let lock = NSLock()
        var sink: (@Sendable ([UInt8]) -> Void)?
    }

    private static let global = GlobalStorage()

    /// Offers serialized mask bytes saved by an earlier launch.
    public static func offer(_ bytes: [UInt8]) {
        OfferedMaskSlot.shared.set(decode(bytes))
    }

    /// Returns the most recently offered cache, if any.
    public static func currentOffered() -> MaskCache? {
        OfferedMaskSlot.shared.get()?.cache
    }

    /// Registers the sink that receives serialized caches when a write triggers (first registration wins).
    public static func saveWith(_ sink: @escaping @Sendable ([UInt8]) -> Void) {
        global.lock.lock()
        if global.sink == nil {
            global.sink = sink
        }
        global.lock.unlock()
    }

    internal static func currentSink() -> (@Sendable ([UInt8]) -> Void)? {
        global.lock.lock()
        defer { global.lock.unlock() }
        return global.sink
    }

    /// This build's link timestamp on Windows PE binaries; `nil` on platforms without an embedded PE stamp.
    public static func buildStamp() -> UInt64? {
        #if os(Windows)
        return runningImageStamp
        #else
        return nil
        #endif
    }

    #if os(Windows)
    private static let runningImageStamp: UInt64? = {
        // GetModuleHandleW(nil) returns the mapped executable's DOS header.
        // The PE header and COFF timestamp belong to the same live mapping.
        guard let module = GetModuleHandleW(nil) else { return nil }
        let base = UnsafeRawPointer(module)
        return imageStamp { base.loadUnaligned(fromByteOffset: $0, as: UInt32.self) }
    }()
    #endif

    internal static func imageStamp(readWord: (Int) -> UInt32?) -> UInt64? {
        guard let magic = readWord(0), magic & 0xffff == 0x5a4d,
              let pe = readWord(0x3c), pe >= 0x40, pe < 0x7fff_fff0,
              readWord(Int(pe)) == 0x0000_4550,
              let stamp = readWord(Int(pe) + 8), stamp != 0 else { return nil }
        return UInt64(stamp)
    }

    /// Stable cross-launch font identity over length, leading/trailing 64 KiB, and `head` table when SFNT.
    public static func fontIdentity(_ bytes: [UInt8]) -> UInt64 {
        GlyphAtlas.fontIdentityHash(Data(bytes))
    }
}

/// Top-level convenience matching `rune::text::mask_cache::offer`.
public func offer(_ bytes: [UInt8]) {
    MaskCache.offer(bytes)
}

/// Top-level convenience matching `rune::text::mask_cache::save_with`.
public func saveWith(_ sink: @escaping @Sendable ([UInt8]) -> Void) {
    MaskCache.saveWith(sink)
}

/// Top-level convenience matching `rune::text::mask_cache::build_stamp`.
public func buildStamp() -> UInt64? {
    MaskCache.buildStamp()
}

/// Thread-safe boolean completion flag used by `MaskCacheSaving`.
public final class MaskCacheAtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    public init(_ initial: Bool = false) {
        self.flag = initial
    }

    public func load() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    public func store(_ value: Bool) {
        lock.lock()
        flag = value
        lock.unlock()
    }
}

/// Explicit state machine scheduling when a `TextSystem` writes its glyph mask cache (`Saving`).
public enum MaskCacheSaving: Sendable {
    public enum Event: Sendable, Equatable {
        case frame(now: TimeInterval, placed: UInt64)
        case poll(now: TimeInterval, placed: UInt64)
        case settle(now: TimeInterval)
    }

    public enum Effect: Sendable, Equatable {
        case write
        case wakeIn(TimeInterval)
    }

    case unstarted
    case settling(since: TimeInterval)
    case writing(done: MaskCacheAtomicFlag, placed: UInt64)
    case written(at: TimeInterval, placed: UInt64)

    public mutating func step(_ event: Event) -> [Effect] {
        let now: TimeInterval
        let placed: UInt64
        let isFrame: Bool
        switch event {
        case .settle(let t):
            if case .writing(let done, let count) = self, done.load() {
                self = .written(at: t, placed: count)
            }
            return []
        case .frame(let t, let p):
            now = t
            placed = p
            isFrame = true
        case .poll(let t, let p):
            now = t
            placed = p
            isFrame = false
        }

        switch self {
        case .unstarted where isFrame:
            self = .settling(since: now)
            return [.wakeIn(MaskCache.settleInterval)]
        case .settling(let since) where now - since >= MaskCache.settleInterval:
            return [.write]
        case .writing(let done, let p) where done.load():
            self = .written(at: now, placed: p)
            return []
        case .written(let at, let p) where p != placed && now - at >= MaskCache.betweenInterval:
            return [.write]
        default:
            return []
        }
    }

    public mutating func markWriting(done: MaskCacheAtomicFlag, placed: UInt64) {
        self = .writing(done: done, placed: placed)
    }
}

// MARK: - Little-Endian Binary Helpers

private func appendLE(_ value: UInt32, to out: inout [UInt8]) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
}

private func appendLE(_ value: UInt64, to out: inout [UInt8]) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
}

private func readU32LE(_ bytes: ArraySlice<UInt8>, at index: Int) -> UInt32 {
    UInt32(bytes[index])
        | (UInt32(bytes[index + 1]) << 8)
        | (UInt32(bytes[index + 2]) << 16)
        | (UInt32(bytes[index + 3]) << 24)
}

private func readU64LE(_ bytes: ArraySlice<UInt8>, at index: Int) -> UInt64 {
    UInt64(readU32LE(bytes, at: index))
        | (UInt64(readU32LE(bytes, at: index + 4)) << 32)
}
