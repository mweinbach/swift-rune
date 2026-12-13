import Foundation
import RunePerf
import RuneMotion

/// Large ordinary runs use 32-byte records. UVs are accepted only if they
/// round-trip exactly. Native ink, RGBA bitmaps and other enriched positions
/// retain the original Swift records and all associated metadata.
internal struct PackedReplayGlyph {
    let rect: SIMD4<Float>
    let uv: SIMD4<UInt16>
    let byte: UInt32
    let page: UInt16
    let ink: UInt16

    init?(_ glyph: PositionedGlyph, ink: UInt16) {
        guard glyph.canPackForReplay, let byte = UInt32(exactly: glyph.utf8Offset) else { return nil }
        var uv = SIMD4<UInt16>.zero
        for lane in 0..<4 {
            let value = glyph.uv[lane]
            guard value.sign != .minus, let exact = UInt16(exactly: value * 32_768) else { return nil }
            uv[lane] = exact
        }
        self.rect = glyph.rect
        self.uv = uv
        self.byte = byte
        self.page = glyph.atlasPage
        self.ink = ink
    }

    func unpack(_ colors: [Color]) -> PositionedGlyph {
        PositionedGlyph(rect: rect, uv: SIMD4<Float>(uv) * (1 / 32_768),
                        color: ink == 0 ? nil : colors[Int(ink) - 1],
                        atlasPage: page, utf8Offset: Int(byte))
    }
}

private enum ReplayPositions {
    case shared([PositionedGlyph])
    case packed([PackedReplayGlyph], [Color])

    init(_ glyphs: [PositionedGlyph]) {
        // Avoid copying small or native runs. Those arrays commonly share
        // storage with the live layout via Swift's copy-on-write semantics.
        let size = glyphs.count * MemoryLayout<PositionedGlyph>.stride
        guard size >= 64 * 1024,
              glyphs.count <= GlyphReplayCache.entryBytes / MemoryLayout<PackedReplayGlyph>.stride else {
            self = .shared(glyphs)
            return
        }
        var packed: [PackedReplayGlyph] = []
        var colors: [Color] = []
        var indices: [Color: UInt16] = [:]
        for glyph in glyphs {
            var index: UInt16 = 0
            if let color = glyph.color {
                if let cached = indices[color] {
                    index = cached
                } else if let next = UInt16(exactly: colors.count + 1) {
                    index = next
                    indices[color] = next
                    colors.append(color)
                } else {
                    self = .shared(glyphs)
                    return
                }
            }
            guard let value = PackedReplayGlyph(glyph, ink: index) else {
                self = .shared(glyphs)
                return
            }
            if packed.isEmpty { packed.reserveCapacity(glyphs.count) }
            packed.append(value)
        }
        self = .packed(packed, colors)
    }

    var count: Int {
        switch self {
        case .shared(let glyphs): glyphs.count
        case .packed(let glyphs, _): glyphs.count
        }
    }

    var bytes: Int {
        switch self {
        case .shared(let glyphs):
            glyphs.capacity * MemoryLayout<PositionedGlyph>.stride
        case .packed(let glyphs, let colors):
            glyphs.capacity * MemoryLayout<PackedReplayGlyph>.stride + colors.capacity * MemoryLayout<Color>.stride
        }
    }

    static func dependencies(_ glyph: PositionedGlyph) -> UInt16 {
        if glyph.colorGlyphIndex != nil { return 1 << 8 }
        guard glyph.uv != .zero, glyph.atlasPage < GlyphAtlas.maxOverflowPages else { return 1 << 9 }
        return 1 << glyph.atlasPage
    }

    func depends(on mask: UInt16, in range: Range<Int>) -> Bool {
        switch self {
        case .shared(let glyphs):
            return glyphs[range].contains { Self.dependencies($0) & mask != 0 }
        case .packed(let glyphs, _):
            return glyphs[range].contains { glyph in
                let page: UInt16 = glyph.uv != .zero && glyph.page < GlyphAtlas.maxOverflowPages ? 1 << glyph.page : 1 << 9
                return page & mask != 0
            }
        }
    }

    func trim() -> Self {
        switch self {
        case .shared(let glyphs):
            guard glyphs.capacity > max(glyphs.count * 2, 16) else { return self }
            return .shared(glyphs.map { $0 })
        case .packed(let glyphs, let colors):
            guard colors.capacity > max(colors.count * 2, 16) else { return self }
            return .packed(glyphs, colors.map { $0 })
        }
    }

    func slice(_ range: Range<Int>) -> ArraySlice<PositionedGlyph> {
        switch self {
        case .shared(let glyphs): glyphs[range]
        case .packed(let glyphs, let colors): glyphs[range].map { $0.unpack(colors) }[...]
        }
    }
}

/// Bounded flattened glyph cache. Display bands and explicit line ranges
/// share one entry. The cache never owns the lifetime of the text layout.
public final class GlyphReplayCache: @unchecked Sendable {
    #if os(WASI)
    public static let maxBytes = 2 << 20
    public static let maxEntries = 1024
    public static let idleBytes = 512 << 10
    #else
    public static let maxBytes = 4 << 20
    public static let maxEntries = 2048
    public static let idleBytes = 1 << 20
    #endif
    static let activeSoftBytes = 512 << 10
    static let mountedColdFrames: UInt64 = 180
    public static let idleEntries = 512
    public static let entryBytes = 1 << 20
    public static let staleFrames: UInt64 = 120

    public typealias BuildResult = (
        glyphs: [PositionedGlyph], lineGlyphRanges: [Range<Int>], lineHeight: Float
    )

    private struct Entry {
        var positions: ReplayPositions
        var proof: GlyphAtlas.ReplayEpoch?
        var retired: UInt16 = 0
        let dependencies: UInt16
        var ranges: [Range<Int>]
        let lineHeight: Float
        var used: UInt64
        let order: UInt64
        weak var layout: TextLayoutBox?
        let layoutRevision: UInt64?
        var ownedByLayout: Bool { layoutRevision != nil }

        var bytes: Int { positions.bytes + ranges.capacity * MemoryLayout<Range<Int>>.stride }
        var orphaned: Bool { ownedByLayout && layout == nil }

        mutating func trim() {
            positions = positions.trim()
            if ranges.capacity > max(ranges.count * 2, 16) { ranges = ranges.map { $0 } }
        }
    }

    private enum Viewport {
        case band(Float, Float)
        case lines(Range<Int>)

        func glyphs(_ ranges: [Range<Int>], lineHeight: Float, count: Int) -> Range<Int> {
            let n = ranges.count
            let lo: Int, hi: Int
            switch self {
            case let .band(top, bottom):
                guard n > 0, lineHeight > 0, lineHeight.isFinite else { return 0..<count }
                guard bottom > 0, top < Float(n) * lineHeight, bottom > top else { return 0..<0 }
                lo = Int(floorf(max(0, top) / lineHeight))
                hi = Int(ceilf(min(Float(n), bottom / lineHeight)))
            case .lines(let range):
                lo = max(0, range.lowerBound)
                hi = min(n, range.upperBound)
            }
            guard lo < hi, hi <= n else { return 0..<0 }
            let start = max(0, min(count, ranges[lo].lowerBound))
            let end = max(start, min(count, ranges[hi - 1].upperBound))
            return start..<end
        }
    }

    private let lock = NSLock()
    private var entries: [GlyphReplayKey: Entry] = [:]
    private var frame: UInt64 = 0
    private var order: UInt64 = 0
    private var atlasResets: UInt64 = 0
    private var change: UInt64 = 0
    private var flattenCount = 0
    private var liveBytes = 0
    private let lease = MemoryLease.empty(gauge: TextMemory.caches)

    private let atlas: GlyphAtlas?

    public init() { atlas = nil }

    internal init(atlas: GlyphAtlas) { self.atlas = atlas }

    public var flattened: Int { lock.withLock { flattenCount } }
    public var len: Int { lock.withLock { entries.count } }
    public var isEmpty: Bool { lock.withLock { entries.isEmpty } }
    public var totalBytes: Int { lock.withLock { liveBytes } }
    public var bytes: Int { totalBytes }
    internal var retainedBytes: Int { lock.withLock { retainedBytesLocked } }
    var entryCapacity: Int { lock.withLock { entries.capacity } }
    var gaugeBytes: Int { Int(lease.bytes) }

    private var retainedBytesLocked: Int {
        liveBytes + entries.capacity * (MemoryLayout<GlyphReplayKey>.stride + MemoryLayout<Entry>.stride)
    }

    private func syncGauge() { lease.set(Int64(retainedBytesLocked)) }

    private func remove(_ key: GlyphReplayKey) {
        if let removed = entries.removeValue(forKey: key) { liveBytes -= removed.bytes }
    }

    private func bound(bytes: Int, count: Int, olderThan age: UInt64? = nil) {
        guard liveBytes > bytes || entries.count > count else { return }
        let victims = entries.compactMap { key, value -> (GlyphReplayKey, UInt64, Int, UInt64)? in
            if let age, frame &- value.used <= age { return nil }
            return (key, value.used, value.bytes, value.order)
        }.sorted {
                if $0.1 != $1.1 { return $0.1 < $1.1 }
                if $0.2 != $1.2 { return $0.2 > $1.2 }
                return $0.3 < $1.3
            }
        for victim in victims {
            if liveBytes <= bytes && entries.count <= count { break }
            remove(victim.0)
        }
    }

    public func beginFrame() {
        lock.withLock {
            frame &+= 1
            guard !entries.isEmpty else { return }
            for key in entries.compactMap({ $0.value.orphaned ? $0.key : nil }) { remove(key) }
            syncGauge()
        }
    }

    public func forget(_ key: GlyphReplayKey) {
        lock.withLock {
            change &+= 1
            remove(key)
            syncGauge()
        }
    }

    public func forget(shapeKey: TextShapeKey) { forgetMatching { $0 == shapeKey } }

    internal func forgetMatching(_ matches: (TextShapeKey) -> Bool) {
        lock.withLock {
            change &+= 1
            for key in entries.keys.filter({ matches($0.shapeKey) }) { remove(key) }
            syncGauge()
        }
    }

    public func clear() { reset(keepStorage: true) }
    public func release() { reset(keepStorage: false) }

    private func reset(keepStorage: Bool) {
        lock.withLock {
            change &+= 1
            entries.removeAll(keepingCapacity: keepStorage)
            liveBytes = 0
            syncGauge()
        }
    }

    /// A quiet retained frame can advance the cache clock without painting.
    /// Mark direct layouts and the most recent displayed band of each grouped
    /// paragraph layout before the idle sweep.
    public func touchTextLayouts(_ layouts: some Sequence<TextLayoutBox>) {
        guard !isEmpty else { return }
        var visible: Set<ObjectIdentifier> = []
        var grouped: [ObjectIdentifier: Int] = [:]
        var groups = 0
        for layout in layouts {
            visible.insert(ObjectIdentifier(layout.cachedGeometry))
            if let paragraphs = layout.paragraphs?.paragraphs {
                for record in paragraphs where record.shaped {
                    grouped[ObjectIdentifier(record.layout.cachedGeometry)] = groups
                }
                groups += 1
            }
        }
        lock.withLock {
            var newest = [UInt64](repeating: 0, count: groups)
            if groups > 0 {
                for entry in entries.values {
                    if let owner = entry.layout, let group = grouped[ObjectIdentifier(owner)] {
                        newest[group] = max(newest[group], entry.used)
                    }
                }
            }
            for index in entries.indices {
                guard let owner = entries.values[index].layout else { continue }
                let id = ObjectIdentifier(owner)
                if visible.contains(id) || grouped[id].map({ newest[$0] == entries.values[index].used }) == true {
                    entries.values[index].used = frame
                }
            }
        }
    }

    public func trim(idleRest: Bool) { trim(idleRest: idleRest, cacheOnly: []) }

    internal func trim(idleRest: Bool, cacheOnly: Set<ObjectIdentifier>) {
        lock.withLock {
            change &+= 1
            let doomed = entries.compactMap { key, entry -> GlyphReplayKey? in
                if entry.orphaned { return key }
                if idleRest { return entry.used == frame ? nil : key }
                let age = frame &- entry.used
                if age >= Self.mountedColdFrames { return key }
                if age > Self.staleFrames, let owner = entry.layout,
                   cacheOnly.contains(ObjectIdentifier(owner)) { return key }
                return nil
            }
            for key in doomed { remove(key) }
            liveBytes = 0
            for index in entries.indices {
                entries.values[index].trim()
                liveBytes += entries.values[index].bytes
            }
            if idleRest {
                bound(bytes: Self.idleBytes, count: Self.idleEntries)
            } else {
                // Recent and actively repainted layouts are never sacrificed
                // just because the offscreen working set exceeded its budget.
                bound(bytes: Self.activeSoftBytes, count: .max, olderThan: Self.staleFrames)
            }
            // Retain 25% spare capacity so a single fluctuating label cannot
            // repeatedly shrink and then grow the same hash table.
            let n = idleRest ? max(entries.count, 16) : entries.count
            let target = max(idleRest ? 0 : 64, n + n / 4)
            if idleRest && entries.isEmpty {
                entries = [:]
            } else if entries.capacity / 2 >= target {
                var compact = [GlyphReplayKey: Entry](minimumCapacity: target)
                for (key, entry) in entries { compact[key] = entry }
                entries = compact
            }
            syncGauge()
        }
    }

    /// A shared glyph slice retains its source indices. A packed run unpacks just
    /// the visible band into a new zero-based array. Preserve the original index
    /// separately for baseline lookup and native pen placement in either case.
    internal func paintedBand(
        _ shaped: ShapedText, owner box: TextLayoutBox, keep: TextKeep,
        top: Float, bottom: Float, glide: Vec2 = .zero, resets: UInt64
    ) -> (glyphs: ArraySlice<PositionedGlyph>, first: Int) {
        let band = Viewport.band(top, bottom)
        let key = GlyphReplayKey(shapeKey: box.shapeKey, spans: box.spans,
                                 maxWidth: box.maxWidth, glidePx: glide,
                                 scopedInkBucket: shaped.scopedInkBucket)
        return replay(key: key, keep: keep, viewport: band, resets: resets, owner: box.cachedGeometry) {
            (shaped.glyphs, shaped.lineGlyphRanges, shaped.bandLineHeight)
        }
    }

    public func glyphsInBandCached(
        key: GlyphReplayKey, keep: TextKeep, bandTopPt: Float, bandBottomPt: Float,
        build: () -> BuildResult
    ) -> ArraySlice<PositionedGlyph> {
        glyphsInBandCached(key: key, keep: keep, bandTopPt: bandTopPt, bandBottomPt: bandBottomPt,
                           sinceAtlasResets: nil, build: build)
    }

    internal func glyphsInBandCached(
        key: GlyphReplayKey, keep: TextKeep, bandTopPt: Float, bandBottomPt: Float,
        sinceAtlasResets resets: UInt64?, owner: TextLayoutBox? = nil, build: () -> BuildResult
    ) -> ArraySlice<PositionedGlyph> {
        replay(key: key, keep: keep, viewport: .band(bandTopPt, bandBottomPt), resets: resets,
               owner: owner?.cachedGeometry, build: build).glyphs
    }

    public func glyphsInLinesCached(
        key: GlyphReplayKey, keep: TextKeep, lines: Range<Int>, sinceAtlasResets resets: UInt64? = nil,
        owner: TextLayoutBox? = nil, build: () -> BuildResult
    ) -> ArraySlice<PositionedGlyph> {
        guard !lines.isEmpty else { return [] }
        return replay(key: key, keep: keep, viewport: .lines(lines), resets: resets,
                      owner: owner?.cachedGeometry, build: build).glyphs
    }

    private func replay(
        key: GlyphReplayKey, keep: TextKeep, viewport: Viewport, resets: UInt64?,
        owner: TextLayoutBox?, build: () -> BuildResult
    ) -> (glyphs: ArraySlice<PositionedGlyph>, first: Int) {
        func slice(_ result: BuildResult) -> (glyphs: ArraySlice<PositionedGlyph>, first: Int) {
            let range = viewport.glyphs(result.lineGlyphRanges, lineHeight: result.lineHeight, count: result.glyphs.count)
            return (result.glyphs[range], range.lowerBound)
        }
        guard keep == .cached, key.supportsReplay else { return slice(build()) }

        // A layout box can be rebroken or acquire new masked positions without
        // changing identity. Its old ranges and ink must expire together.
        let revision = owner?.shapeRevision
        let proof = atlas?.replayEpoch
        if let proof, let resets, resets != proof.resets { return slice(build()) }
        var candidate: Entry?
        lock.lock()
        let generation = resets ?? proof?.resets ?? atlasResets
        if generation > atlasResets {
            // A standalone cache has no per-page proof and retains the
            // explicit all-or-nothing reset contract of its public API.
            if atlas == nil {
                entries.removeAll(keepingCapacity: true)
                liveBytes = 0
                syncGauge()
            }
            change &+= 1
            atlasResets = generation
        }
        if generation == atlasResets, var hit = entries[key] {
            if !hit.orphaned && hit.layout === owner && hit.layoutRevision == revision {
                hit.used = frame
                entries[key] = hit
                candidate = hit
            } else {
                remove(key)
                syncGauge()
            }
        }
        let ticket = change
        lock.unlock()

        if var hit = candidate {
            // Check only when the atlas changed since this entry's last
            // replay. Stale masks outside the requested lines can wait.
            if let atlas, let old = hit.proof, old != proof {
                hit.retired |= atlas.retiredReplayPages(since: old) & hit.dependencies
                hit.proof = proof
                lock.withLock {
                    if entries[key]?.order == hit.order {
                        entries[key]?.proof = hit.proof
                        entries[key]?.retired = hit.retired
                    }
                }
            }
            let range = viewport.glyphs(hit.ranges, lineHeight: hit.lineHeight, count: hit.positions.count)
            if hit.retired == 0 || !hit.positions.depends(on: hit.retired, in: range) {
                return (hit.positions.slice(range), range.lowerBound)
            }
            lock.withLock {
                guard entries[key]?.order == hit.order else { return }
                remove(key)
                syncGauge()
            }
        }

        // Shaping and rasterization can re-enter the cache. Publish only if
        // no invalidation, release or atlas recycle occurred while unlocked.
        let result = build()
        guard atlas?.missedThisFrame != true, proof == atlas?.replayEpoch else { return slice(result) }
        let dependencies = atlas == nil ? UInt16(0) : result.glyphs.reduce(into: UInt16(0)) {
            $0 |= ReplayPositions.dependencies($1)
        }
        let positions = ReplayPositions(result.glyphs)
        let ranges = result.lineGlyphRanges
        let size = positions.bytes + ranges.capacity * MemoryLayout<Range<Int>>.stride
        if size <= Self.entryBytes && owner?.shapeRevision == revision {
            lock.withLock {
                guard generation == atlasResets, ticket == change, entries[key] == nil else { return }
                order &+= 1
                let entry = Entry(positions: positions, proof: proof, dependencies: dependencies,
                                  ranges: ranges, lineHeight: result.lineHeight,
                                  used: frame, order: order, layout: owner, layoutRevision: revision)
                entries[key] = entry
                liveBytes += entry.bytes
                flattenCount += 1
                if liveBytes > Self.maxBytes || entries.count > Self.maxEntries {
                    bound(bytes: Self.maxBytes * 3 / 4, count: Self.maxEntries * 3 / 4)
                }
                syncGauge()
            }
        }
        return slice(result)
    }
}
