/// Byte counts of the portable instance stream and the optional compact atlas stream.
/// The public painter always emits wide instances. Only GPU uploads use the
/// compact representation, preserving indexing for damage, hit testing and layers.
public let WIDE_INSTANCE_BYTES = MemoryLayout<RenderInstance>.stride
public let COMPACT_GLYPH_BYTES = MemoryLayout<CompactGlyphInstance>.stride
public let GLYPH_PACK_SAVED_BYTES_PER_GLYPH = WIDE_INSTANCE_BYTES - COMPACT_GLYPH_BYTES
public let COMPACT_STYLE_ENTRY_BYTES = MemoryLayout<CompactGlyphStyle>.stride
public let COMPACT_MAX_STYLES = 64
public let COMPACT_STYLE_BLOCK_BYTES = COMPACT_MAX_STYLES * COMPACT_STYLE_ENTRY_BYTES
public let COMPACT_GLYPH_BUFFER_MIN_BYTES = 256 * COMPACT_GLYPH_BYTES
public let MIN_COMPACT_GLYPH_RUN = 8
public let WIDE_COALESCE_MIN_SPAN = 512
public let WIDE_COALESCE_MIN_HOLES = 4
public let WIDE_COALESCE_MAX_SKIPPED = 256

/// Compares bit patterns including signed zero. Float equality alone would
/// deduplicate different wire values and could suppress a subsequent write.
public struct GlyphStyleKey: Hashable, Sendable {
    public var fill: SIMD4<UInt32>
    public var clip: SIMD4<UInt32>
    public var fade: SIMD4<UInt32>
    public var gamma: UInt32
    // Mode 1 is ordinary horizontal RGB. Gray and that mode share a style
    // because the pipeline, rather than a style word, selects LCD sampling.
    // Swift's additional BGR and vertical modes use a reserved style lane.
    public var lcdGeometry: UInt32

    public init(_ instance: RenderInstance) {
        fill = unsafeBitCast(instance.fill, to: SIMD4<UInt32>.self)
        clip = unsafeBitCast(instance.clip, to: SIMD4<UInt32>.self)
        fade = instance.fade
        gamma = instance.params.w.bitPattern
        let mode = instance.radii.x.rounded()
        lcdGeometry = mode == 2 || mode == 3 || mode == 4 ? mode.bitPattern : 0
    }

    fileprivate init(_ style: CompactGlyphStyle) {
        fill = style.fillWords.words
        clip = style.clipWords.words
        fade = style.fadeWords.words
        gamma = style.gammaWords.x
        lcdGeometry = style.gammaWords.y
    }

    public static let zero = GlyphStyleKey(.zero)
}

public enum GlyphInstanceClass: Equatable, Sendable {
    case eligibleGrayGlyph(GlyphStyleKey)
    case eligibleLCDGlyph(GlyphStyleKey)
    case subpixelLCD
    case rotatedOrTransformed
    case clipFade
    case invalidOrOtherGlyph
    case nonGlyph(RenderPrimitiveKind?)

    public func eligibleStyle(allowLCD: Bool) -> (style: GlyphStyleKey, isLCD: Bool)? {
        switch self {
        case .eligibleGrayGlyph(let key): return (key, false)
        case .eligibleLCDGlyph(let key) where allowLCD: return (key, true)
        default: return nil
        }
    }
}

@inline(__always) private func finite4(_ value: SIMD4<Float>) -> Bool {
    value.x.isFinite && value.y.isFinite && value.z.isFinite && value.w.isFinite
}

/// Conservative predicate shared by the diagnostics and the actual GPU path.
/// Fields omitted from a 24-byte vertex must have the shader's ordinary defaults.
public func classifyGlyphInstance(_ instance: RenderInstance, expectedPage: UInt32? = nil) -> GlyphInstanceClass {
    guard instance.params.y == KIND_GLYPH else { return .nonGlyph(instance.primitiveKind) }
    if instance.radii.w > 0 { return instance.isLCDGlyph ? .subpixelLCD : .rotatedOrTransformed }
    let p = instance.params, uv = instance.uv, r = instance.radii
    if (p.x != 0 && p.x.isFinite) || (uv.z != 0 && uv.z.isFinite)
        || (uv.w != 0 && uv.w.isFinite) || (r.w != 0 && r.w.isFinite) {
        return .rotatedOrTransformed
    }
    guard finite4(r), finite4(instance.border) else { return .invalidOrOtherGlyph }
    if r.x != 0 && r.x <= 0.5 { return .subpixelLCD }
    guard finite4(instance.rect), finite4(instance.fill), finite4(instance.clip), finite4(p),
          finite4(uv), r.y == 0, r.z == 0, r.w == 0, instance.border == .zero, p.w >= 0 else { return .invalidOrOtherGlyph }
    let extent = Float(GlyphAtlas.atlasSize)
    guard uv.x >= 0, uv.x < extent, uv.y >= 0, uv.y < extent,
          uv.x.rounded(.towardZero) == uv.x, uv.y.rounded(.towardZero) == uv.y,
          let page = UInt32(exactly: p.z), expectedPage == nil || page == expectedPage else {
        return .invalidOrOtherGlyph
    }
    if r.x > 0.5 { return .eligibleLCDGlyph(GlyphStyleKey(instance)) }
    return .eligibleGrayGlyph(GlyphStyleKey(instance))
}

public struct LogicalGlyphStats: Sendable, Equatable {
    public var instances: UInt64 = 0
    public var glyphInstances: UInt64 = 0
    public var eligibleGrayGlyphInstances: UInt64 = 0
    public var eligibleLCDGlyphInstances: UInt64 = 0

    public init() {}
    public mutating func merge(_ other: Self) {
        instances &+= other.instances
        glyphInstances &+= other.glyphInstances
        eligibleGrayGlyphInstances &+= other.eligibleGrayGlyphInstances
        eligibleLCDGlyphInstances &+= other.eligibleLCDGlyphInstances
    }
}

public func classifyLogicalInstances(_ instances: [RenderInstance]) -> LogicalGlyphStats {
    var logical = LogicalGlyphStats()
    logical.instances = UInt64(instances.count)
    for instance in instances where instance.params.y == KIND_GLYPH {
        logical.glyphInstances &+= 1
        switch classifyGlyphInstance(instance) {
        case .eligibleGrayGlyph: logical.eligibleGrayGlyphInstances &+= 1
        case .eligibleLCDGlyph: logical.eligibleLCDGlyphInstances &+= 1
        default: break
        }
    }
    return logical
}

/// Four explicit Float fields keep alignment at four bytes and stride at 24.
/// SIMD4 would align the first field to 16 bytes and round each vertex up to 32.
@frozen public struct CompactGlyphInstance: Sendable, Equatable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float
    public var uvOrigin: SIMD2<UInt16>
    public var styleIndex: UInt32

    public var rect: SIMD4<Float> {
        get { SIMD4(x, y, width, height) }
        set { x = newValue.x; y = newValue.y; width = newValue.z; height = newValue.w }
    }

    public init(rect: SIMD4<Float>, uvOrigin: SIMD2<UInt16>, styleIndex: UInt32) {
        x = rect.x
        y = rect.y
        width = rect.z
        height = rect.w
        self.uvOrigin = uvOrigin
        self.styleIndex = styleIndex
    }
}

/// Use scalar words rather than a SIMD4 stored property so host alignment
/// is four bytes, matching the renderer ABI. Uniform block offsets remain 4 KiB.
@frozen @usableFromInline struct CompactGlyphWords: Sendable, Equatable {
    var x: UInt32
    var y: UInt32
    var z: UInt32
    var w: UInt32

    init(_ words: SIMD4<UInt32>) {
        x = words.x
        y = words.y
        z = words.z
        w = words.w
    }

    var words: SIMD4<UInt32> { SIMD4(x, y, z, w) }
    var floats: SIMD4<Float> { unsafeBitCast(words, to: SIMD4<Float>.self) }
}

@frozen public struct CompactGlyphStyle: Sendable, Equatable {
    @usableFromInline var fillWords: CompactGlyphWords
    @usableFromInline var clipWords: CompactGlyphWords
    @usableFromInline var fadeWords: CompactGlyphWords
    @usableFromInline var gammaWords: CompactGlyphWords

    public var fill: SIMD4<Float> { fillWords.floats }
    public var clip: SIMD4<Float> { clipWords.floats }
    public var fade: SIMD4<UInt32> { fadeWords.words }
    public var gammaAndPad: SIMD4<Float> { gammaWords.floats }

    public init(_ key: GlyphStyleKey = .zero) {
        fillWords = CompactGlyphWords(key.fill)
        clipWords = CompactGlyphWords(key.clip)
        fadeWords = CompactGlyphWords(key.fade)
        gammaWords = CompactGlyphWords(SIMD4(key.gamma, key.lcdGeometry, 0, 0))
    }
}

/// The C renderer also consumes this exact array of five little-endian words.
@frozen public struct CompactGlyphRun: Equatable, Sendable {
    public var wideStart: UInt32
    public var wideEnd: UInt32
    public var compactStart: UInt32
    // The 20-byte descriptor is shared with CRuneGL. At least eight
    // vertices per block leave a spare bit even for UInt32.max instances.
    @usableFromInline var blockAndMode: UInt32
    public var page: UInt32
    public var styleBlock: UInt32 {
        get { blockAndMode & 0x7fff_ffff }
        set { blockAndMode = (blockAndMode & 0x8000_0000) | (newValue & 0x7fff_ffff) }
    }
    public var isLCD: Bool {
        get { blockAndMode & 0x8000_0000 != 0 }
        set { blockAndMode = styleBlock | (newValue ? 0x8000_0000 : 0) }
    }

    public init(wideStart: UInt32, wideEnd: UInt32, compactStart: UInt32, styleBlock: UInt32, page: UInt32, isLCD: Bool = false) {
        self.wideStart = wideStart
        self.wideEnd = wideEnd
        self.compactStart = compactStart
        self.blockAndMode = (styleBlock & 0x7fff_ffff) | (isLCD ? 0x8000_0000 : 0)
        self.page = page
    }

    public var wideRange: Range<Int> { Int(wideStart)..<max(Int(wideStart), Int(wideEnd)) }
    public var count: Int { max(0, Int(wideEnd) - Int(wideStart)) }
    public var isEmpty: Bool { wideEnd <= wideStart }
}

public enum GlyphDrawSegment: Sendable, Equatable {
    case wide(Range<Int>)
    case compact(wide: Range<Int>, compact: Range<Int>, styleBlock: UInt32, isLCD: Bool = false)

    public var isLCD: Bool {
        if case .compact(_, _, _, let isLCD) = self { return isLCD }
        return false
    }
}

/// Locate the first overlapping range in a sorted disjoint interval list.
@inline(__always)
private func firstIntersecting<Span>(_ spans: [Span], _ start: Int, end: (Span) -> Int) -> Int {
    var lo = 0, hi = spans.count
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if end(spans[mid]) <= start { lo = mid + 1 } else { hi = mid }
    }
    return lo
}

/// Preserve painter ordering while splitting an arbitrary visible range. This
/// accounts for a draw beginning inside a run after damage or occlusion culling.
public func forEachDrawSegment(_ visible: Range<Int>, runs: [CompactGlyphRun],
                               _ emit: (GlyphDrawSegment) -> Void) {
    guard !visible.isEmpty else { return }
    var cursor = visible.lowerBound
    var index = firstIntersecting(runs, cursor) { Int($0.wideEnd) }
    while index < runs.count, runs[index].wideStart < visible.upperBound {
        let run = runs[index]
        let lo = max(cursor, Int(run.wideStart)), hi = min(visible.upperBound, Int(run.wideEnd))
        if lo > cursor { emit(.wide(cursor..<lo)) }
        if hi > lo {
            let first = Int(run.compactStart) + lo - Int(run.wideStart)
            emit(.compact(wide: lo..<hi, compact: first..<(first + hi - lo), styleBlock: run.styleBlock, isLCD: run.isLCD))
            cursor = hi
        }
        index += 1
    }
    if cursor < visible.upperBound { emit(.wide(cursor..<visible.upperBound)) }
}

/// A single transfer can be cheaper than many small writes around sparse
/// glyph runs. Bound the excess to one quarter of the span and 32 KiB.
/// The portable GL writer mirrors these limits for full-buffer replacements.
public func shouldCoalesceWideSpan(_ span: Range<Int>, excluded: [Range<Int>]) -> Bool {
    guard UInt32(exactly: span.lowerBound) != nil, span.count >= WIDE_COALESCE_MIN_SPAN,
          excluded.count >= WIDE_COALESCE_MIN_HOLES else { return false }
    var cursor = span.lowerBound
    let maximum = min(WIDE_COALESCE_MAX_SKIPPED, span.count / 4)
    var index = firstIntersecting(excluded, cursor) { $0.upperBound }
    var holes = 0, fragments = 0, skipped = 0
    while index < excluded.count, excluded[index].lowerBound < span.upperBound {
        let run = excluded[index]
        index += 1
        let first = max(cursor, run.lowerBound), end = min(span.upperBound, run.upperBound)
        guard end > first else { continue }
        if first > cursor { fragments += 1 }
        holes += 1
        skipped += end - first
        guard skipped <= maximum else { return false }
        cursor = end
    }
    if cursor < span.upperBound { fragments += 1 }
    return holes >= WIDE_COALESCE_MIN_HOLES && fragments >= WIDE_COALESCE_MIN_HOLES
}

func forEachWideWrite(_ span: Range<Int>, excluded: [Range<Int>], _ emit: (Range<Int>) -> Void) {
    if shouldCoalesceWideSpan(span, excluded: excluded) {
        emit(span)
    } else {
        forEachExcluding(span, excluded: excluded, emit)
    }
}

/// Suppress uploads for compact slots. The excluded list must be sorted.
public func forEachExcluding(_ range: Range<Int>, excluded: [Range<Int>], _ emit: (Range<Int>) -> Void) {
    guard !range.isEmpty else { return }
    var cursor = range.lowerBound
    var index = firstIntersecting(excluded, cursor) { $0.upperBound }
    while index < excluded.count, excluded[index].lowerBound < range.upperBound {
        let ex = excluded[index]
        if cursor < ex.lowerBound { emit(cursor..<ex.lowerBound) }
        cursor = max(cursor, min(ex.upperBound, range.upperBound))
        index += 1
    }
    if cursor < range.upperBound { emit(cursor..<range.upperBound) }
}

/// Repair otherwise unchanged wide slots when a glyph run splits or disappears.
public func forEachRepairRange(previous: [Range<Int>], skipped: [Range<Int>], flushed: [Range<Int>],
                               maxLength: Int, _ emit: (Range<Int>) -> Void) {
    guard maxLength > 0 else { return }
    for old in previous where old.lowerBound < maxLength {
        let span = old.lowerBound..<min(old.upperBound, maxLength)
        forEachExcluding(span, excluded: skipped) { needed in
            forEachExcluding(needed, excluded: flushed, emit)
        }
    }
}

/// Fast negative gate for frames that do not contain long root-level text runs.
public func hasCompactGlyphCandidate(_ instances: [RenderInstance]) -> Bool {
    hasCompactCandidate(instances, lcd: false)
}

/// Avoid launching a second pipeline for a direct outline, packed crop,
/// isolated layer, mask fill or an LCD run too small to amortize the bind.
public func hasCompactLCDCandidate(_ instances: [RenderInstance]) -> Bool {
    hasCompactCandidate(instances, lcd: true)
}

@inline(__always)
private func hasCompactCandidate(_ instances: [RenderInstance], lcd: Bool) -> Bool {
    guard instances.count >= MIN_COMPACT_GLYPH_RUN else { return false }
    var depth = 0, count = 0
    for instance in instances {
        let tag = instance.params.y
        if tag == KIND_GLYPH && depth == 0 && (!lcd || (
            instance.radii.w == 0 && instance.radii.x > 0.5 && instance.params.x == 0
                && instance.uv.z == 0 && instance.uv.w == 0 && instance.params.w >= 0
        )) {
            count += 1
            if count == MIN_COMPACT_GLYPH_RUN { return true }
        } else {
            count = 0
            if tag == KIND_LAYER { depth += 1 }
            else if tag == KIND_LAYER_END { depth = max(0, depth - 1) }
        }
    }
    return false
}

/// Distinguish eligible LCD frames awaiting the optional pipeline from
/// frames forced to grayscale, even when neither contains a packed LCD run.
public enum CompactSyncBasis: Sendable, Equatable {
    case unset
    case evaluated(effectiveLCD: Bool, lcdPipelineBuilt: Bool)
}

public struct CompactGlyphPlan: Sendable {
    public private(set) var runs: [CompactGlyphRun] = []
    public private(set) var glyphs: [CompactGlyphInstance] = []
    public private(set) var styles: [CompactGlyphStyle] = []
    public private(set) var styleBlocks: Int = 0
    public private(set) var syncBasis: CompactSyncBasis = .unset
    public private(set) var packedAllowLCD = false
    public private(set) var hasLCDRuns = false
    public private(set) var packedLen = 0
    // Valid style count at each committed run end. Later runs may have
    // appended more styles or padded the previous block to 64 entries.
    private var runBlockLengths: [UInt8] = []
    public var isEmpty: Bool { runs.isEmpty }
    public var heapBytes: Int {
        runs.capacity * MemoryLayout<CompactGlyphRun>.stride + runBlockLengths.capacity +
        glyphs.capacity * COMPACT_GLYPH_BYTES + styles.capacity * COMPACT_STYLE_ENTRY_BYTES
    }

    public init() {}

    public mutating func noteSyncBasis(effectiveLCD: Bool, lcdPipelineBuilt: Bool) {
        syncBasis = .evaluated(effectiveLCD: effectiveLCD, lcdPipelineBuilt: lcdPipelineBuilt)
    }

    public func matchesSyncBasis(effectiveLCD: Bool, lcdPipelineBuilt: Bool) -> Bool {
        syncBasis == .evaluated(effectiveLCD: effectiveLCD, lcdPipelineBuilt: lcdPipelineBuilt)
    }

    public mutating func clear() {
        syncBasis = .unset
        runs.removeAll(keepingCapacity: true)
        runBlockLengths.removeAll(keepingCapacity: true)
        hasLCDRuns = false
        packedAllowLCD = false
        packedLen = 0
        glyphs.removeAll(keepingCapacity: true)
        styles.removeAll(keepingCapacity: true)
        styleBlocks = 0
    }

    mutating func discardShadow() {
        glyphs.removeAll()
        styles.removeAll()
    }

    public mutating func shrinkOversized() {
        func shrink<T>(_ a: inout [T], minimum: Int) {
            let target = max(a.count, minimum)
            guard a.capacity > target * 2 else { return }
            var copy: [T] = []
            copy.reserveCapacity(target)
            copy.append(contentsOf: a)
            a = copy
        }
        shrink(&runs, minimum: 16)
        shrink(&runBlockLengths, minimum: 16)
        shrink(&glyphs, minimum: 256)
        shrink(&styles, minimum: COMPACT_MAX_STYLES)
    }

    public mutating func pack(_ instances: [RenderInstance]) {
        packWithLCD(instances, allowLCD: false)
    }

    public mutating func packWithLCD(_ instances: [RenderInstance], allowLCD: Bool) {
        clear()
        packedAllowLCD = allowLCD
        packedLen = instances.count
        guard instances.count >= MIN_COMPACT_GLYPH_RUN, instances.count <= UInt32.max else { return }
        packTail(instances, from: 0, styles: [])
    }

    @discardableResult public mutating func packFrom(_ instances: [RenderInstance], firstDirty: Int) -> Int {
        packFromWithLCD(instances, firstDirty: firstDirty, allowLCD: packedAllowLCD)
    }

    /// Preserve only runs ending strictly before the dirty boundary. A new
    /// adjacent glyph can lengthen or split the run touching that boundary.
    @discardableResult public mutating func packFromWithLCD(
        _ instances: [RenderInstance], firstDirty: Int, allowLCD: Bool
    ) -> Int {
        let first = min(firstDirty, packedLen, instances.count)
        let keep = firstIntersecting(runs, first - (first > 0 ? 1 : 0)) { Int($0.wideEnd) }
        guard instances.count <= UInt32.max, instances.count >= MIN_COMPACT_GLYPH_RUN,
              packedAllowLCD == allowLCD, keep > 0, runBlockLengths.count == runs.count else {
            packWithLCD(instances, allowLCD: allowLCD)
            return 0
        }
        let last = runs[keep - 1]
        let retained = Int(last.compactStart) + last.count
        let block = Int(last.styleBlock) * COMPACT_MAX_STYLES
        let styleEnd = block + Int(runBlockLengths[keep - 1])
        guard retained <= glyphs.count, styleEnd <= styles.count else {
            packWithLCD(instances, allowLCD: allowLCD)
            return 0
        }
        runs.removeLast(runs.count - keep)
        runBlockLengths.removeLast(runBlockLengths.count - keep)
        glyphs.removeLast(glyphs.count - retained)
        styles.removeLast(styles.count - styleEnd)
        styleBlocks = Int(last.styleBlock) + 1
        hasLCDRuns = runs.contains(where: \.isLCD)
        packedLen = instances.count
        packTail(instances, from: Int(last.wideEnd), styles: styles[block..<styleEnd].map(GlyphStyleKey.init))
        return retained
    }

    private mutating func packTail(_ instances: [RenderInstance], from offset: Int, styles prior: [GlyphStyleKey]) {
        var keys = prior
        var depth = 0, start = offset
        while start < instances.count {
            let item = instances[start]
            if item.params.y == KIND_LAYER { depth += 1 }
            else if item.params.y == KIND_LAYER_END { depth = max(0, depth - 1) }
            guard depth == 0, item.params.y == KIND_GLYPH,
                  let selected = classifyGlyphInstance(item).eligibleStyle(allowLCD: packedAllowLCD) else {
                start += 1
                continue
            }
            let page = UInt32(item.params.z)
            var end = start + 1
            while end < instances.count,
                  classifyGlyphInstance(instances[end], expectedPage: page).eligibleStyle(allowLCD: packedAllowLCD)?.isLCD == selected.isLCD {
                end += 1
            }
            if end - start >= MIN_COMPACT_GLYPH_RUN {
                packRun(instances, span: start..<end, page: page, isLCD: selected.isLCD, keys: &keys)
            }
            start = end
        }
    }

    private mutating func packRun(_ instances: [RenderInstance], span: Range<Int>, page: UInt32, isLCD: Bool,
                                  keys: inout [GlyphStyleKey]) {
        if styleBlocks == 0 {
            keys.reserveCapacity(COMPACT_MAX_STYLES)
            styleBlocks = 1
        }
        var cursor = span.lowerBound
        while span.upperBound - cursor >= MIN_COMPACT_GLYPH_RUN {
            let first = glyphs.count, styleStart = styles.count
            var next = cursor
            while next < span.upperBound {
                let item = instances[next]
                let key = GlyphStyleKey(item)
                let index: Int
                if keys.last == key {
                    index = keys.count - 1
                } else if let found = keys.firstIndex(of: key) {
                    index = found
                } else if keys.count < COMPACT_MAX_STYLES {
                    index = keys.count
                    keys.append(key)
                    styles.append(CompactGlyphStyle(key))
                } else {
                    break
                }
                let uv = SIMD2(UInt16(item.uv.x), UInt16(item.uv.y))
                glyphs.append(CompactGlyphInstance(rect: item.rect, uvOrigin: uv, styleIndex: UInt32(index)))
                next += 1
            }
            if next - cursor >= MIN_COMPACT_GLYPH_RUN {
                runs.append(CompactGlyphRun(wideStart: UInt32(cursor), wideEnd: UInt32(next),
                                            compactStart: UInt32(first), styleBlock: UInt32(styleBlocks - 1),
                                            page: page, isLCD: isLCD))
                runBlockLengths.append(UInt8(keys.count))
                hasLCDRuns = hasLCDRuns || isLCD
                cursor = next
            } else {
                // A nearly full style block could fit only a short prefix. Undo
                // that tentative encoding and retry the entire run in a new block.
                glyphs.removeLast(glyphs.count - first)
                styles.removeLast(styles.count - styleStart)
            }
            if span.upperBound - cursor < MIN_COMPACT_GLYPH_RUN { break }
            let padding = styleBlocks * COMPACT_MAX_STYLES - styles.count
            styles.append(contentsOf: repeatElement(CompactGlyphStyle(), count: padding))
            styleBlocks += 1
            keys.removeAll(keepingCapacity: true)
        }
    }
}
