import RuneRef

public let backdropFilterParam: Float = 1

/// Optional per-marker data. Common frames retain the fixed-width instance
/// stream and allocate no filter records. Every record is addressed by the
/// final marker index and carries its content hash in the marker's UV lanes.
public struct FrameFilters: Sendable, Equatable {
    public var layerMasks: [LayerMaskDraw] = []
    public var layerMotionBlurs: [LayerMotionBlurDraw] = []
    public var layerScrollFadeBlurs: [LayerScrollFadeBlurDraw] = []
    public var layerDropShadows: [LayerDropShadowDraw] = []
    public var backdropFilters: [BackdropFilterDraw] = []

    public init() {}

    public var isEmpty: Bool {
        layerMasks.isEmpty && layerMotionBlurs.isEmpty && layerScrollFadeBlurs.isEmpty && layerDropShadows.isEmpty && backdropFilters.isEmpty
    }

    /// Paint can remove or reorder markers, for example on a resident layer
    /// cache hit. Match equal hashes in stream order and drop discarded draws.
    mutating func remap(to instances: [RenderInstance]) {
        guard !isEmpty else { return }
        var markers: [SIMD4<Float>: [UInt32]] = [:]
        for i in instances.indices.reversed() {
            let inst = instances[i]
            switch inst.params.y {
            case KIND_LAYER where inst.params.w == layerMaskParam
                || inst.params.w == layerMotionBlurParam || inst.params.w == layerScrollFadeBlurParam || inst.params.w == layerDropShadowParam:
                markers[inst.uv, default: []].append(UInt32(i))
            case KIND_BACKDROP_BLUR where inst.params.z == backdropFilterParam:
                markers[inst.uv, default: []].append(UInt32(i))
            default: break
            }
        }
        func index(_ hash: UInt64) -> UInt32? { markers[packU64ToFloat4(hash)]?.popLast() }
        layerMasks = layerMasks.compactMap { old in
            guard let i = index(old.stateHash) else { return nil }
            var draw = old
            draw.layerInstance = i
            return draw
        }
        layerMotionBlurs = layerMotionBlurs.compactMap { old in
            guard let i = index(old.stateHash) else { return nil }
            var draw = old
            draw.layerInstance = i
            return draw
        }
        layerScrollFadeBlurs = layerScrollFadeBlurs.compactMap { old in
            guard let i = index(old.stateHash) else { return nil }
            var draw = old
            draw.rebase(to: i)
            return draw
        }
        layerDropShadows = layerDropShadows.compactMap { old in
            guard let i = index(old.stateHash) else { return nil }
            var draw = old
            draw.rebase(to: i, marker: instances[Int(i)])
            return draw
        }
        backdropFilters = backdropFilters.compactMap { old in
            guard let i = index(old.stateHash) else { return nil }
            var draw = old
            draw.instance = i
            return draw
        }
    }

    /// Two 32-bit words (index, marker tag), then ten float4s, shared by the
    /// native GL and browser adapters. Keeping offsets fixed avoids per-draw
    /// allocations when uploading variable-length gradient stop data.
    static let recordWords = 42

    func packedWords(instances: [RenderInstance] = []) -> [UInt32] {
        guard !isEmpty else { return [] }
        var words: [UInt32] = []
        let count = layerMasks.count + layerMotionBlurs.count + layerScrollFadeBlurs.count + layerDropShadows.count + backdropFilters.count
        words.reserveCapacity(count * Self.recordWords)
        func append(_ index: UInt32, _ kind: Float, _ values: [SIMD4<Float>]) {
            words.append(index)
            words.append(UInt32(kind))
            for value in values {
                for i in value.indices { words.append(value[i].bitPattern) }
            }
            words.append(contentsOf: repeatElement(0, count: (10 - values.count) * 4))
        }
        for d in layerMasks { append(d.layerInstance, layerMaskParam, d.toUniforms()) }
        for d in layerMotionBlurs { append(d.layerInstance, layerMotionBlurParam, d.toUniforms()) }
        for d in layerScrollFadeBlurs {
            let i = Int(clamping: d.layerInstance)
            let marker = instances.indices.contains(i) ? instances[i] : nil
            append(d.layerInstance, layerScrollFadeBlurParam, d.encodedUniforms(marker))
        }
        let analysis = DropShadowAnalysis(instances, draws: layerDropShadows, motion: layerMotionBlurs)
        for d in layerDropShadows {
            for rows in d.records(content: analysis.bounds[d.layerInstance]) { append(d.layerInstance, layerDropShadowParam, rows) }
        }
        for d in backdropFilters { append(d.instance, backdropFilterParam, d.toUniforms()) }
        if count > 1 {
            let offsets = stride(from: 0, to: words.count, by: Self.recordWords)
            let sorted = offsets.sorted { words[$0] < words[$1] }
            if !offsets.elementsEqual(sorted) {
                var ordered = [UInt32]()
                ordered.reserveCapacity(words.count)
                for i in sorted { ordered.append(contentsOf: words[i..<(i + Self.recordWords)]) }
                return ordered
            }
        }
        return words
    }

    func layerUniforms(at index: UInt32, marker: RenderInstance? = nil) -> [SIMD4<Float>]? {
        if let value = layerMasks.first(where: { $0.layerInstance == index }) { return value.toUniforms() }
        if let value = layerMotionBlurs.first(where: { $0.layerInstance == index }) { return value.toUniforms() }
        if let value = layerScrollFadeBlurs.first(where: { $0.layerInstance == index }) {
            return value.encodedUniforms(marker)
        }
        return nil
    }
}

extension RenderFrame {
    /// Sticky ranges store absolute slots. Reordering a paint stream or
    /// extracting a subtree changes their canonical hash. Only marker UVs
    /// can change here, so the mask atlas row receipts stay valid.
    internal mutating func refreshStickyMarkerHashes() {
        guard !filters.layerScrollFadeBlurs.isEmpty else { return }
        let used = knownGlyphMaskUse, rows = baseGlyphUsedRows, pages = glyphPageRows
        for draw in filters.layerScrollFadeBlurs where !draw.exemptRanges.isEmpty {
            let i = Int(clamping: draw.layerInstance)
            guard instances.indices.contains(i), instances[i].params.y == KIND_LAYER,
                  instances[i].params.w == layerScrollFadeBlurParam else { continue }
            let uv = packU64ToFloat4(draw.stateHash)
            if instances[i].uv != uv { instances[i].uv = uv }
        }
        knownGlyphMaskUse = used
        baseGlyphUsedRows = rows
        glyphPageRows = pages
    }
}

public extension RenderFrame {
    var layerMasks: [LayerMaskDraw] {
        get { filters.layerMasks }
        set { filters.layerMasks = newValue }
    }
    var layerMotionBlurs: [LayerMotionBlurDraw] {
        get { filters.layerMotionBlurs }
        set { filters.layerMotionBlurs = newValue }
    }
    var layerScrollFadeBlurs: [LayerScrollFadeBlurDraw] {
        get { filters.layerScrollFadeBlurs }
        set { filters.layerScrollFadeBlurs = newValue }
    }
    var layerDropShadows: [LayerDropShadowDraw] {
        get { filters.layerDropShadows }
        set { filters.layerDropShadows = newValue }
    }
    var backdropFilters: [BackdropFilterDraw] {
        get { filters.backdropFilters }
        set { filters.backdropFilters = newValue }
    }
}

public extension Runtime {
    var layerMasks: [LayerMaskDraw] { paintLayerFilters.layerMasks }
    var layerMotionBlurs: [LayerMotionBlurDraw] { paintLayerFilters.layerMotionBlurs }
    var layerScrollFadeBlurs: [LayerScrollFadeBlurDraw] { paintLayerFilters.layerScrollFadeBlurs }
    var layerDropShadows: [LayerDropShadowDraw] { paintLayerFilters.layerDropShadows }
    var backdropFilters: [BackdropFilterDraw] { paintLayerFilters.backdropFilters }
}

extension LayerScrollFadeBlurDraw {
    /// Move an entire marker and all of its children by the same slot delta.
    internal mutating func rebase(to index: UInt32) {
        guard index != layerInstance else { return }
        let delta = Int64(index) - Int64(layerInstance)
        for i in exemptRanges.indices {
            exemptRanges[i].start = UInt32(clamping: Int64(exemptRanges[i].start) + delta)
            exemptRanges[i].end = UInt32(clamping: Int64(exemptRanges[i].end) + delta)
        }
        layerInstance = index
    }

    /// Subtrees finish in post-order. A pinned descendant of a pinned
    /// group cannot be clipped out independently of that group's filters.
    /// Merge those intervals so sharp content composites exactly once.
    mutating func finishStickyRanges() {
        guard exemptRanges.count > 1 else { return }
        exemptRanges.sort { $0.start < $1.start }
        var last = 0
        for i in 1..<exemptRanges.count {
            let next = exemptRanges[i]
            if next.start < exemptRanges[last].end {
                exemptRanges[last].end = max(exemptRanges[last].end, next.end)
                exemptRanges[last].edgeMask |= next.edgeMask
            } else {
                last += 1
                if last != i { exemptRanges[last] = next }
            }
        }
        exemptRanges.removeLast(exemptRanges.count - 1 - last)
    }
}
