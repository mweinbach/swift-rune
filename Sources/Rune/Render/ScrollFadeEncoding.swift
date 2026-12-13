import RuneRef

extension RenderInstance {
    /// A scroll viewport marker retains fill.w as its opacity. Its unused
    /// fill.x lane identifies a single GPU strip after the paint stream is
    /// partitioned. Zero keeps the legacy full-viewport marker readable.
    internal var scrollStripEdge: Int? {
        guard params.y == KIND_LAYER, params.w == layerScrollFadeBlurParam,
              let lane = Int(exactly: fill.x), (1...4).contains(lane) else { return nil }
        return lane - 1
    }
}

extension LayerScrollFadeBlurDraw {
    internal func encodedUniforms(_ marker: RenderInstance?) -> [SIMD4<Float>] {
        var uniforms = toUniforms()
        if let edge = marker?.scrollStripEdge, let strip = stripLayout.strips[edge] {
            uniforms.append(strip.visRect)
            uniforms.append(strip.tmpRect)
            uniforms.append(strip.capRect)
            uniforms.append(SIMD4(Float(edge + 1), 0, 0, 0))
        } else {
            uniforms.append(contentsOf: repeatElement(.zero, count: 4))
        }
        return uniforms
    }
}

extension RenderFrame {
    /// Lower viewport markers only on the GPU path. CPU degradation, hit
    /// testing, subtree captures and pose publication use the authored stream.
    internal func encodingScrollFadeStrips() -> RenderFrame {
        var range: Range<Int>?
        return encodingScrollFadeStrips(range: &range)
    }

    internal func encodingScrollFadeStrips(range: inout Range<Int>?) -> RenderFrame {
        guard !filters.layerScrollFadeBlurs.isEmpty,
              var encoder = ScrollFadeEncoding(self), let result = encoder.encode(range: &range) else { return self }
        return result
    }
}

private struct ScrollFadeEncoding {
    private struct Scope {
        var end: Int
        var draw: LayerScrollFadeBlurDraw
    }

    let source: RenderFrame
    private var scopes: [Int: Scope] = [:]
    private var output: [RenderInstance] = []
    private var original: [Int] = []
    private var records: [LayerScrollFadeBlurDraw] = []
    private var surfaces: [SurfaceDraw] = []
    private var before: [Int: [SurfaceDraw]] = [:]
    private var limit: Int
    private var requested: Range<Int>?
    private var bounds: [Int: Int] = [:]

    init?(_ source: RenderFrame) {
        self.source = source
        // Nested viewports can otherwise multiply an already large stream
        // exponentially. Keep a bounded path for externally supplied frames.
        limit = max(4096, min(Int.max / 128, source.instances.count * 12))
        for draw in source.filters.layerScrollFadeBlurs {
            let i = Int(clamping: draw.layerInstance)
            guard source.instances.indices.contains(i) else { return nil }
            let marker = source.instances[i]
            guard marker.params.y == KIND_LAYER, marker.params.w == layerScrollFadeBlurParam,
                  marker.scrollStripEdge == nil, scopes[i] == nil else { return nil }
            scopes[i] = Scope(end: -1, draw: draw)
        }
        // An exemption may wrap a child layer, but neither edge of it
        // can split an isolated group into a capture and a sharp replay.
        var boundaryDepth: [UInt32: Int] = [:]
        for scope in scopes.values {
            for range in scope.draw.exemptRanges {
                boundaryDepth[range.start] = -1
                boundaryDepth[range.end] = -1
            }
        }
        var stack: [Int] = []
        for i in source.instances.indices {
            if !boundaryDepth.isEmpty, boundaryDepth[UInt32(i)] != nil {
                boundaryDepth[UInt32(i)] = stack.count
            }
            switch source.instances[i].params.y {
            case KIND_LAYER: stack.append(i)
            case KIND_LAYER_END:
                guard let start = stack.popLast() else { return nil }
                if var scope = scopes[start] {
                    scope.end = i
                    scope.draw.finishStickyRanges()
                    guard scope.draw.exemptRanges.allSatisfy({
                        $0.start > start && $0.end <= i && $0.start < $0.end &&
                        boundaryDepth[$0.start] == stack.count + 1 && boundaryDepth[$0.end] == stack.count + 1
                    }) else { return nil }
                    scopes[start] = scope
                }
            default: break
            }
        }
        guard stack.isEmpty else { return nil }
        for surface in source.surfaces {
            let placement = min(source.instances.count, Int(clamping: surface.beforeInstance))
            before[placement, default: []].append(surface)
        }
    }

    mutating func encode(range: inout Range<Int>?) -> RenderFrame? {
        requested = range
        guard emit(source.instances.indices, depth: 0) else { return nil }
        if let request = requested {
            bounds[source.instances.endIndex] = output.count
            guard let a = bounds[request.lowerBound], let b = bounds[request.upperBound] else { return nil }
            range = a..<b
        }
        emitSurfaces(at: source.instances.endIndex)
        var result = source
        result.instances = output
        result.knownGlyphMaskUse = source.knownGlyphMaskUse
        result.baseGlyphUsedRows = source.baseGlyphUsedRows
        result.glyphPageRows = source.glyphPageRows
        result.surfaces = surfaces
        if !source.marks.isEmpty {
            result.marks = original.map { source.marks.indices.contains($0) ? source.marks[$0] : 0 }
        }
        result.filters.layerScrollFadeBlurs = records
        if !source.filters.layerMasks.isEmpty || !source.filters.layerMotionBlurs.isEmpty || !source.filters.layerDropShadows.isEmpty ||
           !source.filters.backdropFilters.isEmpty || !source.elementShaders.isEmpty || !source.elidedLayers.isEmpty {
            // A nested filter can be needed both in the sharp interior and
            // in a padded capture. Each placement gets its own marker slot.
            var copies: [Int: [Int]] = [:]
            for (index, old) in original.enumerated() where old >= 0 {
                copies[old, default: []].append(index)
            }
            func expanded<T>(_ values: [T], _ slot: WritableKeyPath<T, UInt32>) -> [T] {
                var list: [T] = []
                for var value in values {
                    let old = Int(clamping: value[keyPath: slot])
                    for index in copies[old] ?? [] {
                        value[keyPath: slot] = UInt32(index)
                        list.append(value)
                    }
                }
                return list.sorted { $0[keyPath: slot] < $1[keyPath: slot] }
            }
            result.filters.layerMasks = expanded(source.layerMasks, \.layerInstance)
            result.filters.layerMotionBlurs = expanded(source.layerMotionBlurs, \.layerInstance)
            result.filters.layerDropShadows = expanded(source.layerDropShadows, \.layerInstance)
            result.filters.backdropFilters = expanded(source.backdropFilters, \.instance)
            result.elementShaders = expanded(source.elementShaders, \.layerInstance)
            result.elidedLayers = source.elidedLayers.flatMap { item in
                (copies[item.index] ?? []).map { ($0, item.node, item.signature) }
            }.sorted { $0.index < $1.index }
        }
        return result
    }

    private mutating func emitSurfaces(at index: Int) {
        guard let list = before[index] else { return }
        for var surface in list {
            surface.beforeInstance = UInt32(output.count)
            surfaces.append(surface)
        }
    }

    private mutating func append(_ value: RenderInstance, original i: Int = -1) {
        output.append(value)
        original.append(i)
    }

    private mutating func emit(_ range: Range<Int>, depth: Int, crop: SIMD4<Float>? = nil) -> Bool {
        guard depth <= 32 else { return false }
        var i = range.lowerBound
        var isolated = 0
        while i < range.upperBound {
            guard output.count < limit else { return false }
            if depth == 0, let requested, i == requested.lowerBound || i == requested.upperBound {
                bounds[i] = output.count
            }
            if !before.isEmpty { emitSurfaces(at: i) }
            if let scope = scopes[i] {
                guard scope.end < range.upperBound, emitViewport(scope, start: i, depth: depth + 1) else { return false }
                i = scope.end
            } else {
                let item = source.instances[i]
                if crop != nil {
                    if item.params.y == KIND_LAYER { isolated += 1 }
                    else if item.params.y == KIND_LAYER_END { isolated -= 1 }
                    else if isolated == 0, item.params.y < KIND_EFFECT, let crop {
                        // Avoid copying the middle of a long list into every
                        // strip. Child layers have their own coordinate space
                        // and may be transformed into this one at composite.
                        let b = item.layerBoundsNonScope()
                        if b.z <= crop.x || b.x >= crop.z || b.w <= crop.y || b.y >= crop.w {
                            i += 1
                            continue
                        }
                    }
                }
                append(item, original: i)
            }
            i += 1
        }
        return true
    }

    private static func rect(_ edges: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(edges.x, edges.y, edges.z - edges.x, edges.w - edges.y)
    }

    /// An integer middle scissor leaves the source alpha ramps and curved
    /// clips untouched. Plain primitives can take the tighter clip in place.
    private mutating func emitSharp(_ range: Range<Int>, clip: SIMD4<Float>, depth: Int,
                                    trailingSurface: Bool = false) -> Bool {
        guard clip.z > clip.x, clip.w > clip.y, !range.isEmpty || before[range.upperBound] != nil else { return true }
        let begin = output.count
        if before.isEmpty {
            var processed = 0
            for i in range {
                var item = source.instances[i]
                if item.params.y == KIND_LAYER || item.params.y == KIND_LAYER_END ||
                   item.params.y == KIND_BACKDROP_BLUR || item.params.y == KIND_EFFECT || item.fade.w != 0 { break }
                let old = item.clip
                let next = SIMD4(max(old.x, clip.x), max(old.y, clip.y), min(old.z, clip.z), min(old.w, clip.w))
                if old != next && item.fade != .zero {
                    let widths = unpackFade(item.fade).width
                    if (0..<4).contains(where: { old[$0] != next[$0] && widths[$0] != 0 }) { break }
                }
                processed += 1
                item.clip = next
                let bounds = item.layerBoundsNonScope()
                if bounds.z > bounds.x && bounds.w > bounds.y { append(item, original: i) }
            }
            if processed == range.count { return output.count <= limit }
            output.removeLast(output.count - begin)
            original.removeLast(original.count - begin)
        }
        append(.beginLayer(bounds: Self.rect(clip), clip: clip))
        guard emit(range, depth: depth) else { return false }
        if trailingSurface { emitSurfaces(at: range.upperBound) }
        append(.endLayer())
        return true
    }

    private mutating func emitViewport(_ scope: Scope, start: Int, depth: Int) -> Bool {
        let children = (start + 1)..<scope.end
        let draw = scope.draw
        let layout = draw.stripLayout
        func spans(_ bit: UInt8) -> [Range<Int>] {
            var cursor = children.lowerBound
            var spans: [Range<Int>] = []
            for r in draw.exemptRanges where bit == 0 || r.edgeMask & bit != 0 {
                if Int(r.start) > cursor { spans.append(cursor..<Int(r.start)) }
                cursor = Int(r.end)
            }
            if cursor < children.upperBound { spans.append(cursor..<children.upperBound) }
            return spans
        }
        // The integer partition belongs to this viewport, independent of
        // which ancestor target (or a root damage rectangle) is drawing it.
        if let interior = layout.interior {
            var pieces = spans(0)
            if before[scope.end] != nil && pieces.last?.upperBound != scope.end {
                pieces.append(scope.end..<scope.end)
            }
            for range in pieces {
                guard emitSharp(range, clip: interior, depth: depth,
                                trailingSurface: range.upperBound == scope.end) else { return false }
            }
        }
        for strip in layout.strips.compactMap({ $0 }) {
            var marker = source.instances[start]
            marker.fill.x = Float(strip.edge + 1)
            marker.rect = Self.rect(strip.capRect)
            var record = draw
            record.layerInstance = UInt32(output.count)
            record.exemptRanges.removeAll()
            marker.uv = packU64ToFloat4(record.stateHash)
            records.append(record)
            append(marker, original: start)
            for range in spans(1 << strip.edge) {
                guard emit(range, depth: depth, crop: strip.capRect) else { return false }
            }
            if !before.isEmpty { emitSurfaces(at: scope.end) }
            append(.endLayer(), original: scope.end)
        }
        for exemption in draw.exemptRanges {
            var clip = layout.viewportBounds
            for edge in 0..<4 where exemption.edgeMask & (1 << edge) == 0 {
                if let strip = layout.strips[edge] { clip[edge] = strip.visRect[edge ^ 2] }
            }
            guard emitSharp(Int(exemption.start)..<Int(exemption.end), clip: clip, depth: depth) else { return false }
        }
        return true
    }
}
