import RuneMotion

/// Mounts use only authored curves. The same immutable node in a later
/// commit may receive default style motion, which the replay must restore.
struct FlatMountedAnimations {
    let scale: Anim<Vec2>?
    let opacity: Anim<Float>?
    let snapMount: Bool

    func restore(to spec: inout NodeSpec) {
        spec.scaleAnim = scale
        spec.opacityAnim = opacity
        spec.snapMount = snapMount
        spec.enterDelay = 0
    }
}

/// Inputs consumed by descendant motion specs and text elision during flattening.
struct FlatMemoFrame: Equatable {
    var commit: TxCommit
    var cut: Bool
    let motion: MotionSource?
    let colorSpring: Spring?
    let reducedMotion: Bool
    let scale: Float
    let textEpoch: UInt64
    let language: String?
    let smoothing: FontSmoothing
}

struct FlatMemoContext: Equatable {
    var frame: FlatMemoFrame
    let flow: Flow
    let directed: Bool
    let inert: Bool
    let z: Int
    let instant: Bool
    let instantEntrances: Bool
    let row: ParityRowLayout
    let underFold: Bool
    let styleSpring: Spring?
}

extension NodeSpec {
    /// A cut publishes the same geometry and authored values as an ordinary
    /// commit. Keep the transition for later exits, but do not start a track.
    mutating func cutMemoMotion() {
        layoutAnim = nil
        styleSpring = nil
        colorSpring = nil
        paintSpring = nil
        offsetAnim = nil
        opacityAnim = nil
        scaleAnim = nil
        rotateAnim = nil
        rotateYAnim = nil
        rotateXAnim = nil
        blurMotion = nil
        snapMount = true
        enterDelay = 0
    }
}

struct FlatMemoCapture<State> {
    let owner: FlatMemoPaths<State>
    let root: Int
    let children: [LayoutEngine.ResultNode]
    let context: FlatMemoContext
    // A retained sibling range need not start immediately after its
    // parent. Every direct child in the range is included, with its tree.
    var siblingStart: Int? = nil
    var siblingCount: Int? = nil

    var start: Int { siblingStart ?? (root + 1) }
}

/// The authored root of an indexed virtual row can remain identical while its position,
/// clip and mount index change. Other memo roots may have new modifiers every frame.
final class MemoFlatRowRoot<State> {
    weak var source: AnyObject?
    let layoutProjection: VirtualRowLayout<State>?
    let inherited: FlatMemoContext
    let childContext: FlatMemoContext
    let node: Runtime<State>.FlatNode
    let motion: NodeSpec
    let instant: Bool
    let clipsChildren: Bool
    let parentHasGrowth: Bool

    init(source: Runtime<State>.CachedVirtualRow, inherited: FlatMemoContext, childContext: FlatMemoContext,
         node: Runtime<State>.FlatNode, motion: NodeSpec, instant: Bool, parentHasGrowth: Bool) {
        self.source = source.rootIdentity
        self.layoutProjection = source.layoutProjection
        self.inherited = inherited
        self.childContext = childContext
        // A root element normally borrows its virtual list's entire sibling buffer.
        // Keep just the resolved element after the window advances.
        var snapshot = node
        snapshot.element.detachFromSiblings()
        self.node = snapshot
        self.motion = motion
        self.instant = instant
        self.parentHasGrowth = parentHasGrowth
        let el = node.el
        clipsChildren = el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil
    }

    func append(to flat: inout [Runtime<State>.FlatNode], specs: inout [NodeSpec], instants: inout [Bool],
                parent: Int, localRect: MotionRect, origin: Vec2, unscrolled: Vec2, clip: MotionRect,
                fades: [EdgeFadeSpec], enclosing: Int?, vertical: Int?, horizontal: Int?) -> MotionRect {
        var current = node
        current.damage = .reused
        current.index = flat.count
        current.parentIndex = parent
        current.screenScale = current.el.resolveScreenScale(flat[parent].screenScale)
        current.localRect = localRect
        let target = MotionRect.fromXYWH(origin.x + localRect.x, origin.y + localRect.y, localRect.width, localRect.height)
        let absolute = MotionRect.fromXYWH(unscrolled.x + localRect.x, unscrolled.y + localRect.y, localRect.width, localRect.height)
        current.place(target: target, unscrolled: absolute,
                      committed: localRect.translated(flat[parent].committedLayoutTarget.origin),
                      zoomed: target, bounds: FlatNodeProjection.bounds(absolute))
        current.clipRect = clip
        current.activeClipFades = fades
        current.enclosingScrollIndex = enclosing
        current.enclosingVScrollIndex = vertical
        current.enclosingHScrollIndex = horizontal
        var spec = motion
        spec.rect = current.targetRect
        flat.append(current)
        specs.append(spec)
        instants.append(instant)
        return clipsChildren ? current.el.childClipAxes.intersect(clip, current.targetRect) : clip
    }
}

/// One memo root's already flattened descendants. Root modifiers always run on the current
/// pass. Row positions, viewport clips, indices and enclosing scroll views can change.
final class MemoFlatSpan<State> {
    typealias Node = Runtime<State>.FlatNode
    let context: FlatMemoContext
    let children: [LayoutEngine.ResultNode]
    let rootIndex: Int
    let startIndex: Int
    let worldOrigin: Vec2
    let unscrolledOrigin: Vec2
    let committedOrigin: Vec2
    let nodes: [Node]
    let specs: [NodeSpec]
    let instants: [Bool]
    let matchesCaptureSpecs: Bool

    /// An ordinary cached spec can also supply an instant commit. The reverse
    /// is unsafe because the authored curves have already been discarded.
    /// Explicit horizontal streams can animate even inside an instant commit.
    func canCutMotion(for next: FlatMemoContext) -> Bool {
        guard next.frame.commit == .instant, context.frame.commit == .animate,
              !context.frame.cut else { return false }
        var inherited = context
        inherited.frame.commit = next.frame.commit
        inherited.frame.cut = next.frame.cut
        return inherited == next && nodes.allSatisfy { !$0.el.hasAnimatedChanges }
    }
    let clipsChildren: [Bool]
    // A retry or settle pass can measure a span without installing it in the runtime.
    // Only the commit that swapped in these nodes may certify their previous indices.
    private var appliedGeneration: UInt64?
    private var appliedStart = 0
    // A sibling variant of a memoized virtual row may share identical node identities,
    // observer roles, authored text/border ink and accessibility projection (for example,
    // toggling text selectability across diff copy sides). Certify that pair once.
    private weak var certifiedProjectionSibling: MemoFlatSpan<State>?
    private weak var rejectedProjectionSibling: MemoFlatSpan<State>?

    func markApplied(start: Int, generation: UInt64) {
        appliedStart = start
        appliedGeneration = generation
    }

    func appliedRange(at generation: UInt64) -> Range<Int>? {
        guard appliedGeneration == generation else { return nil }
        return appliedStart..<(appliedStart + nodes.count)
    }

    func sharesProjection(with other: MemoFlatSpan<State>) -> Bool {
        if certifiedProjectionSibling === other { return true }
        if rejectedProjectionSibling === other { return false }
        guard nodes.count == other.nodes.count else {
            rejectedProjectionSibling = other
            return false
        }
        let compatible = nodes.indices.allSatisfy { i in
            let a = nodes[i], b = other.nodes[i]
            guard a.nodeId == b.nodeId, a.path == b.path, a.key == b.key,
                  a.parentIndex.map({ $0 - rootIndex }) == b.parentIndex.map({ $0 - other.rootIndex }),
                  a.effectiveInert == b.effectiveInert, a.screenScale == b.screenScale else { return false }
            let ea = a.el, eb = b.el
            guard LayoutObserverTraits(ea).bits == LayoutObserverTraits(eb).bits,
                  ea.textColor == eb.textColor, ea.borderColor == eb.borderColor,
                  ea.borderWidth == eb.borderWidth, ea.borderSides == eb.borderSides,
                  ea.role == eb.role, ea.isA11yHidden == eb.isA11yHidden,
                  ea.a11yDisabled == eb.a11yDisabled, ea.focusable == eb.focusable,
                  ea.explicitlyFocusable == eb.explicitlyFocusable, ea.focusOptOut == eb.focusOptOut,
                  ea.isModal == eb.isModal, ea.isSecure == eb.isSecure, ea.opacity == eb.opacity,
                  ea.largeContentRef() == eb.largeContentRef(),
                  ea.a11yLabel == eb.a11yLabel, ea.a11yHelp == eb.a11yHelp,
                  ea.a11yDescription == eb.a11yDescription, ea.a11yValue == eb.a11yValue,
                  ea.a11yChecked == eb.a11yChecked, ea.a11yExpanded == eb.a11yExpanded,
                  ea.a11ySelected == eb.a11ySelected, ea.a11yLevel == eb.a11yLevel,
                  ea.a11yPressable == eb.a11yPressable, ea.plainText == eb.plainText,
                  ea.richSpans == eb.richSpans,
                  ea.a11yPosInSet?.position == eb.a11yPosInSet?.position,
                  ea.a11yPosInSet?.size == eb.a11yPosInSet?.size else { return false }
            return true
        }
        if compatible {
            certifiedProjectionSibling = other
            other.certifiedProjectionSibling = self
        } else {
            rejectedProjectionSibling = other
            other.rejectedProjectionSibling = self
        }
        return compatible
    }

    init?(_ capture: FlatMemoCapture<State>, flat: [Node], specs: [NodeSpec], instants: [Bool],
          mountedAnimations: [Int: FlatMountedAnimations], stable: (NodeId) -> Bool) {
        let start = capture.start
        var roots = 0
        var end = start
        var clips: [Bool] = []
        var hasFreshMount = false
        while end < flat.count, let parent = flat[end].parentIndex, parent >= capture.root {
            if parent == capture.root {
                if let limit = capture.siblingCount, roots == limit { break }
                roots += 1
            } else if parent < start {
                return nil
            }
            let node = flat[end]
            let el = node.el
            // These elements have independent mutable state, side effects, or their own
            // coordinate system. Re-evaluate them through the ordinary flatten path.
            guard !node.isHidden, el.anchor == nil, el._cold?.spanYOfKey == nil, el.layout.scrollAxes.isEmpty,
                  el._cold?.retainedRegion == nil, el._cold?.portalData == nil,
                  !el.isSecure, !el.inheritsSecureText, !el.isModal, !el.hasEditLens, !el.isImeCursor,
                  el.authoredScale == Vec2(1, 1), el.offset == .zero, el.rotate == 0, !el.hasPerspectiveTransform, !el.hasLayerAffine, !node.screenScale.any, !el.isScreenBox,
                  el.loopingSpec == nil, el.clipFade == nil, el.pressBg == nil,
                  el.flightId == nil, el.layoutAnim?.travel != .screen,
                  el.growthSpec == nil, el.foldGlideSpec == nil, el.virtualEstimate == nil else {
                capture.owner.allowsSpan = false
                return nil
            }
            if mountedAnimations.index(forKey: end) != nil {
                hasFreshMount = true
            } else if !stable(node.nodeId) { return nil }
            clips.append(el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil)
            end += 1
        }
        guard end > start, capture.siblingCount == nil || capture.siblingCount == roots else { return nil }
        startIndex = start
        self.context = capture.context
        self.children = capture.children
        rootIndex = capture.root
        let parent = flat[capture.root]
        worldOrigin = parent.targetRect.origin
        unscrolledOrigin = parent.unscrolledRect.origin
        committedOrigin = parent.committedLayoutTarget.origin
        var capturedNodes = Array(flat[start..<end])
        if capture.siblingCount != nil {
            // The expanded sibling buffer also contains the live retained
            // host. Keep only roots belonging to this immutable range.
            for i in capturedNodes.indices where capturedNodes[i].parentIndex == capture.root {
                capturedNodes[i].element.detachFromSiblings()
            }
        }
        self.nodes = capturedNodes
        var changedSpec = false
        var replaySpecs = Array(specs[start..<end])
        if hasFreshMount {
            for i in replaySpecs.indices {
                if let mounted = mountedAnimations[start + i],
                   replaySpecs[i].scaleAnim != mounted.scale || replaySpecs[i].opacityAnim != mounted.opacity
                    || replaySpecs[i].snapMount != mounted.snapMount || replaySpecs[i].enterDelay != 0 {
                    changedSpec = true
                    mounted.restore(to: &replaySpecs[i])
                }
            }
        }
        matchesCaptureSpecs = !changedSpec
        self.specs = replaySpecs
        self.instants = Array(instants[start..<end])
        clipsChildren = clips
    }

    private static func sameBuffer<T>(_ a: [T], _ b: [T]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { x in
            b.withUnsafeBufferPointer { x.baseAddress == $0.baseAddress }
        }
    }

    static func equalLayouts(_ lhs: [LayoutEngine.ResultNode], _ rhs: [LayoutEngine.ResultNode]) -> Bool {
        if sameBuffer(lhs, rhs) { return true }
        var pending = [(lhs, rhs)]
        while let (a, b) = pending.popLast() {
            guard a.count == b.count else { return false }
            for i in a.indices {
                guard a[i].layout == b[i].layout else { return false }
                if !sameBuffer(a[i].children, b[i].children) { pending.append((a[i].children, b[i].children)) }
            }
        }
        return true
    }

    func append(to flat: inout [Node], byPath: inout [String: Int], byId: inout [NodeId: Int],
                specs currentSpecs: inout [NodeSpec], instants currentInstants: inout [Bool],
                root: Int, clip: MotionRect, fades: [EdgeFadeSpec],
                enclosing: Int?, vertical: Int?, horizontal: Int?) {
        // A retained host can grow or shrink its *subtree* independently of
        // its fixed rectangle. Descendants shift by the range delta, while
        // each direct sibling must still point at the enclosing parent.
        let shift = flat.count - startIndex
        let parentMoved = root != rootIndex
        let moved = flat[root].targetRect.origin != worldOrigin
        let movedUnscrolled = flat[root].unscrolledRect.origin != unscrolledOrigin
        let movedCommitted = flat[root].committedLayoutTarget.origin != committedOrigin
        let inheritedClipChanged = nodes[0].clipRect != clip
        let fadesChanged = !Self.sameBuffer(fades, nodes[0].activeClipFades) && fades != nodes[0].activeClipFades
        let viewportChanged = enclosing != nodes[0].enclosingScrollIndex
            || vertical != nodes[0].enclosingVScrollIndex || horizontal != nodes[0].enclosingHScrollIndex
        let scrollMembershipChanged = (enclosing == nil) != (nodes[0].enclosingScrollIndex == nil)
        let start = flat.count
        flat.append(contentsOf: nodes)
        currentSpecs.append(contentsOf: specs)
        currentInstants.append(contentsOf: instants)
        if shift == 0 && !parentMoved && !moved && !movedUnscrolled && !movedCommitted && !inheritedClipChanged && !fadesChanged && !viewportChanged {
            for offset in nodes.indices {
                flat[start + offset].damage = .reused
                byPath[nodes[offset].path] = start + offset
                byId[nodes[offset].nodeId] = start + offset
            }
            return
        }

        // Relocate the appended snapshot in place. Scroll alone changes window coordinates;
        // the committed layout and the unscrolled geometry retain their independent origins.
        flat.withUnsafeMutableBufferPointer { output in
            currentSpecs.withUnsafeMutableBufferPointer { motion in
                for offset in nodes.indices {
                    let slot = start + offset
                    output[slot].damage = .reused
                    let oldParent = output[slot].parentIndex!
                    let parent = oldParent == rootIndex ? root : oldParent + shift
                    let local = output[slot].localRect
                    if shift != 0 || parentMoved {
                        output[slot].index = slot
                        output[slot].parentIndex = parent
                    }
                    if moved || movedCommitted || movedUnscrolled {
                        let origin = output[parent].targetRect.origin
                        let base = output[parent].unscrolledRect.origin
                        let target = moved
                            ? MotionRect.fromXYWH(origin.x + local.x, origin.y + local.y, local.width, local.height)
                            : output[slot].targetRect
                        let absolute = movedUnscrolled
                            ? MotionRect.fromXYWH(base.x + local.x, base.y + local.y, local.width, local.height)
                            : output[slot].unscrolledRect
                        let natural = movedCommitted
                            ? local.translated(output[parent].committedLayoutTarget.origin)
                            : output[slot].committedLayoutTarget
                        let zoomed = moved ? target : output[slot].zoomedTargetRect
                        let bounds = movedUnscrolled ? FlatNodeProjection.bounds(absolute) : output[slot].staticBounds
                        output[slot].place(target: target, unscrolled: absolute, committed: natural,
                                           zoomed: zoomed, bounds: bounds)
                        if moved { motion[slot].rect = target }
                    }
                    if moved || inheritedClipChanged {
                        if parent == root {
                            output[slot].clipRect = clip
                        } else if clipsChildren[parent - start] {
                            output[slot].clipRect = intersectRects(output[parent].clipRect, output[parent].targetRect)
                        } else {
                            output[slot].clipRect = output[parent].clipRect
                        }
                    }
                    if fadesChanged { output[slot].activeClipFades = fades }
                    if viewportChanged {
                        if scrollMembershipChanged {
                            output[slot].paintTraits = NativePaintTraits(output[slot].el, inScrollViewport: enclosing != nil)
                        }
                        output[slot].enclosingScrollIndex = enclosing
                        output[slot].enclosingVScrollIndex = vertical
                        output[slot].enclosingHScrollIndex = horizontal
                    }
                    byPath[output[slot].path] = slot
                    byId[output[slot].nodeId] = slot
                }
            }
        }
    }
}
