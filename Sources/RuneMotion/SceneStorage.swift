import Foundation

extension Scene {
    /// A single active property fits inline. Additional handles are stored densely in
    /// increasing property order. The rank of a set bit indexes its generation-checked
    /// handle without allocating a full array of optionals for every animated node.
    internal struct NodeTracks: Sendable {
        private(set) var entries: [TrackId] = []
        private var first = TrackId(index: Scene.noneIdx, generation: 0)
        private(set) var mask: UInt32 = 0

        var isEmpty: Bool { mask == 0 }

        @inline(__always)
        static func slot(_ property: Int) -> Int? {
            if property < Scene.maxTrackSlots { return property }
            if property == Int(Props.PRESENCE_OPACITY.id.rawValue) { return Scene.maxTrackSlots }
            if property == Int(Props.ROTATE_Y.id.rawValue) { return Scene.maxTrackSlots + 1 }
            if property == Int(Props.ROTATE_X.id.rawValue) { return Scene.maxTrackSlots + 2 }
            return nil
        }

        @inline(__always)
        static func property(_ slot: Int) -> PropId {
            if slot < Scene.maxTrackSlots { return PropId(UInt16(slot)) }
            if slot == Scene.maxTrackSlots { return Props.PRESENCE_OPACITY.id }
            return slot == Scene.maxTrackSlots + 1 ? Props.ROTATE_Y.id : Props.ROTATE_X.id
        }

        subscript(_ property: Int) -> TrackId? {
            @inline(__always) get {
                guard mask != 0, let slot = Self.slot(property) else { return nil }
                let bit = UInt32(1) << slot
                guard mask & bit != 0 else { return nil }
                let rank = (mask & (bit - 1)).nonzeroBitCount
                return rank == 0 ? first : entries[rank - 1]
            }
            set {
                guard let slot = Self.slot(property) else { return }
                let bit = UInt32(1) << slot
                let rank = (mask & (bit - 1)).nonzeroBitCount
                let present = mask & bit != 0
                if let id = newValue {
                    if rank == 0 {
                        if !present && mask != 0 { entries.insert(first, at: 0) }
                        first = id
                    } else if present {
                        if entries[rank - 1] != id { entries[rank - 1] = id }
                    } else {
                        entries.insert(id, at: rank - 1)
                    }
                    mask |= bit
                } else if present {
                    mask &= ~bit
                    if rank != 0 {
                        entries.remove(at: rank - 1)
                    } else if !entries.isEmpty {
                        first = entries.removeFirst()
                    } else {
                        first = TrackId(index: Scene.noneIdx, generation: 0)
                    }
                    if entries.isEmpty { entries = [] }
                }
            }
        }

        @inline(__always)
        func forEach(_ body: (PropId, TrackId) -> Void) {
            var bits = mask
            var index = 0
            while bits != 0 {
                body(Self.property(bits.trailingZeroBitCount), index == 0 ? first : entries[index - 1])
                index += 1
                bits &= bits - 1
            }
        }

        mutating func remap(_ remap: [UInt32]) {
            var bits = mask
            while bits != 0 {
                let prop = Int(Self.property(bits.trailingZeroBitCount).rawValue)
                bits &= bits - 1
                guard var id = self[prop] else { continue }
                if id.indexInt < remap.count, remap[id.indexInt] != Scene.noneIdx {
                    id.index = remap[id.indexInt]
                    self[prop] = id
                } else {
                    self[prop] = nil
                }
            }
        }
    }
}

/// Endpoint comparisons must not erase a minus zero or canonicalize a NaN.
@inline(__always)
internal func equalFxBits(_ a: Fx, _ b: Fx) -> Bool {
    for i in 0..<11 where fxAt(a, i).bitPattern != fxAt(b, i).bitPattern { return false }
    return true
}

extension Scene {
    internal enum PresenceSlot: Sendable, Equatable {
        case landed
        case insertion
        case active(UInt32)
    }

    /// Only a moving or custom landed effect requires a stored pair of visual endpoints.
    internal struct PresenceSlab: Sendable {
        private var entries: [PresenceState] = []
        private var free: [UInt32] = []

        var count: Int { entries.count - free.count }
        var capacity: Int { entries.capacity }
        var estimatedBytes: Int { motionStorage(entries) + motionStorage(free) }

        subscript(_ slot: UInt32) -> PresenceState {
            get { entries[Int(slot)] }
            set { entries[Int(slot)] = newValue }
        }

        mutating func allocate(_ state: PresenceState) -> UInt32 {
            if let index = free.popLast() {
                entries[Int(index)] = state
                return index
            }
            let index = UInt32(entries.count)
            entries.append(state)
            return index
        }

        mutating func release(_ slot: PresenceSlot) {
            if case .active(let index) = slot {
                free.append(index)
            }
        }

        mutating func compact(_ nodes: inout [Node]) {
            if count == 0 {
                if entries.capacity != 0 || free.capacity != 0 { self = PresenceSlab() }
                return
            }
            guard entries.capacity > max(count * 2, 64) || free.capacity > 64 else { return }
            var packed: [PresenceState] = []
            packed.reserveCapacity(count)
            for i in nodes.indices where nodes[i].alive {
                guard case .active(let index) = nodes[i].presence else { continue }
                nodes[i].presence = .active(UInt32(packed.count))
                packed.append(entries[Int(index)])
            }
            entries = packed
            free = []
        }
    }

    @inline(__always)
    internal func presence(_ i: Int) -> PresenceState {
        switch nodes[i].presence {
        case .landed: return .landed
        case .insertion:
            return .present(at0: fxOf(nodeTransition(i).insertion.kitRules(removal: false)), at1: fxIdentity)
        case .active(let slot): return presences[slot]
        }
    }

    @inline(__always)
    internal func isExiting(_ i: Int) -> Bool {
        if case .active(let slot) = nodes[i].presence { return presences[slot].isExiting }
        return false
    }

    @inline(__always)
    internal func isResting(_ i: Int) -> Bool {
        if case .active(let slot) = nodes[i].presence { return presences[slot].isResting }
        return true
    }

    internal mutating func setPresence(_ i: Int, _ state: PresenceState) {
        let old = nodes[i].presence
        if case let .present(from, to) = state, equalFxBits(to, fxIdentity) {
            if equalFxBits(from, fxIdentity) {
                presences.release(old)
                nodes[i].presence = .landed
                return
            }
            let insertion = nodeTransition(i).insertion.kitRules(removal: false)
            // Shared fades and the blur budget can suppress a lane for one
            // entrance only. Once landed, the authored transition owns future looks.
            var expected = fxOf(insertion)
            if from.0 == 1, expected.0 < 1 { expected.0 = 1 }
            if from.6 == 0, expected.6 > 0 { expected.6 = 0 }
            if equalFxBits(from, expected) {
                presences.release(old)
                nodes[i].presence = .insertion
                return
            }
        }
        if case .active(let slot) = old {
            presences[slot] = state
        } else {
            nodes[i].presence = .active(presences.allocate(state))
        }
    }

    internal mutating func phaseStep(_ i: Int, _ event: PhaseEvent) -> [PhaseAct] {
        let node = nodes[i].id
        var state = presence(i)
        let wasExiting = state.isExiting
        let acts = stepPhase(state: &state, generation: &nodes[i].generation, event: event)
        setPresence(i, state)
        if !wasExiting && state.isExiting {
            exitingNodes.append(node)
        } else if wasExiting && !state.isExiting, let k = exitingNodes.firstIndex(of: node) {
            let last = exitingNodes.count - 1
            if k != last { exitingNodes[k] = exitingNodes[last] }
            exitingNodes.removeLast()
        }
        return acts
    }

    @inline(__always)
    internal func screenPath(_ i: Int) -> ScreenPath? {
        nodes[i].hasPath ? paths[nodes[i].id] : nil
    }

    internal mutating func setScreenPath(_ i: Int, _ path: ScreenPath?) {
        nodes[i].hasPath = path != nil
        paths[nodes[i].id] = path
    }
}

extension Scene {
    /// Swift's optional authored transform, border and transition metadata are rare
    /// on layout-only nodes. The immutable box keeps value semantics across scene copies.
    internal struct VisualFields: Sendable {
        var scale = Vec2(1, 1)
        var offset = Vec2.zero
        var rotation: Float = 0
        var rotationY: Float = 0
        var rotationX: Float = 0
        var blur: Float = 0
        var border = MotionColor.zeroValue
        var exitDelay: Float = 0
    }

    internal final class AuthoredVisuals: Sendable {
        let fields: VisualFields

        init?(_ fields: VisualFields) {
            guard fields.scale != Vec2(1, 1) || fields.offset.x.bitPattern != 0 || fields.offset.y.bitPattern != 0
                    || fields.rotation.bitPattern != 0 || fields.rotationY.bitPattern != 0
                    || fields.rotationX.bitPattern != 0
                    || fields.blur.bitPattern != 0 || !equalColorBits(fields.border, .zeroValue)
                    || fields.exitDelay.bitPattern != 0 else { return nil }
            self.fields = fields
        }

        static var estimatedBytes: Int { MemoryLayout<VisualFields>.stride + 16 }
    }

    internal struct NodeFlags: OptionSet, Sendable {
        let rawValue: UInt16

        static let alive = Self(rawValue: 1 << 0)
        static let hasFill = Self(rawValue: 1 << 1)
        static let hasBorder = Self(rawValue: 1 << 2)
        static let hasPath = Self(rawValue: 1 << 3)
        static let rideTrailing = Self(rawValue: 1 << 4)
        static let dirty = Self(rawValue: 1 << 5)
        static let paintDirty = Self(rawValue: 1 << 6)
        static let cascades = Self(rawValue: 1 << 7)
        static let compatHadTransition = Self(rawValue: 1 << 8)
        static let retiring = Self(rawValue: 1 << 9)
        static let hasAnchor = Self(rawValue: 1 << 10)
        static let hasReveal = Self(rawValue: 1 << 11)
        static let hasVerticalRide = Self(rawValue: 1 << 12)

        subscript(_ flag: Self) -> Bool {
            get { contains(flag) }
            set {
                if newValue { insert(flag) } else { remove(flag) }
            }
        }
    }

    /// The common uniform-scale pose lives in the hot node. Nonuniform scale,
    /// axis rotations and exceptional visuals keep their exact values out of line.
    internal struct LastPose: Sendable {
        var opacity: Float = 1
        var sx: Float = 1
        var rotate: Float = 0
        var blur: Float = 0
        var draw: Float = 1
        var presence: Float = 1
        var flags: UInt32 = 0
        private var state: UInt8 = 0

        var isPresented: Bool { state & 3 != 0 }
        var inFlow: Bool { state & 4 != 0 }
        var isMoving: Bool { state & 8 != 0 }
        var hasExtra: Bool { state & 16 != 0 }
        var parentIntent: UInt32 { ((flags >> 8) | (flags >> 16)) & 0xff }

        init() {}

        init(_ p: Presented, hasExtra: Bool) {
            opacity = p.opacity
            sx = p.transform.sx
            rotate = p.transform.rot
            blur = p.blur
            draw = p.draw
            presence = p.presence
            flags = p.flags
            switch p.phase {
            case .entering: state = 1
            case .present: state = 2
            case .exiting: state = 3
            }
            if p.inFlow { state |= 4 }
            if p.isMoving { state |= 8 }
            if hasExtra { markExtra() }
        }

        mutating func markExtra() { state |= 16 }

        func phase(generation: UInt32) -> ScenePhase {
            switch state & 3 {
            case 1: .entering
            case 3: .exiting(generation: generation)
            default: .present
            }
        }
    }

    internal struct PresentedExtra: Sendable {
        // Tilted subtrees are uncommon. Store the exact previous X rotation
        // with the other optional visuals so flat nodes retain their stride.
        var sy: Float
        var rotateY: Float
        var rotateX: Float
        var parent: NodeId?
        var anchor: Vec2
        var radius: Corners
        var fill: MotionColor?
        var border: MotionColor?
        var mask: Mask
        var revealClip: MotionRect?
        var generation: UInt32

        init(_ p: Presented) {
            sy = p.transform.sy
            rotateY = p.rotateY
            rotateX = p.rotateX
            parent = p.parent
            anchor = p.anchor
            radius = p.corners
            fill = p.fill
            border = p.border
            mask = p.mask
            revealClip = p.revealClip
            if case .exiting(let gen) = p.phase { generation = gen } else { generation = 0 }
        }
    }

    internal func presentedSlot(_ i: Int) -> Presented? {
        let n = nodes[i]
        let last = n.last
        guard last.isPresented else { return nil }
        let extra = last.hasExtra ? presentedExtras[n.id] : nil
        let rect = rests[i].exactShown
        let anchor = extra?.anchor ?? Vec2(rect.left + nodeAnchor(i).x * rect.width, rect.top + nodeAnchor(i).y * rect.height)
        let parent = extra.map(\.parent) ?? (n.parent == Self.noneIdx ? nil : nodes[Int(n.parent)].id)
        return Presented(
            id: n.id, parent: parent, rect: snapRect(rect, pixelScale: presentedScale),
            targetRect: rests[i].target, revealClip: extra?.revealClip, opacity: last.opacity,
            transform: Transform2D(tx: 0, ty: 0, sx: last.sx, sy: extra?.sy ?? last.sx, rot: last.rotate),
            rotateY: extra?.rotateY ?? 0, rotateX: extra?.rotateX ?? 0, anchor: anchor, blur: last.blur,
            corners: extra?.radius ?? nodeVisual(n).radius,
            fill: extra.map(\.fill) ?? (n.hasFill ? nodeVisual(n).fill : nil),
            border: extra.map(\.border) ?? (n.hasBorder ? n.border : nil),
            mask: extra?.mask ?? .zero, phase: last.phase(generation: extra?.generation ?? n.generation),
            inFlow: last.inFlow, flags: last.flags, draw: last.draw,
            presence: last.presence, isMoving: last.isMoving
        )
    }

    /// Reads before the next present still describe the previous frame, even if the
    /// app has just reparented a node or replaced its insertion anchor or fill.
    internal mutating func snapshotVisuals(_ i: Int) {
        guard nodes[i].last.isPresented, !nodes[i].last.hasExtra, let p = presentedSlot(i) else { return }
        presentedExtras[p.id] = PresentedExtra(p)
        nodes[i].last.markExtra()
    }

    internal mutating func storeLastPose(_ i: Int, _ p: Presented) {
        let exception = p.isExiting || p.transform.sx.bitPattern != p.transform.sy.bitPattern
            || p.rotateY.bitPattern != 0 || p.rotateX.bitPattern != 0 || p.revealClip != nil || !equalMaskBits(p.mask, .zero)
            || !equalLaneBits(p.corners, nodeVisual(nodes[i]).radius)
            || !equalColorBits(p.fill, nodes[i].hasFill ? nodeVisual(nodes[i]).fill : nil)
            || !equalColorBits(p.border, nodes[i].hasBorder ? nodes[i].border : nil)
        if exception {
            presentedExtras[p.id] = PresentedExtra(p)
        } else if nodes[i].last.hasExtra {
            presentedExtras.removeValue(forKey: p.id)
        }
        nodes[i].last = LastPose(p, hasExtra: exception)
    }
}

@inline(__always)
internal func equalLaneBits<T: Animatable>(_ a: T, _ b: T) -> Bool {
    let lhs = a.toLanes()
    let rhs = b.toLanes()
    for k in 0..<T.laneCount where lhs[k].bitPattern != rhs[k].bitPattern { return false }
    return true
}

@inline(__always)
internal func equalColorBits(_ a: MotionColor?, _ b: MotionColor?) -> Bool {
    switch (a, b) {
    case let (.some(a), .some(b)):
        a.r.bitPattern == b.r.bitPattern && a.g.bitPattern == b.g.bitPattern
            && a.b.bitPattern == b.b.bitPattern && a.a.bitPattern == b.a.bitPattern
    case (nil, nil): true
    default: false
    }
}

@inline(__always)
internal func equalMaskBits(_ a: Mask, _ b: Mask) -> Bool {
    equalLaneBits(a.inset, b.inset) && equalLaneBits(a.feather, b.feather)
}

internal func samePaintPose(
    _ previous: Presented, _ current: Presented,
    _ prevWorld: MotionRect, _ world: MotionRect,
    _ prevExact: MotionRect, _ exact: MotionRect,
    _ prevRest: SceneRest, _ rest: SceneRest
) -> Bool {
    // A resize of an ancestor can propagate through a fixed-size child without changing
    // any painted value. Ignore diagnostic animation flags unless they affect a moving rest.
    let animated = TraceFlags.animated | TraceFlags.ancestorAnimated
    guard equalLaneBits(previous.rect, current.rect), equalLaneBits(prevWorld, world),
          equalLaneBits(prevExact, exact), prevRest.shownOrigin.coincides(with: rest.shownOrigin),
          prevRest.moving == rest.moving else { return false }
    if rest.moving {
        guard prevRest.restOrigin.coincides(with: rest.restOrigin), equalLaneBits(prevRest.rect, rest.rect),
              (previous.flags & animated != 0) == (current.flags & animated != 0) else { return false }
    }
    return previous.opacity.bitPattern == current.opacity.bitPattern
        && equalLaneBits(previous.transform, current.transform)
        && previous.rotateY.bitPattern == current.rotateY.bitPattern
        && previous.rotateX.bitPattern == current.rotateX.bitPattern
        && equalLaneBits(previous.anchor, current.anchor)
        && previous.blur.bitPattern == current.blur.bitPattern
        && equalLaneBits(previous.corners, current.corners)
        && equalColorBits(previous.fill, current.fill)
        && equalColorBits(previous.border, current.border)
        && equalMaskBits(previous.mask, current.mask)
        && previous.revealClip == current.revealClip
        && previous.phase == current.phase && previous.inFlow == current.inFlow
        && previous.draw.bitPattern == current.draw.bitPattern
}
