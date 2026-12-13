import Foundation
import RunePerf

// MARK: - Shaper-Verified Tabular-Digit Template Fast Path (crates/rune-text/src/layout/tabular.rs + tables.rs)

/// OpenType / AAT table inspection verifying fail-closed that a font has no digit kerning,
/// contextual digit substitution, or mixed-digit ligatures (`tabular/tables.rs`).
public enum TabularTableVerifier: Sendable {
    /// OpenType defaults for a single LTR Latin/Common run. Apply the family
    /// settings first and the same final code-ligature exclusions as shaping.
    static func activeFeatureTags(style: TextStyle, defaults: [FontFeature]) -> Set<String> {
        var tags: Set<String> = [
            "abvm", "blwm", "calt", "ccmp", "clig", "curs", "dist", "kern", "liga", "locl",
            "ltra", "ltrm", "mark", "mkmk", "rand", "rclt", "rlig", "rvrn"
        ]
        func apply(_ list: [FontFeature]) {
            for item in list where item.isValid {
                if item.value == 0 { tags.remove(item.tag) }
                else { tags.insert(item.tag) }
            }
        }
        apply(defaults)
        apply(SpanStyle.parseCSSFeatures(style.shapingFeatures(monospace: style.family.isMonospace)))
        return tags
    }

    private static func readU16BE(_ data: [UInt8], at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readU32BE(_ data: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    /// Locates OpenType/TrueType table slices inside `fontData` (handling both single-font SFNT
    /// and TrueType Collection `ttcf` at `faceIndex`).
    public static func tableDirectory(in fontData: Data, faceIndex: Int = 0) -> [String: Range<Int>]? {
        let bytes = [UInt8](fontData)
        guard bytes.count >= 12 else { return nil }
        let tag0 = String(decoding: bytes[0..<4], as: UTF8.self)
        var headerOffset = 0
        if tag0 == "ttcf" {
            guard let numFonts = readU32BE(bytes, at: 8), faceIndex >= 0, faceIndex < Int(numFonts),
                  let off = readU32BE(bytes, at: 12 + faceIndex * 4) else { return nil }
            headerOffset = Int(off)
        }
        guard let numTables = readU16BE(bytes, at: headerOffset + 4) else { return nil }
        var tables: [String: Range<Int>] = [:]
        tables.reserveCapacity(Int(numTables))
        let recordsStart = headerOffset + 12
        for i in 0..<Int(numTables) {
            let rec = recordsStart + i * 16
            guard rec + 16 <= bytes.count else { return nil }
            let tag = String(decoding: bytes[rec..<(rec + 4)], as: UTF8.self)
            guard let offset = readU32BE(bytes, at: rec + 8),
                  let length = readU32BE(bytes, at: rec + 12) else { return nil }
            let lo = Int(offset)
            let hi = lo + Int(length)
            guard lo >= 0, hi <= bytes.count else { return nil }
            tables[tag] = lo..<hi
        }
        return tables
    }

    /// Fail-closed check for tabular-digit templating safety on a font face (`tables::verify_run_tables`):
    /// rejects fonts with AAT `morx`/`mort`/`kerx` tables, or unsupported/unparsed legacy `kern`
    /// affecting any of `digitGlyphIDs`.
    public static func verifyRunTables(
        fontData: Data,
        faceIndex: Int = 0,
        digitGlyphIDs: Set<UInt32>,
        hasFracOrDligFeature: Bool = false
    ) -> Bool {
        guard !hasFracOrDligFeature else { return false }
        guard let tables = tableDirectory(in: fontData, faceIndex: faceIndex) else { return false }
        // Fail closed on AAT morphing / extended kerning tables.
        if tables["morx"] != nil || tables["mort"] != nil || tables["kerx"] != nil {
            return false
        }
        // Check legacy `kern` format-0 subtables for any pair involving a digit glyph.
        if let kernRange = tables["kern"] {
            let start = fontData.startIndex + kernRange.lowerBound
            let end = fontData.startIndex + kernRange.upperBound
            guard start >= fontData.startIndex, end <= fontData.endIndex, start <= end else { return false }
            let bytes = [UInt8](fontData[start..<end])
            guard bytes.count >= 4,
                  let version = readU16BE(bytes, at: 0),
                  let nTables = readU16BE(bytes, at: 2) else { return false }
            if version != 0 { return false }
            var cursor = 4
            for _ in 0..<Int(nTables) {
                guard cursor + 6 <= bytes.count,
                      let length = readU16BE(bytes, at: cursor + 2),
                      let coverage = readU16BE(bytes, at: cursor + 4),
                      length >= 6, cursor + Int(length) <= bytes.count else {
                    return false
                }
                let format = coverage >> 8
                if format != 0 { return false }
                guard cursor + 14 <= bytes.count,
                      let nPairs = readU16BE(bytes, at: cursor + 6) else { return false }
                var pairCursor = cursor + 14
                for _ in 0..<Int(nPairs) {
                    guard pairCursor + 6 <= cursor + Int(length),
                          let left = readU16BE(bytes, at: pairCursor),
                          let right = readU16BE(bytes, at: pairCursor + 2),
                          let val = readU16BE(bytes, at: pairCursor + 4) else { return false }
                    if val != 0 && (digitGlyphIDs.contains(UInt32(left)) || digitGlyphIDs.contains(UInt32(right))) {
                        return false
                    }
                    pairCursor += 6
                }
                cursor += Int(length)
            }
        }
        return true
    }
}

/// A tabular template is specific to its digit mask, style, scale and chosen family features.
public struct TabularKey: Sendable, Hashable {
    public let mask: [UInt8]
    public let sizeBits: UInt32
    public let weightBits: UInt32
    public let family: FontFamily
    public let lineHeightBits: UInt32
    public let trackingBits: UInt32
    public let italic: Bool
    public let features: String
    public let variations: String
    public let opticalSize: OpticalSize
    public let fontSmoothing: FontSmoothing
    public let scaleBits: UInt32
    // Include direction, spacing, line policy and other shaping controls
    // even when two styles share the same face and size.
    private let style: TextStyle
    private let familyFeaturesHash: UInt64

    /// Builds a `TabularKey` when `text` is printable ASCII (`0x20...0x7E`), non-empty,
    /// `<= TabularCache.maxTabularLen`, contains at least one ASCII digit, and `scale > 0`.
    public static func from(text: String, style: TextStyle, scale: Float) -> TabularKey? {
        from(text: text, style: style, scale: scale, familyFeaturesHash: 0)
    }

    static func from(text: String, style: TextStyle, scale: Float, familyFeaturesHash: UInt64) -> TabularKey? {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count <= TabularCache.maxTabularLen,
              scale.isFinite, scale > 0 else {
            return nil
        }
        var mask: [UInt8] = []
        mask.reserveCapacity(bytes.count)
        var hasDigit = false
        for b in bytes {
            guard (0x20...0x7E).contains(b) else { return nil }
            if b >= 0x30 && b <= 0x39 {
                mask.append(0x30)
                hasDigit = true
            } else {
                mask.append(b)
            }
        }
        guard hasDigit else { return nil }
        return TabularKey(
            mask: mask,
            sizeBits: style.size.bitPattern,
            weightBits: style.weight.bitPattern,
            family: style.family,
            lineHeightBits: (style.lineHeight ?? -1).bitPattern,
            trackingBits: style.letterSpacing.bitPattern,
            italic: style.italic,
            features: style.features,
            variations: style.variations,
            opticalSize: style.opticalSize,
            fontSmoothing: style.fontSmoothing,
            scaleBits: scale.bitPattern,
            style: style, familyFeaturesHash: familyFeaturesHash
        )
    }
}

/// Verified tabular-digit template shared across live updates with the same digit mask.
public final class TabularTemplate: @unchecked Sendable {
    public let mask: [UInt8]
    public let layout: ShapedText
    /// Indices into `mask` where ASCII digits sit.
    public let digitPositions: [UInt8]
    /// For each digit slot, the 10 verified glyph IDs for `'0'...'9'`.
    public let digitGlyphs: [[UInt32]]
    /// Resident byte cost estimate for cache budgeting.
    public let byteCost: Int

    public init(
        mask: [UInt8],
        layout: ShapedText,
        digitPositions: [UInt8],
        digitGlyphs: [[UInt32]]
    ) {
        self.mask = mask
        self.layout = layout
        self.digitPositions = digitPositions
        self.digitGlyphs = digitGlyphs
        self.byteCost = mask.count + digitPositions.count * 44 + layout.glyphs.count * 64 + 128
    }

    public func instantiate(for text: String) -> TabularGlyphs {
        let bytes = Array(text.utf8)
        let digits: [UInt8] = digitPositions.map { pos in
            let idx = Int(pos)
            guard idx < bytes.count, bytes[idx] >= 0x30, bytes[idx] <= 0x39 else { return 0 }
            return bytes[idx] &- 0x30
        }
        return TabularGlyphs(template: self, digits: digits, valueID: TabularGlyphs.allocateValueID())
    }
}

/// Verified tabular-digit glyph substitution over a shared `TabularTemplate` (`rune_text::TabularGlyphs`).
public struct TabularGlyphs: @unchecked Sendable {
    private final class CounterBox: @unchecked Sendable {
        let lock = NSLock()
        var nextValueID: UInt64 = 1

        func allocate() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            let id = nextValueID
            nextValueID &+= 1
            return id
        }
    }

    private static let idCounter = CounterBox()

    internal static func allocateValueID() -> UInt64 {
        idCounter.allocate()
    }

    public let template: TabularTemplate
    public var digits: [UInt8]
    public private(set) var valueID: UInt64

    /// Updates `self` in place when the incoming text uses the same verified template, avoiding
    /// re-shaping on every live tick (`TabularGlyphs::update_if_same_template`).
    @discardableResult
    public mutating func updateIfSameTemplate(_ candidate: TabularTemplate, text: String) -> Bool {
        guard template === candidate else { return false }
        guard text.utf8.count == template.mask.count,
              digits.count == template.digitPositions.count else { return false }
        // Validate before mutating. A rejected value must leave the old
        // slot and its replay identity intact.
        for (literal, byte) in zip(template.mask, text.utf8) {
            if literal == 0x30 {
                guard (0x30...0x39).contains(byte) else { return false }
            } else if byte != literal { return false }
        }
        var bytes = text
        let valid = bytes.withUTF8 { raw in
            guard template.digitPositions.allSatisfy({ raw.indices.contains(Int($0)) }) else { return false }
            for (offset, pos) in template.digitPositions.enumerated() {
                digits[offset] = raw[Int(pos)] &- 0x30
            }
            return true
        }
        guard valid else { return false }
        valueID = Self.allocateValueID()
        return true
    }

    /// Returns the substituted glyph IDs for each digit slot in order.
    public func resolvedDigitGlyphIDs() -> [UInt32] {
        zip(template.digitGlyphs, digits).map { table, d in
            guard !table.isEmpty else { return 0 }
            return table[min(Int(d), table.count - 1)]
        }
    }
}

/// Bounded cache of shaper-verified tabular-digit templates (`rune_text::layout::tabular::TabularCache`).
public final class TabularCache: @unchecked Sendable {
    public static let maxTabularLen = 64
    public static let maxTabularTemplates = 128
    public static let maxTabularBytes = 1 << 20

    /// 102-byte order-2 De Bruijn sequence over ASCII `'0'...'9'` covering all 100 ordered digit pairs.
    public static let deBruijnDigits =
        "009989796959493929190887868584838281807767574737271706656463626160554535251504434241403323130221201100"

    private enum EntryState {
        case observed(firstWidthBits: UInt32, firstBytes: [UInt8])
        case verified(TabularTemplate)
        case ineligible

        var byteCost: Int {
            switch self {
            case .verified(let t): return 96 + t.byteCost
            case .observed, .ineligible: return 96
            }
        }
    }

    private struct CacheEntry {
        var state: EntryState
        var used: UInt64
    }

    private let lock = NSLock()
    private var entries: [TabularKey: CacheEntry] = [:]
    private var totalBytes: Int = 0
    private var tick: UInt64 = 0
    private let lease = MemoryLease.empty(gauge: TextMemory.caches)

    public init() {}

    public var count: Int { lock.withLock { entries.count } }
    public var bytes: Int { lock.withLock { totalBytes } }

    internal var gaugeBytes: Int { Int(lease.bytes) }
    internal var capacity: Int { lock.withLock { entries.capacity } }

    public func clear() {
        lock.withLock {
            entries.removeAll(keepingCapacity: true)
            totalBytes = 0
            lease.set(0)
        }
    }

    /// A hidden window releases even the map's reserved storage.
    public func release() {
        lock.withLock {
            entries = [:]
            totalBytes = 0
            lease.set(0)
        }
    }

    /// Attempts the shaper-verified tabular-digit fast path for `text` in `style` at `scale`.
    /// Lazy 2-step activation: first string records width; second distinct string matching the same
    /// mask triggers 10-digit + De Bruijn verification (or marks `ineligible` if width differs).
    public func lookupOrVerify(
        text: String,
        style: TextStyle,
        scale: Float,
        textSystem: TextSystem
    ) -> TabularGlyphs? {
        var slot: TabularGlyphs?
        textSystem.syncGlobalFamiliesIfNeeded()
        return lookupOrVerify(text: text, style: style, scale: scale, textSystem: textSystem, slot: &slot)
    }

    fileprivate func lookupOrVerify(
        text: String, style: TextStyle, scale: Float, textSystem: TextSystem, slot: inout TabularGlyphs?
    ) -> TabularGlyphs? {
        guard style.isTabularNums || style.family.isMonospace else { return nil }
        guard let key = TabularKey.from(text: text, style: style, scale: scale,
                                        familyFeaturesHash: textSystem.familyFeaturesHash) else { return nil }
        let bytes = Array(text.utf8)

        enum Action {
            case hit(TabularTemplate)
            case skip
            case firstObserve
            case verify(firstWidthBits: UInt32)
        }

        let action: Action = lock.withLock {
            tick &+= 1
            if var entry = entries[key] {
                entry.used = tick
                entries[key] = entry
                switch entry.state {
                case .verified(let tpl):
                    return .hit(tpl)
                case .ineligible:
                    return .skip
                case let .observed(firstWidthBits, firstBytes):
                    if firstBytes == bytes {
                        return .skip
                    }
                    return .verify(firstWidthBits: firstWidthBits)
                }
            }
            return .firstObserve
        }

        switch action {
        case .hit(let tpl):
            if slot?.updateIfSameTemplate(tpl, text: text) == true { return slot }
            return tpl.instantiate(for: text)
        case .skip:
            return nil
        case .firstObserve:
            let shaped = textSystem.shape(text: text, style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: false)
            insert(key: key, state: .observed(firstWidthBits: shaped.size.x.bitPattern, firstBytes: bytes))
            return nil
        case .verify(let firstWidthBits):
            let shaped = textSystem.shape(text: text, style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: false)
            if firstWidthBits != shaped.size.x.bitPattern {
                insert(key: key, state: .ineligible)
                return nil
            }
            guard let tpl = Self.buildVerifiedTemplate(key: key, style: style, scale: scale, textSystem: textSystem) else {
                insert(key: key, state: .ineligible)
                return nil
            }
            insert(key: key, state: .verified(tpl))
            return tpl.instantiate(for: text)
        }
    }

    private func insert(key: TabularKey, state: EntryState) {
        lock.withLock {
            tick &+= 1
            let added = state.byteCost
            if let old = entries.updateValue(CacheEntry(state: state, used: tick), forKey: key) {
                totalBytes = max(0, totalBytes - old.state.byteCost)
            }
            totalBytes += added
            while entries.count > Self.maxTabularTemplates || totalBytes > Self.maxTabularBytes {
                guard let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key else { break }
                if let removed = entries.removeValue(forKey: oldest) {
                    totalBytes = max(0, totalBytes - removed.state.byteCost)
                }
            }
            lease.set(Int64(totalBytes))
        }
    }

    /// Probes all 10 uniform digit fills `'0'...'9'` plus the 102-byte De Bruijn digit pair sequence
    /// to prove bit-exact layout width/height/advance invariance before activating templating.
    private static func buildVerifiedTemplate(
        key: TabularKey,
        style: TextStyle,
        scale: Float,
        textSystem: TextSystem
    ) -> TabularTemplate? {
        // Uniform fills and the pair probe below cannot certify substitutions
        // spanning an arbitrary numerator/denominator or discretionary ligature.
        // Keep those runs on the native shaper, including family opt-ins.
        let map = textSystem.familyFeaturesMap
        let defaults = !map.isEmpty ? textSystem.resolvedFamily(for: style.family).map { map.defaults(for: $0) } ?? [] : []
        let active = TabularTableVerifier.activeFeatureTags(style: style, defaults: defaults)
        guard !active.contains("dlig"), (!active.contains("frac") && !active.contains("afrc")) ||
              !key.mask.contains(0x2F) else { return nil }
        var digitPositions: [UInt8] = []
        var hasAdjacentDigits = false
        for (i, b) in key.mask.enumerated() where b == 0x30 {
            if let last = digitPositions.last, Int(last) + 1 == i {
                hasAdjacentDigits = true
            }
            digitPositions.append(UInt8(i))
        }
        guard !digitPositions.isEmpty else { return nil }

        // Shape all 10 uniform digit fills.
        var fills: [ShapedText] = []
        fills.reserveCapacity(10)
        for d in UInt8(0)..<10 {
            var buf = key.mask
            for pos in digitPositions { buf[Int(pos)] = 0x30 + d }
            let str = String(decoding: buf, as: UTF8.self)
            let s = textSystem.shape(text: str, style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: true)
            fills.append(s)
        }

        let base = fills[0]
        guard base.lineCount == 1 else { return nil }
        for d in 1..<10 {
            let f = fills[d]
            guard f.lineCount == 1,
                  f.size == base.size,
                  f.lineBaselinesPx == base.lineBaselinesPx,
                  f.glyphs.count == base.glyphs.count else {
                return nil
            }
        }

        // Verify adjacent digit pairs have zero kerning/ligatures via the De Bruijn sequence.
        if hasAdjacentDigits {
            let dbShaped = textSystem.shape(
                text: deBruijnDigits,
                style: style,
                maxWidth: nil,
                pixelScale: scale,
                emitGlyphs: false
            )
            let zero102 = String(repeating: "0", count: deBruijnDigits.utf8.count)
            let zeroShaped = textSystem.shape(
                text: zero102,
                style: style,
                maxWidth: nil,
                pixelScale: scale,
                emitGlyphs: false
            )
            guard dbShaped.lineCount == 1,
                  dbShaped.size == zeroShaped.size else {
                return nil
            }
        }

        // Extract per-slot 10-digit glyph quads / synthetic IDs so live updates can swap digits
        // without re-shaping.
        var digitGlyphs: [[UInt32]] = []
        digitGlyphs.reserveCapacity(digitPositions.count)
        for pos in digitPositions {
            let idx = Int(pos)
            var table = [UInt32](repeating: 0, count: 10)
            for d in 0..<10 {
                if let g = fills[d].glyphs.first(where: { $0.utf8Offset == idx }) {
                    // Encode deterministic glyph identity from atlas page + UV bits.
                    let keyBits = UInt32(g.atlasPage) ^ g.uv.x.bitPattern ^ (g.uv.y.bitPattern &* 31)
                    table[d] = keyBits == 0 ? UInt32(0x30 + d) : keyBits
                } else {
                    table[d] = UInt32(0x30 + d)
                }
            }
            digitGlyphs.append(table)
        }

        return TabularTemplate(
            mask: key.mask,
            layout: base,
            digitPositions: digitPositions,
            digitGlyphs: digitGlyphs
        )
    }
}

extension TextSystem {
    public var tabularTemplateCount: Int { tabularCache.count }
    public var tabularTemplateBytes: Int { tabularCache.bytes }

    /// A verified digit mask shares layout geometry. The associated slot
    /// carries the displayed digits independently of the template text.
    public func layoutLiveTabular(
        _ text: String, style: TextStyle, scale: Float
    ) -> (layout: ShapedText, glyphs: TabularGlyphs?) {
        var slot: TabularGlyphs?
        let layout = layoutLiveTabularInto(text, style: style, scale: scale, slot: &slot)
        return (layout, slot)
    }

    public func layoutLiveTabularInto(
        _ text: String, style: TextStyle, scale: Float, slot: inout TabularGlyphs?
    ) -> ShapedText {
        syncGlobalFamiliesIfNeeded()
        let current = tabularCache.lookupOrVerify(text: text, style: style, scale: scale,
                                                  textSystem: self, slot: &slot)
        slot = current
        if let current { return current.template.layout }
        return shape(text: text, style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: false)
    }
}
