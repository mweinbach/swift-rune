import Foundation
import RuneMotion

/// What an element presents beyond its rect and opacity, as of the last frame (`Runtime.presentedPose`).
public struct Pose: Sendable, Equatable {
    public var rotation: Float
    /// Own presented horizontal and vertical tilt in radians, excluding ancestors.
    public var rotateX: Float
    public var rotateY: Float
    public var scale: Float
    public var shadows: [Shadow]
    public var moving: Bool

    public init(rotation: Float, scale: Float, shadows: [Shadow], moving: Bool,
                rotateX: Float = 0, rotateY: Float = 0) {
        self.rotation = rotation
        self.rotateX = rotateX
        self.rotateY = rotateY
        self.scale = scale
        self.shadows = shadows
        self.moving = moving
    }
}

/// One presented element as `Runtime.motionElements(_:)` reports it (`motion_elements.rs`).
public struct MotionElement: Sendable, Equatable {
    public var id: NodeId
    public var parent: Int?
    public var rect: [Float]
    public var visible: [Float]
    public var opacity: Float
    public var scale: Float
    public var loopPhase: Float
    public var textHash: UInt64
    public var flags: UInt16

    public static let EXITING: UInt16 = 1
    public static let SCROLLING: UInt16 = 2
    public static let GROWING: UInt16 = 4
    public static let LIVE: UInt16 = 8
    public static let VIRTUAL: UInt16 = 16
    public static let TEXT: UInt16 = 32
    public static let LOOP: UInt16 = 64
    public static let PAINTS: UInt16 = 128

    public static let exiting: UInt16 = EXITING
    public static let scrolling: UInt16 = SCROLLING
    public static let growing: UInt16 = GROWING
    public static let live: UInt16 = LIVE
    public static let virtual: UInt16 = VIRTUAL
    public static let text: UInt16 = TEXT
    public static let loop: UInt16 = LOOP
    public static let paints: UInt16 = PAINTS

    public init(
        id: NodeId,
        parent: Int?,
        rect: [Float],
        visible: [Float],
        opacity: Float,
        scale: Float,
        loopPhase: Float,
        textHash: UInt64,
        flags: UInt16
    ) {
        self.id = id
        self.parent = parent
        self.rect = rect
        self.visible = visible
        self.opacity = opacity
        self.scale = scale
        self.loopPhase = loopPhase
        self.textHash = textHash
        self.flags = flags
    }

    public func isFlag(_ flag: UInt16) -> Bool {
        (flags & flag) != 0
    }

    public func `is`(_ flag: UInt16) -> Bool {
        (flags & flag) != 0
    }

    /// Fixed-cost hash of up to the first 64 and last 64 UTF-8 bytes; 0 for empty or secure text.
    public static func computeTextHash(_ text: String) -> UInt64 {
        var text = text
        return text.withUTF8 { bytes in
            guard !bytes.isEmpty else { return 0 }
            var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(bytes.count)
            func mix(_ range: Range<Int>) {
                var idx = range.lowerBound
                while idx < range.upperBound {
                    let end = min(idx + 8, range.upperBound)
                    var word: UInt64 = 0
                    for i in idx..<end {
                        word |= UInt64(bytes[i]) << ((i - idx) * 8)
                    }
                    h = (h ^ word) &* 0x9e37_79b9_7f4a_7c15
                    h = (h << 29) | (h >> 35)
                    idx = end
                }
            }
            let head = min(bytes.count, 64)
            mix(0..<head)
            mix(max(head, bytes.count - 64)..<bytes.count)
            return max(h, 1)
        }
    }
}

internal struct PoseNodeSnapshot {
    var nodeId: NodeId
    var path: String
    var key: String?
    var rect: [Float]
    var opacity: Float
    var rotation: Float
    var tilt: Vec2
    var scale: Float
    var shadows: [Shadow]
    var moving: Bool
}

internal struct RawPoseNodeData {
    var nodeId: NodeId
    var anchorKey: String?
    var rotation: Float
    var tilt: Vec2
    var scale: Float
    var shadows: [Shadow]
    var ownMoving: Bool
    var ownScrolling: Bool
    var ownGrowingRow: Bool
    var ownLiveIntent: UInt32
    var ownMotionLive: Bool
    var instantHoverGroupRule: Bool
    var loopPhase: Double?
    var virtualExtent: Bool
    var revealing: Bool
}

/// Paint publishes rectangles, opacity and movement in ElementInfo. Retain only additional pose data.
internal struct NativeFrameInspection {
    var rawPoseByPath: [String: RawPoseNodeData]
    var landingHolds: Set<NodeId>
    var elementCount: Int
    var hasInheritedFlags: Bool
    enum PendingDetails { case none, native, reference }
    var pendingDetails: PendingDetails = .none
    var a11yMaterialized: Bool { pendingDetails == .none }
    var inheritedFlagsMaterialized = false
    var materialized = false
}

private enum PoseVisit: UInt8 { case unseen, visiting, done }

private struct PoseInheritance {
    var moving = false
    var scrolling = false
    var growing = false
    var motionLive = false
    var intent: UInt32 = 0

    mutating func formUnion(_ other: Self) {
        moving = moving || other.moving
        scrolling = scrolling || other.scrolling
        growing = growing || other.growing
        motionLive = motionLive || other.motionLive
        intent |= other.intent
    }
}

extension Runtime {
    private static var maxTrackedShadows: Int { 8 }

    @inline(__always)
    internal static func shadowGeomProp(_ index: Int) -> Prop<MotionRect> {
        Prop.custom(64 + UInt16(index * 2), .shape, name: "shadowGeom\(index)")
    }

    @inline(__always)
    internal static func shadowColorProp(_ index: Int) -> Prop<MotionColor> {
        Prop.custom(64 + UInt16(index * 2 + 1), .color, name: "shadowColor\(index)")
    }

    internal func syncShadowTracks(
        nodes: [FlatNode],
        prevNodes: [FlatNode],
        specs: [NodeSpec],
        at scaledNow: Double,
        cut: Bool,
        lands: Bool,
        prevMountedIds: Dictionary<NodeId, Int>.Keys
    ) {
        var prevShadowsById: [NodeId: [Shadow]] = [:]
        if !shadowTrackCounts.isEmpty {
            prevShadowsById.reserveCapacity(shadowTrackCounts.count)
            for pNode in prevNodes where shadowTrackCounts[pNode.nodeId] != nil {
                prevShadowsById[pNode.nodeId] = pNode.el.shadows
            }
        }
        for i in nodes.indices {
            let node = nodes[i]
            let nid = node.nodeId
            let count = min(node.el.shadows.count, Self.maxTrackedShadows)
            let prevCount = shadowTrackCounts[nid] ?? 0
            let fades = retreatingShadows.isEmpty ? nil : retreatingShadows.removeValue(forKey: nid)
            if count == 0 && prevCount == 0 && fades == nil { continue }
            let paintSp = i < specs.count ? specs[i].paintSpring : nil
            let isFresh = !prevMountedIds.contains(nid)
            let colorSp = i < specs.count && !cut && !lands && !reducedMotion && !isFresh ? specs[i].colorSpring : nil
            let prevShadows = prevShadowsById[nid]
            var retiring: [RetreatingShadow] = []
            if count < prevCount {
                for k in count..<prevCount {
                    if let prevShadows, k < prevShadows.count,
                       let entry = retireShadow(nid, slot: k, previous: prevShadows[k], spring: colorSp) {
                        retiring.append(entry)
                    } else {
                        scene.store.remove(nid, shadowColorProps[k])
                    }
                    liveStore.remove(nid, Self.shadowGeomProp(k))
                    liveStore.remove(nid, Self.shadowColorProp(k))
                }
            }
            if let fades {
                for entry in fades where entry.slot >= count {
                    let prop = shadowColorProps[entry.slot]
                    if let colorSp, colorSp != .none, scene.store.isAnimating(nid, prop) {
                        retiring.append(entry)
                    } else {
                        scene.store.remove(nid, prop)
                    }
                }
            }
            if !retiring.isEmpty { retreatingShadows[nid] = retiring }
            guard count > 0 else {
                shadowTrackCounts.removeValue(forKey: nid)
                continue
            }
            for k in 0..<count {
                let sh = node.el.shadows[k]
                let geom = MotionRect(left: sh.x, top: sh.y, right: sh.blur, bottom: sh.spread)
                let col = sh.color.motionColor
                let geomProp = Self.shadowGeomProp(k)
                let colProp = Self.shadowColorProp(k)
                let previous = prevShadows.flatMap { k < $0.count ? $0[k] : nil }
                let fading = fades?.first { $0.slot == k }.flatMap { entry in
                    scene.store.isAnimating(nid, shadowColorProps[k]) ? entry.shape : nil
                }
                commitShadowColor(nid, slot: k, previous: previous, priorFade: fading,
                                  shadow: sh, isFresh: isFresh, spring: colorSp)
                let kindChanged = (previous ?? fading).map {
                    $0.inset != sh.inset || $0.isAlphaCast != sh.isAlphaCast
                } ?? false
                if let fading, !kindChanged, !cut, !lands, paintSp != nil {
                    liveStore.snap(nid, geomProp, to: MotionRect(
                        left: fading.x, top: fading.y, right: fading.blur, bottom: fading.spread
                    ))
                }
                let shouldSnap = cut || lands || isFresh || paintSp == nil || !liveStore.has(nid, geomProp) || kindChanged
                if shouldSnap {
                    liveStore.snap(nid, geomProp, to: geom)
                    liveStore.snap(nid, colProp, to: col)
                } else if let sp = paintSp {
                    liveStore.set(nid, geomProp, to: geom, anim: .spring(sp), at: scaledNow)
                    liveStore.set(nid, colProp, to: col, anim: .spring(sp), at: scaledNow)
                }
            }
            shadowTrackCounts[nid] = count
        }
    }

    internal func resolvedShadows(for nid: NodeId, authored: [Shadow]) -> [Shadow] {
        guard !authored.isEmpty else { return [] }
        guard !shadowTrackCounts.isEmpty, shadowTrackCounts[nid] != nil else { return authored }
        return authored.enumerated().map { k, sh in
            guard k < Self.maxTrackedShadows else { return sh }
            let geomProp = Self.shadowGeomProp(k)
            let colProp = Self.shadowColorProp(k)
            var out = sh
            if let g = liveStore.get(nid, geomProp) {
                let settled = !liveStore.isMoving(nid, geomProp)
                    && abs(g.left - sh.x) < 1e-3
                    && abs(g.top - sh.y) < 1e-3
                    && abs(g.right - sh.blur) < 1e-3
                    && abs(g.bottom - sh.spread) < 1e-3
                if !settled {
                    out.x = g.left
                    out.y = g.top
                    out.blur = max(0, g.right)
                    out.spread = g.bottom
                }
            }
            if let ink = scene.store.get(nid, shadowColorProps[k]) {
                if scene.store.isAnimating(nid, shadowColorProps[k]) || ink != sh.color.motionColor {
                    out.color = Color(ink)
                }
            } else if let mc = liveStore.get(nid, colProp), liveStore.isMoving(nid, colProp) {
                out.color = Color(mc)
            }
            return out
        }
    }

    internal func paintPoseSpringing(for nid: NodeId, shadowCount: Int) -> Bool {
        if scene.store.isMoving(nid, Props.ICON_TURN) || brightnessSpringing(nid) {
            return true
        }
        if hasRetreatingShadows(nid) { return true }
        guard shadowCount > 0, !shadowTrackCounts.isEmpty, shadowTrackCounts[nid] != nil else {
            return false
        }
        let tracked = min(shadowCount, Self.maxTrackedShadows)
        for k in 0..<tracked {
            if liveStore.isMoving(nid, Self.shadowGeomProp(k)) || liveStore.isMoving(nid, Self.shadowColorProp(k))
                || scene.store.isMoving(nid, shadowColorProps[k]) {
                return true
            }
        }
        return false
    }

    internal func computeOwnLiveIntent(el: borrowing El<State>) -> (bits: UInt32, motionLive: Bool) {
        // Authored MotionIntent bits belong to the gate, and must not become
        // live property bits (for example, overshoot is not live position).
        var bits: UInt32 = 0
        var motionLive = false
        for b in el.liveBindings where b.enter == nil {
            switch b.target {
            case .offset:
                bits |= 1
                motionLive = true
            case .scale, .rect, .width, .height, .widthFrac, .heightFrac, .rotation, .rotateY, .rotateX:
                bits |= 1 | 2
                motionLive = true
            case .opacity:
                bits |= 4
                motionLive = true
            case .conicAngle, .dashPhase, .iconProgress, .blur, .motionBlur, .motionBlurAffine, .trim, .fill, .textColor, .borderColor, .shadowColor, .gradientTop, .gradientBottom:
                break
            }
        }
        return (bits, motionLive)
    }

    internal func computeInstantHoverGroupRule(snap: borrowing FlatNode) -> Bool {
        guard snap.el.groupOpacity != nil else { return false }
        var cur = snap.parentIndex
        while let pIdx = cur, flatNodes.indices.contains(pIdx) {
            if flatNodes[pIdx].el.hoverBg != nil || flatNodes[pIdx].el.isHoverGroup {
                let hc = hoverCurvesById[flatNodes[pIdx].nodeId] ?? flatNodes[pIdx].el.hoverMotionSpec
                if let hc, case .instant = hc.enter.curve {
                    return true
                }
                if let hc, case .instant = hc.exit.curve {
                    return true
                }
                return false
            }
            cur = flatNodes[pIdx].parentIndex
        }
        return false
    }

    internal func movingGrowthPaintPaths() -> Set<String> {
        var paths: Set<String> = []
        for (key, row) in growthRows where row.track.moving {
            if let path = slice2State.growthRowPathByKey[key] {
                paths.insert(path)
            } else if let separator = key.firstIndex(of: ":") {
                paths.insert(String(key[key.index(after: separator)...]))
            }
        }
        return paths
    }

    internal func needsPaintPose(
        _ node: borrowing FlatNode, el: borrowing El<State>, rotation: Float, shadows: [Shadow], growing: Bool, inFlight: Bool
    ) -> Bool {
        if rotation != 0 || !shadows.isEmpty || el.anchor != nil || !el.liveBindings.isEmpty
            || el.groupOpacity != nil || !el.layout.scrollAxes.isEmpty || el.layoutAnim?.travel == .screen
            || growing || inFlight { return true }
        if (!loopRuntime.tracks.isEmpty && loopRuntime.tracks[node.nodeId] != nil)
            || isActiveVirtualPath(node.path)
            || (el.iconPayload != nil && scene.store.isMoving(node.nodeId, Props.ICON_TURN)) { return true }
        return el.runtimeExtraCount != 0 && (el.runtimeExtra("motionGate.motionIntent") != nil
            || el.runtimeExtra("motionGate.inGrowingRow") != nil || el.runtimeExtra("motionGate.revealing") != nil)
    }

    internal func inspectPaintedNode(
        _ snap: borrowing FlatNode, el: borrowing El<State>, rotation: Float, tilt: Vec2, scale: Float, shadows: [Shadow], liveShadowColor: Color?,
        loopAlphaApplied: Bool = true, spatialMoving: Bool, flightTarget: Bool, inFlight: Bool, growthMoving: Bool? = nil
    ) -> RawPoseNodeData {
        var nodeLoopPhase: Double?
        var ownLoopActive = false
        if let track = loopRuntime.tracks[snap.nodeId] {
            let nodeTime = scene.store.nodeTime(snap.nodeId)
            nodeLoopPhase = track.held(reducedMotion) && !track.isFinite ? 0 : track.phase(at: nodeTime)
            ownLoopActive = track.runs(at: nodeTime, reducedMotion: reducedMotion)
        }
        let isOwnScrollGliding = !el.layout.scrollAxes.isEmpty
            && (scrollGlidingPaths.contains(snap.path) || scrollStore.isMoving(NodeId.hash("scroll:" + snap.path), Props.SCROLL))
        let isOwnScrollMoving = isOwnScrollGliding || (!el.layout.scrollAxes.isEmpty
            && (frameMovedScrollPaths.contains(snap.path) || slice2State.scrollModes[snap.path]?.hand.scrolling == true))
        let rowTrackMoving = growthMoving ?? (!growthRows.isEmpty && (growthRows["growth:\(snap.path)"]?.track.moving == true
            || growthRows["fold:\(snap.path)"]?.track.moving == true))
        let isOwnGrowthMoving = rowTrackMoving || ((el.runtimeExtra("motionGate.inGrowingRow") as? Bool) ?? false)
        let nodeRevealing = flightTarget
            || ((el.runtimeExtra("motionGate.revealing") as? Bool) ?? false)
        let ownPaintPoseMoving = paintPoseSpringing(for: snap.nodeId, shadowCount: shadows.count)
        let nodeOwnMoving = spatialMoving
            || ownPaintPoseMoving
            || ownLoopActive
            || inFlight
            || isOwnGrowthMoving
        let (ownLiveBits, ownMotionLive) = computeOwnLiveIntent(el: el)
        let isVirtualExt = isActiveVirtualPath(snap.path)
            && el.background.a == 0
            && el.borderWidth == 0
            && shadows.isEmpty
            && el.plainText == nil
            && el.richSpans == nil
            && el.liveText == nil
            && el.iconPayload == nil

        var paintedShadows = shadows
        if !el.shadows.isEmpty, let first = shadows.first, liveShadowColor != nil || !loopAlphaApplied {
            // The software path already poses authored colors. Live ink always replaces
            // that source before the loop's alpha multiplier.
            let ink = (liveShadowColor ?? first.color).scaleAlpha(shadowLoopAlpha(snap.nodeId, 0))
            if ink != first.color { paintedShadows[0].color = ink }
        }
        return RawPoseNodeData(
            nodeId: snap.nodeId,
            anchorKey: el.anchor?.key,
            rotation: rotation,
            tilt: tilt,
            scale: scale,
            shadows: paintedShadows,
            ownMoving: nodeOwnMoving || isOwnScrollGliding,
            ownScrolling: isOwnScrollMoving,
            ownGrowingRow: isOwnGrowthMoving,
            ownLiveIntent: ownLiveBits,
            ownMotionLive: ownMotionLive,
            instantHoverGroupRule: computeInstantHoverGroupRule(snap: snap),
            loopPhase: nodeLoopPhase,
            virtualExtent: isVirtualExt,
            revealing: nodeRevealing
        )
    }

    internal func finalizeElementTreeSnapshots(
        infos: inout [ElementInfo],
        rawPoseByPath: [String: RawPoseNodeData],
        landingHolds: Set<NodeId>,
        nativeCount: Int? = nil, motionElements: Bool = true
    ) {
        let count = nativeCount ?? infos.count
        var infoIdxByPath: [String: Int] = [:]
        if nativeCount == nil {
            infoIdxByPath.reserveCapacity(count)
            for i in 0..<count { infoIdxByPath[infos[i].path] = i }
        }

        // Resolve step_up index: anchored target (`el.anchor?.key`) first, else DFS tree parent.
        var stepUpIdx = [Int?](repeating: nil, count: count)
        var treeParentIdx = [Int?](repeating: nil, count: count)
        for i in 0..<count {
            let info = infos[i]
            if nativeCount != nil {
                treeParentIdx[i] = info.parentIndex
            } else if let pid = info.parentIndex, flatNodes.indices.contains(pid),
               let mappedParent = infoIdxByPath[flatNodes[pid].path],
               mappedParent != i {
                treeParentIdx[i] = mappedParent
            } else if let slash = info.path.lastIndex(of: "/"), slash > info.path.startIndex {
                let parentPath = String(info.path[..<slash])
                if let mappedParent = infoIdxByPath[parentPath], mappedParent != i {
                    treeParentIdx[i] = mappedParent
                }
            }
            if let anchorKey = rawPoseByPath[info.path]?.anchorKey {
                if let matchIdx = infos.prefix(count).firstIndex(where: {
                    !$0.exiting && selectsElementSelector(anchorKey, path: $0.path, key: $0.key)
                }) {
                    stepUpIdx[i] = matchIdx
                } else {
                    stepUpIdx[i] = treeParentIdx[i]
                }
            } else {
                stepUpIdx[i] = treeParentIdx[i]
            }
        }

        // Most parents precede their children. An anchor can target any later node or form a cycle.
        // Memoize each inclusive ancestor union once, including every member of an anchor cycle.
        var inherited = [PoseInheritance]()
        inherited.reserveCapacity(count)
        for info in infos.prefix(count) {
            let raw = rawPoseByPath[info.path]
            let landing = !landingHolds.isEmpty && landingHolds.contains(raw?.nodeId ?? NodeId.hash(info.path))
            inherited.append(PoseInheritance(
                moving: info.moving || raw?.ownMoving == true,
                scrolling: raw?.ownScrolling == true,
                growing: raw?.ownGrowingRow == true,
                motionLive: landing || raw?.ownMotionLive == true,
                intent: (raw?.ownLiveIntent ?? 0) | (landing ? 1 | 2 : 0)
                    | (raw?.instantHoverGroupRule == true ? 4 | 16 : 0)
            ))
        }
        var visit = [PoseVisit](repeating: .unseen, count: count)
        var chain: [Int] = []
        for i in 0..<count where visit[i] == .unseen {
            var cursor: Int? = i
            while let c = cursor, visit[c] == .unseen {
                visit[c] = .visiting
                chain.append(c)
                cursor = stepUpIdx[c]
            }
            var parent = PoseInheritance()
            if let c = cursor {
                if visit[c] == .done {
                    parent = inherited[c]
                } else {
                    for member in chain.reversed() {
                        parent.formUnion(inherited[member])
                        if member == c { break }
                    }
                }
            }
            while let member = chain.popLast() {
                parent.formUnion(inherited[member])
                inherited[member] = parent
                visit[member] = .done
            }
        }

        var nextPoseNodes: [PoseNodeSnapshot] = []
        var nextMotion: [MotionElement] = []
        if motionElements {
            nextPoseNodes.reserveCapacity(count)
            nextMotion.reserveCapacity(count)
        }

        for i in 0..<count {
            let motion = inherited[i]
            let parent = stepUpIdx[i].map { inherited[$0] }
            infos[i].moving = motion.moving
            infos[i].scrolling = parent?.scrolling == true
            infos[i].inGrowingRow = parent?.growing == true
            infos[i].liveIntent |= motion.intent
            guard motionElements else { continue }
            let info = infos[i]
            let raw = rawPoseByPath[info.path]
            let nid = raw?.nodeId ?? NodeId.hash(info.path)
            let reportedRect = info.rect
            nextPoseNodes.append(PoseNodeSnapshot(
                nodeId: nid,
                path: info.path,
                key: info.key,
                rect: reportedRect,
                opacity: info.opacity,
                rotation: raw?.rotation ?? 0,
                tilt: raw?.tilt ?? .zero,
                scale: raw?.scale ?? info.scale,
                shadows: raw?.shadows ?? [],
                moving: info.moving
            ))

            var flags: UInt16 = 0
            if info.exiting { flags |= MotionElement.EXITING }
            if info.scrolling { flags |= MotionElement.SCROLLING }
            if info.inGrowingRow || info.revealing { flags |= MotionElement.GROWING }
            if motion.motionLive { flags |= MotionElement.LIVE }
            if info.virtualExtent { flags |= MotionElement.VIRTUAL }
            if info.role == .text { flags |= MotionElement.TEXT }
            if info.loopPhase != nil { flags |= MotionElement.LOOP }
            let hash: UInt64
            if info.secure || info.text == nil {
                hash = 0
            } else {
                hash = MotionElement.computeTextHash(info.text!)
            }
            if info.fill.a > 0.01 || hash != 0 {
                flags |= MotionElement.PAINTS
            }
            nextMotion.append(MotionElement(
                id: nid,
                parent: treeParentIdx[i],
                rect: reportedRect,
                visible: info.visible,
                opacity: info.opacity,
                scale: info.scale,
                loopPhase: info.loopPhase.map(Float.init) ?? Float.nan,
                textHash: hash,
                flags: flags
            ))
        }

        if motionElements {
            lastPoseNodes = nextPoseNodes
            lastMotionElements = nextMotion
        }
    }

    internal func invalidateNativeMotionElements() {
        nativeInspection?.materialized = false
    }

    internal func materializeNativeInspection(motionElements: Bool = true) {
        guard let snapshot = nativeInspection, !snapshot.materialized,
              motionElements || !snapshot.inheritedFlagsMaterialized else { return }
        finalizeElementTreeSnapshots(
            infos: &lastElements, rawPoseByPath: snapshot.rawPoseByPath,
            landingHolds: snapshot.landingHolds, nativeCount: snapshot.elementCount, motionElements: motionElements
        )
        for index in snapshot.elementCount..<lastElements.count {
            if let parent = lastElements[index].parentIndex, parent < snapshot.elementCount {
                lastElements[index].moving = lastElements[parent].moving
            }
        }
        nativeInspection?.inheritedFlagsMaterialized = true
        nativeInspection?.materialized = motionElements
    }

    /// Reports follow paint order. An exit in a former parent can precede a
    /// newly mounted element with the same key. Prefer the live match, retaining
    /// the exit for qualified selectors and queries after removal.
    private func presentedIndex(_ selector: String) -> Int? {
        let qualified = selector.utf8.contains(0x2f)
        func matches(_ path: String, _ key: String?) -> Bool {
            qualified ? selectsElementSelector(selector, path: path, key: key) : matchesAuthoredKey(key, selector)
        }
        if let snapshot = nativeInspection {
            var hasExit = false
            let live = reportedElementIndex(count: snapshot.elementCount) { identity in
                guard matches(identity.path, identity.key) else { return false }
                if identity.exiting { hasExit = true; return false }
                return true
            }
            if live != nil || !hasExit { return live }
            return reportedElementIndex(count: snapshot.elementCount) { matches($0.path, $0.key) }
        }
        var exit: Int?
        for i in lastPoseNodes.indices {
            let pose = lastPoseNodes[i]
            guard matches(pose.path, pose.key) else { continue }
            if lastMotionElements[i].flags & MotionElement.EXITING == 0 { return i }
            if exit == nil { exit = i }
        }
        return exit
    }

    /// Drawn `[x, y, w, h]` in points and effective opacity (ancestors included) of the element
    /// matching `key`, exiting or not, as of the last frame (`elements.rs:406`).
    public func presented(_ key: String) -> (rect: [Float], opacity: Float)? {
        syncRetainedHitsForInput()
        guard let index = presentedIndex(key) else { return nil }
        if nativeInspection != nil {
            let info = reportedElement(at: index)
            return (info.rect, info.opacity)
        }
        let matched = lastPoseNodes[index]
        if retainedPaint?.projected != nil, let rect = presentedRectByPath[matched.path] {
            return (LayoutReadConstants.rectArray(rect), hitGeometryByPath[matched.path]?.opacity ?? matched.opacity)
        }
        return (matched.rect, matched.opacity)
    }

    /// The presented rotation, scale, and shadows of the element matching `key`, exiting or not,
    /// as of the last frame, and whether any spring or decorative loop still moves them (`elements.rs:497`).
    public func presentedPose(_ key: String) -> Pose? {
        guard let index = presentedIndex(key) else { return nil }
        if let snapshot = nativeInspection, !snapshot.materialized {
            let node = reportedElement(at: index)
            let raw = snapshot.rawPoseByPath[node.path]
            var moving = node.moving || raw?.ownMoving == true
            if !moving && snapshot.hasInheritedFlags {
                var visited: Set<Int> = []
                var cursor: Int? = index
                while let i = cursor, visited.insert(i).inserted {
                    let info = reportedElement(at: i)
                    let own = snapshot.rawPoseByPath[info.path]
                    if info.moving || own?.ownMoving == true {
                        moving = true
                        break
                    }
                    cursor = info.parentIndex
                    if let anchor = own?.anchorKey, let target = reportedElementIndex(count: snapshot.elementCount, where: {
                        !$0.exiting && selectsElementSelector(anchor, path: $0.path, key: $0.key)
                    }) { cursor = target }
                }
            }
            return Pose(rotation: raw?.rotation ?? 0, scale: node.scale, shadows: raw?.shadows ?? [],
                        moving: moving, rotateX: raw?.tilt.x ?? 0, rotateY: raw?.tilt.y ?? 0)
        }
        let snap = lastPoseNodes[index]
        return Pose(
            rotation: snap.rotation,
            scale: snap.scale,
            shadows: snap.shadows,
            moving: snap.moving,
            rotateX: snap.tilt.x, rotateY: snap.tilt.y
        )
    }

    /// Fills `out` with the presented `MotionElement`s of the last frame in tree order,
    /// preserving `out`'s existing capacity (`motion_elements.rs:78`).
    public func motionElements(_ out: inout [MotionElement]) {
        materializeNativeInspection()
        out.removeAll(keepingCapacity: true)
        out.append(contentsOf: lastMotionElements)
    }

    /// Convenience returning a new array of the last frame's `MotionElement`s.
    public func motionElements() -> [MotionElement] {
        materializeNativeInspection()
        return lastMotionElements
    }

    /// Returns `(path, key)` for the element with `id`, as `ElementInfo.path` and `ElementInfo.key` (`motion_elements.rs:156`).
    public func elementPath(_ id: NodeId) -> (path: String, key: String?)? {
        if let n = mountedNode(id) {
            return (n.path, n.key)
        }
        if let n = exitingSnapshots[id] {
            return (n.path, n.key)
        }
        materializeNativeInspection()
        if let p = lastPoseNodes.first(where: { $0.nodeId == id }) {
            return (p.path, p.key)
        }
        return nil
    }

    // MARK: - Font Families (`runtime/font_families.rs`) & Event Log (`runtime/event_log.rs`)

    /// Switches the sans and monospace slots for this window. Other windows on this thread
    /// take up the choice on their next frame (`Runtime::set_font_families`).
    public func setFontFamilies(_ sans: String, _ mono: String) {
        let changed = textSystem.isIsolated
            ? textSystem.setFamilies(sans: sans, mono: mono)
            : textSystem.chooseWindowFontFamilies(sans: sans, mono: mono)
        if changed {
            invalidateFontFamilyLayout(at: currentTime)
        }
    }

    /// The host changed the scale or metrics of this window's text provider.
    /// Preserve the currently presented layout until the next commit, while
    /// invalidating memoized views and intrinsic leaf measurements together.
    public func invalidateTextMeasurements() {
        textSystem.invalidateMeasurements()
        invalidateFontFamilyLayout(at: currentTime)
    }

    internal func invalidateFontFamilyLayout(at now: Double) {
        clearMemo()
        retainedLayout = RetainedLayoutCoordinator()
        // A provider can change the metrics of an otherwise identical tree.
        // Reflow on the same frame as the new runs, just like a viewport resize.
        dirtyCommit(at: now, why: CommitWhy.dirty | CommitWhy.relayout)
        userResizeNeedsCut = true
    }

    /// Current sans and mono font family slot strings (`Runtime::font_families`).
    public var fontFamilies: (sans: String, mono: String) {
        textSystem.families()
    }

    /// Records a diagnostic event marker when `recordEvents || traceChannels != nil` (`runtime/event_log.rs`).
    internal func logEvent(_ event: @autoclosure () -> String) {
        guard recordEvents || traceChannels != nil || inputMachines.traceChannelsActive else { return }
        RuntimeEventLog.push(&events, event())
    }
}

extension Tx {
    /// Queues switching the runtime's `.systemUI` (`sans`) and `.monospace` (`mono`) font family slots (`Tx::set_font_families`).
    public mutating func setFontFamilies(_ sans: String, _ mono: String) {
        runtimeActions["fontFamilies"] = (sans, mono)
    }
}
