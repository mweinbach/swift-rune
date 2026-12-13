import Foundation

/// Transition equality is intentionally numerical in the public API. Interning must instead
/// preserve the exact endpoint and spring bits, including signed zero and distinct NaN payloads.
private struct EffectKey: Hashable, Sendable {
    var opacity: UInt32?
    var scale: SIMD2<UInt32>
    var relativeOffset: SIMD2<UInt32>
    var pointOffset: SIMD2<UInt32>
    var blur: UInt32
    var edge: MotionEdge?
    var feather: UInt32?
    var spring: SIMD2<UInt32>?
    var anchor: SIMD2<UInt32>
    var smallScale: Bool
    var draw: UInt32
    var opacityWindow: SIMD2<UInt32>

    init(_ e: TransitionEffect) {
        opacity = e.zeroOpacity?.bitPattern
        scale = SIMD2(e.zeroScale.x.bitPattern, e.zeroScale.y.bitPattern)
        relativeOffset = SIMD2(e.relativeOffset.x.bitPattern, e.relativeOffset.y.bitPattern)
        pointOffset = SIMD2(e.pointOffset.x.bitPattern, e.pointOffset.y.bitPattern)
        blur = e.zeroBlur.bitPattern
        edge = e.reveal?.edge
        feather = e.reveal?.feather.bitPattern
        spring = e.spring.map { SIMD2($0.duration.bitPattern, $0.bounce.bitPattern) }
        anchor = SIMD2(e.anchor.x.bitPattern, e.anchor.y.bitPattern)
        smallScale = e.smallScale
        draw = e.draw.bitPattern
        opacityWindow = SIMD2(e.opacityWindow.0.bitPattern, e.opacityWindow.1.bitPattern)
    }
}

private struct TransitionKey: Hashable, Sendable {
    var insertion: EffectKey
    var removal: EffectKey
    var enter: SIMD2<UInt32>
    var exit: SIMD2<UInt32>
    var popLayout: Bool

    init(_ t: Transition) {
        insertion = EffectKey(t.insertion)
        removal = EffectKey(t.removal)
        enter = SIMD2(t.springs.enter.duration.bitPattern, t.springs.enter.bounce.bitPattern)
        exit = SIMD2(t.springs.exit.duration.bitPattern, t.springs.exit.bounce.bitPattern)
        popLayout = t.popLayout
    }
}

extension Scene {
    /// Short tables use linear lookup to avoid hashing the full transition key. A scene can
    /// outgrow its 16-bit namespace without losing an effect or aliasing a different node.
    internal struct TransitionTable: Sendable {
        private static let linearLimit = 32
        private var entries: [Transition] = []
        private var keys: [TransitionKey] = []
        private var lookup: [TransitionKey: UInt16] = [:]
        private var overflow: [NodeId: Transition] = [:]
        private var removedSinceCompact = false

        var count: Int { entries.count }
        var overflowCount: Int { overflow.count }

        fileprivate func matches(_ slot: UInt16, _ node: NodeId, _ key: TransitionKey) -> Bool {
            if slot == .max { return overflow[node].map(TransitionKey.init) == key }
            return Int(slot) < keys.count && keys[Int(slot)] == key
        }

        mutating func intern(_ node: NodeId, _ transition: Transition) -> UInt16 {
            intern(node, transition, key: TransitionKey(transition))
        }

        fileprivate mutating func intern(
            _ node: NodeId, _ transition: Transition, key: TransitionKey
        ) -> UInt16 {
            let existing = lookup.isEmpty ? keys.firstIndex(of: key).map(UInt16.init) : lookup[key]
            if let existing {
                if !overflow.isEmpty { overflow.removeValue(forKey: node) }
                return existing
            }
            guard entries.count < Int(UInt16.max) else {
                overflow[node] = transition
                return .max
            }
            let slot = UInt16(entries.count)
            entries.append(transition)
            keys.append(key)
            if !lookup.isEmpty {
                lookup[key] = slot
            } else if entries.count >= Self.linearLimit {
                lookup.reserveCapacity(keys.count)
                for i in keys.indices { lookup[keys[i]] = UInt16(i) }
            }
            if !overflow.isEmpty { overflow.removeValue(forKey: node) }
            return slot
        }

        @inline(__always)
        func get(_ slot: UInt16, _ node: NodeId) -> Transition {
            if slot == .max { return overflow[node] ?? .none }
            return entries[Int(slot)]
        }

        mutating func release(_ slot: UInt16, _ node: NodeId) {
            if slot == .max {
                overflow.removeValue(forKey: node)
                removedSinceCompact = true
            } else if count > Self.linearLimit {
                removedSinceCompact = true
            }
        }

        mutating func compact(_ nodes: inout [Node]) {
            guard (removedSinceCompact && count > Self.linearLimit)
                || entries.capacity > max(count * 2, 64)
                || keys.capacity > max(count * 2, 64)
                || lookup.capacity > max(lookup.count * 2, 64)
                || overflow.capacity > max(overflow.count * 2, 16) else { return }
            var fresh = TransitionTable()
            for i in nodes.indices where nodes[i].alive {
                let id = nodes[i].id
                let value = get(nodes[i].transition, id)
                nodes[i].transition = fresh.intern(id, value)
            }
            self = fresh
        }

        var estimatedBytes: Int {
            let payload = MemoryLayout<(TransitionEffect, TransitionEffect, Bool, SpringPair)>.stride
            return motionStorage(entries) + motionStorage(keys) + motionStorage(lookup)
                + motionStorage(overflow) + (count + overflow.count) * payload
        }
    }

    @inline(__always)
    internal func nodeTransition(_ i: Int) -> Transition {
        transitions.get(nodes[i].transition, nodes[i].id)
    }

    internal mutating func setNodeTransition(_ i: Int, _ value: Transition) {
        let node = nodes[i].id
        let old = nodes[i].transition
        let key = TransitionKey(value)
        guard !transitions.matches(old, node, key) else { return }

        // Read the old appearance before replacing an overflow entry for the same node.
        let state = presence(i)
        let replacement = transitions.intern(node, value, key: key)
        if old != replacement {
            transitions.release(old, node)
            nodes[i].transition = replacement
        }
        setPresence(i, state)
    }
}
