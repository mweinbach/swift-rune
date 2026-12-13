import RuneMotion

/// Inputs to the web accessibility mirror. A steady frame only visits mounted
/// positioned text, active scrollers and motion that may affect drawn boxes.
final class WebMirrorInputs {
    private struct Tree: Equatable {
        let commit, layout, generation: UInt64
        let storage: UInt
        let count: Int
    }
    private var tree: Tree?
    private var sceneGeneration: UInt64 = 0
    private(set) var spatialRevision: UInt64 = 0
    private(set) var positioned: [Int] = []

    func refresh<State>(_ runtime: Runtime<State>) {
        let next = Tree(commit: runtime.commitCount, layout: runtime.layoutCommitGen,
                        generation: runtime.liveLayoutGeneration,
                        storage: runtime.flatNodes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) },
                        count: runtime.flatNodes.count)
        if tree != next {
            tree = next
            positioned.removeAll(keepingCapacity: true)
            for i in runtime.flatNodes.indices {
                let el = runtime.flatNodes[i].el
                if el._cold?.positionedTextPayload?.isEmpty == false && !el.isSecure && !el.isA11yHidden {
                    positioned.append(i)
                }
            }
        }
        if sceneGeneration != runtime.scene.mutationGen {
            sceneGeneration = runtime.scene.mutationGen
            if runtime.scene.store.containsTouchedProperty(Self.spatial) { spatialRevision &+= 1 }
        }
    }

    /// The payload and links are immutable between commits. Do not shape or
    /// allocate spoken runs until the consumer actually receives an update.
    func positionedDigest<State>(_ runtime: Runtime<State>) -> Int {
        guard !positioned.isEmpty else { return 0 }
        var digest = Hasher()
        for i in positioned {
            let node = runtime.flatNodes[i]
            let box = runtime.presentedRectByPath[node.path] ?? node.targetRect
            digest.combine(node.nodeId)
            digest.combine(node.el._cold?.positionedTextPayload?.id)
            digest.combine(runtime.presentedScales[node.path] ?? Vec2(1, 1))
            digest.combine(box.width)
            digest.combine(box.height)
        }
        return digest.finalize()
    }

    static func spatial(_ prop: PropId) -> Bool {
        switch prop {
        case Props.FRAME.id, Props.OFFSET.id, Props.SCALE.id, Props.UNIFORM_SCALE.id,
             Props.SCROLL.id, Props.PRESENCE.id, Props.TRAVEL.id, Props.PRESS_SCALE.id,
             Props.HOVER_SCALE.id, Props.GROUP_SCALE.id, Props.PRESS_OX.id, Props.PRESS_OY.id,
             Props.LIVE_W.id, Props.LIVE_H.id:
            true
        default:
            false
        }
    }

    static func spatialMotion<State>(_ runtime: Runtime<State>) -> Bool {
        guard runtime.isAnimating else { return false }
        let sources = runtime.animSources
        let spatialSources = AnimSource.growth | AnimSource.scroll | AnimSource.scaleSettle | AnimSource.textFlight
        if sources & spatialSources != 0 { return true }
        if sources & AnimSource.loop != 0 {
            let reduced = runtime.reducedMotion
            for (id, track) in runtime.loopRuntime.tracks {
                guard let index = runtime.nodeIndexById[id], !runtime.flatNodes[index].isHidden else { continue }
                let now = runtime.scene.store.nodeTime(id)
                if track.heldStill(at: now, reducedMotion: reduced) || !track.isActive(at: now) { continue }
                if track.offset(at: now, reduced: reduced) != nil ||
                    track.scale(at: now, reduced: reduced) != nil ||
                    track.motion(at: now, reduced: reduced) != nil { return true }
            }
        }
        if sources & AnimSource.live != 0 && (runtime.liveStore.containsActiveProperty(spatial) ||
            runtime.scene.store.containsTouchedProperty(spatial)) { return true }
        return sources & AnimSource.tracks != 0 && runtime.scene.store.containsActiveProperty(spatial)
    }
}

extension Runtime {
    /// Commutative across dictionary iteration order and sensitive to subpixel
    /// movement in tall lists. Page X offsets are mirrored separately by the DOM.
    func webScrollDigest() -> UInt64 {
        guard !scrollOffsets.isEmpty else { return 0 }
        func mix(_ value: UInt64) -> UInt64 {
            var x = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
            x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
            return x ^ (x >> 31)
        }
        var sum: UInt64 = 0, xor: UInt64 = 0
        let page = isPageMode
        for (path, raw) in scrollOffsets {
            let id = nodeByPath[path].map { flatNodes[$0].nodeId } ?? NodeId.hash(path)
            let offset = scrollCommands.offset(raw, path: path)
            let drawn = slice2State.pixelHolds[path]?.y64 ?? 0
            var h = mix(id.rawValue ^ 0x9e37_79b9_7f4a_7c15)
            h = mix(h ^ offset.y.bitPattern)
            h = mix(h ^ drawn.bitPattern)
            if !page {
                h = mix(h ^ offset.x.bitPattern)
                h = mix(h ^ UInt64(raw.x.bitPattern))
            }
            sum &+= h
            xor ^= (h << 17) | (h >> 47)
        }
        return mix(sum ^ xor ^ (UInt64(scrollOffsets.count) &* 0x517c_c1b7_2722_0a95))
    }
}
