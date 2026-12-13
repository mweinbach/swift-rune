import RuneRef

/// A partial replay rebuilds the complete isolated source, then composites
/// it under a root scissor. Only pointwise effects guarantee that an edit
/// to the source cannot change any destination samples outside that edit.
public enum LayerPartialMode: UInt8, Sendable, Equatable {
    case disjointOnly
    case selfContained
    case pointwise
}

/// Both arguments use half-open left, top, right and bottom edges.
/// Partial coverage by several independent scissors is insufficient.
public func rectCovers(_ rects: [SIMD4<Int32>], _ bounds: SIMD4<Int32>) -> Bool {
    DamageCull.empty(bounds) || rects.contains {
        !DamageCull.empty($0) && $0.x <= bounds.x && $0.y <= bounds.y && $0.z >= bounds.z && $0.w >= bounds.w
    }
}

extension DamageHazards {
    struct LayerEffect {
        var signature = Signature(0xcbf2_9ce4_8422_2325, 0x9e37_79b9_7f4a_7c15)
        var mode: LayerPartialMode
        var reach = SIMD4<Float>.zero

        mutating func append<T>(_ value: T) {
            withUnsafeBytes(of: value) { DamageHazards.mix(&signature, words: $0.bindMemory(to: UInt32.self)) }
        }
    }

    /// Markers alone do not contain a shader's linked status or its bound
    /// atlas revisions. Keep the two-word proof with the actual input pages,
    /// so an upload or a newly admitted pipeline cannot leave stale pixels.
    static func layerEffects(_ frame: RenderFrame, shaderStatus: ((UInt64) -> ShaderStatus)?) -> [Int: LayerEffect]? {
        var result: [Int: LayerEffect] = [:]
        func insert(_ index: UInt32, _ tag: Float, _ effect: LayerEffect) -> Bool {
            guard let i = Int(exactly: index), frame.instances.indices.contains(i),
                  frame.instances[i].params.w == tag, frame.instances[i].primitiveKind == .layer,
                  result[i] == nil else { return false }
            result[i] = effect
            return true
        }
        for shader in frame.elementShaders {
            guard FrameDamage.finite(shader.elementRect), shader.logicalSize.x.isFinite,
                  shader.logicalSize.y.isFinite, shader.scale.isFinite, shader.time.isFinite else { return nil }
            var effect = LayerEffect(mode: .selfContained)
            effect.append(shader.spec.contentHash)
            effect.append(shader.stateHash)
            effect.append(shader.elementRect)
            effect.append(UInt32(shaderStatus?(shader.spec.contentHash).rawValue ?? 0))
            for texture in shader.textures {
                effect.append(texture.contentTag)
                effect.append(texture.page ?? .max)
                if let page = texture.page {
                    guard let i = Int(exactly: page), frame.imagePageRevisions.indices.contains(i) else { return nil }
                    effect.append(frame.imagePageRevisions[i])
                }
            }
            guard insert(shader.layerInstance, layerShaderParam, effect) else { return nil }
        }
        for mask in frame.filters.layerMasks {
            guard FrameDamage.finite(mask.boxRect), mask.angle.isFinite else { return nil }
            var effect = LayerEffect(mode: .pointwise)
            effect.append(mask.stateHash)
            effect.append(mask.boxRect)
            guard insert(mask.layerInstance, layerMaskParam, effect) else { return nil }
        }
        for motion in frame.filters.layerMotionBlurs {
            guard FrameDamage.finite(motion.boxRect), motion.reachPx.x.isFinite, motion.reachPx.y.isFinite else { return nil }
            var effect = LayerEffect(mode: .disjointOnly,
                                     reach: SIMD4(motion.reachPx.x, motion.reachPx.y, motion.reachPx.x, motion.reachPx.y))
            effect.append(motion.stateHash)
            effect.append(motion.boxRect)
            effect.append(motion.pivot)
            guard insert(motion.layerInstance, layerMotionBlurParam, effect) else { return nil }
        }
        for shadow in frame.filters.layerDropShadows {
            guard FrameDamage.finite(shadow.boxRect), FrameDamage.finite(shadow.reachPx) else { return nil }
            var effect = LayerEffect(mode: .disjointOnly, reach: shadow.reachPx)
            effect.append(shadow.stateHash)
            effect.append(shadow.boxRect)
            effect.append(shadow.reachPx)
            guard insert(shadow.layerInstance, layerDropShadowParam, effect) else { return nil }
        }
        for blur in frame.filters.layerScrollFadeBlurs {
            guard FrameDamage.finite(blur.clipRect),
                  blur.edges.allSatisfy({ $0.stripWidthPx.isFinite && $0.sigmaEdgePx.isFinite }) else { return nil }
            var effect = LayerEffect(mode: .disjointOnly)
            effect.append(blur.stateHash)
            effect.append(blur.clipRect)
            for exempt in blur.exemptRanges {
                effect.append(exempt.start)
                effect.append(exempt.end)
                effect.append(UInt32(exempt.edgeMask))
            }
            guard insert(blur.layerInstance, layerScrollFadeBlurParam, effect) else { return nil }
        }
        return result
    }

    static func layersCanReplay(previous: [Layer]?, current: [Layer], rects: [Edges],
                                allowLayerRedraw: Bool) -> Bool {
        func mode(_ layer: Layer) -> LayerPartialMode { allowLayerRedraw ? layer.partialMode : .disjointOnly }
        func touches(_ layer: Layer) -> Bool {
            rects.contains { DamageCull.intersects($0, layer.local) || DamageCull.intersects($0, layer.screen) }
        }
        func covered(_ layer: Layer) -> Bool {
            rectCovers(rects, layer.local) && rectCovers(rects, layer.screen)
        }
        func unchanged(_ layer: Layer) -> Bool { mode(layer) != .disjointOnly || !touches(layer) }
        func changed(_ layer: Layer) -> Bool { mode(layer) != .disjointOnly && covered(layer) }
        guard let previous else {
            return current.allSatisfy { layer in
                switch mode(layer) {
                case .disjointOnly: !touches(layer)
                case .selfContained: !touches(layer) || covered(layer)
                case .pointwise: true
                }
            }
        }

        // Peel the common prefix and suffix before matching the changed
        // middle in painter order. Insertions and removals each need proof.
        var start = 0, oldEnd = previous.count, newEnd = current.count
        while start < oldEnd && start < newEnd && previous[start] == current[start] {
            if !unchanged(current[start]) { return false }
            start += 1
        }
        while start < oldEnd && start < newEnd && previous[oldEnd - 1] == current[newEnd - 1] {
            if !unchanged(current[newEnd - 1]) { return false }
            oldEnd -= 1
            newEnd -= 1
        }
        var cursor = start
        for old in previous[start..<oldEnd] {
            let candidates = current[cursor..<newEnd]
            if let index = candidates.firstIndex(of: old) {
                guard current[cursor..<index].allSatisfy(changed), unchanged(current[index]) else { return false }
                cursor = index + 1
            } else if mode(old) == .pointwise, !old.cached,
                      let index = candidates.firstIndex(where: { !$0.cached && old.sameEnvelopeAndEffect($0) }) {
                guard current[cursor..<index].allSatisfy(changed) else { return false }
                cursor = index + 1
            } else if !changed(old) {
                return false
            }
        }
        return current[cursor..<newEnd].allSatisfy(changed)
    }
}
