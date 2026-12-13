import Foundation
import RuneMotion

// MARK: - Ancestor Drag Claiming (`crates/rune/src/runtime/input/pointer/claim.rs`, 3d05a2652)
//
// `El.claimsDragAxis(_:)` lets an `onDrag` ancestor take over a primary press that began on a
// descendant once pointer travel crosses the ancestor's `El.dragThreshold` along its axis while
// that axis leads (under a mouse), or when a finger leaves the touch slop along that axis.

/// One undecided claiming ancestor for a single axis (`claim.rs::ClaimAxis`).
internal struct ClaimAxis: Sendable, Equatable {
    var node: NodeId
    var threshold: Float
}

/// Undecided claiming ancestors discovered on the first displaced pointer move of a press
/// (`claim.rs::ClaimCandidates`).
internal struct ClaimCandidates: Sendable, Equatable {
    var horizontal: ClaimAxis? = nil
    var vertical: ClaimAxis? = nil

    var isEmpty: Bool { horizontal == nil && vertical == nil }
}

/// How a held primary press stands against ancestor `El.claimsDragAxis` elements
/// (`claim.rs::DragClaim`).
internal enum DragClaim: Sendable, Equatable {
    /// Not yet evaluated (no displaced move has arrived since press-down).
    case unchecked
    /// Waiting for pointer travel to exceed an undecided claiming ancestor's threshold.
    case pending(ClaimCandidates)
    /// Decided: ineligible, no claiming ancestors, all axes yielded, or an ancestor claimed.
    case settled
}

/// Events fed into `stepClaim` (`claim.rs::ClaimEvent`).
internal enum ClaimEvent: Sendable, Equatable {
    /// First displaced move resolved the innermost eligible claiming ancestors (if any).
    case discover(ClaimCandidates)
    /// Pointer moved `(dx, dy)` points from the press origin.
    case move(dx: Float, dy: Float)
    /// Press ended, cancelled, or became ineligible.
    case settle
}

/// Side effect requested by `stepClaim` (`claim.rs::ClaimEffect`).
internal enum ClaimEffect: Sendable, Equatable {
    /// Transfer the held press to `node`'s `onDrag` along `horizontal`.
    case claim(node: NodeId, horizontal: Bool)
}

/// Pure transition function for ancestor drag claiming (`claim.rs::step_claim`).
internal func stepClaim(_ state: inout DragClaim, _ event: ClaimEvent) -> [ClaimEffect] {
    switch (state, event) {
    case (_, .settle):
        state = .settled
        return []
    case (.unchecked, .discover(let candidates)):
        state = candidates.isEmpty ? .settled : .pending(candidates)
        return []
    case (.pending(var c), .move(let dx, let dy)):
        let ax = abs(dx)
        let ay = abs(dy)
        if let h = c.horizontal {
            if ax > h.threshold && ax > ay {
                state = .settled
                return [.claim(node: h.node, horizontal: true)]
            }
            if ay > h.threshold {
                c.horizontal = nil
            }
        }
        if let v = c.vertical {
            if ay > v.threshold && ay > ax {
                state = .settled
                return [.claim(node: v.node, horizontal: false)]
            }
            if ax > v.threshold {
                c.vertical = nil
            }
        }
        state = c.isEmpty ? .settled : .pending(c)
        return []
    default:
        return []
    }
}

/// Per-press claim bookkeeping (`capture.rs::Held::claim`, plus the press origin `Held::at`).
internal struct DragClaimPress: Sendable, Equatable {
    var claim: DragClaim = .settled
    /// Window point where the primary press went down.
    var origin: Vec2 = Vec2(0, 0)
    /// An ancestor claimed this press: its release clicks nothing.
    var claimed: Bool = false

    mutating func begin(at origin: Vec2) {
        self = DragClaimPress(claim: .unchecked, origin: origin, claimed: false)
    }

    /// A release never starts a new ancestor drag claim (`press.rs::release`). Returns whether an
    /// ancestor claimed the press being released, clearing that mark.
    mutating func release() -> Bool {
        _ = stepClaim(&claim, .settle)
        let was = claimed
        claimed = false
        return was
    }
}

extension El {
    /// Lets this `onDrag` element take over a primary press that began on a descendant once
    /// pointer travel leads along one axis (`true` horizontal, `false` vertical) — for pagers,
    /// carousels and drag-to-dismiss sheets whose children are pressable (`El::claims_drag_axis`).
    ///
    /// Under a mouse the press stays undecided until it travels more than this element's
    /// `dragThreshold` (default `DragItem.defaultThreshold`) along the axis while that axis leads
    /// (claiming the drag) or across the axis first (staying with the pressed descendant for the
    /// rest of the press); releasing before either still clicks the descendant. On claim, the
    /// descendant lets go without firing its press and clears its pressed look while keeping
    /// focus; this element's `onDrag` hears `.down` at the original press point, `.move` with
    /// travel from there, then `.up` (or a cancelled `.up`), and this element's own press does not
    /// run. Mouse drags on a descendant that declares its own axis may
    /// transfer only across that axis. Unconstrained drags, drag sources,
    /// selectable text and text inputs retain their press. The innermost live,
    /// enabled claiming ancestor in the active modal scope wins.
    ///
    /// On touchscreens the decision happens when the finger leaves the touch slop: along the axis
    /// this element claims unless an inner scroll viewport pans along that same axis first; across
    /// the axis the scroll viewport under the finger pans instead.
    public func claimsDragAxis(_ horizontal: Bool) -> Self {
        var copy = self
        copy.ensureCold().claimsDragAxis = horizontal
        return copy
    }

    /// Labeled overload of `claimsDragAxis(_:)`.
    public func claimsDragAxis(horizontal: Bool) -> Self {
        claimsDragAxis(horizontal)
    }
}

extension Runtime {
    /// `gesture.rs::drags_with(i, Primary)`: an `onDrag` element that does not drag out.
    internal func claimDragsWithPrimary(_ i: Int) -> Bool {
        let el = flatNodes[i].el
        let dragsOut = el.handlers.dragOut != nil || el.attachedDragOutItem != nil
        return el.handlers.onDrag != nil && !dragsOut
    }

    private func claimNodeDragsOut(_ i: Int) -> Bool {
        let el = flatNodes[i].el
        return el.handlers.dragOut != nil || el.attachedDragOutItem != nil
    }

    /// Live, allowed ancestor `a` that drags with the primary button and claims an axis.
    private func claimAncestorEligible(_ a: Int) -> Bool {
        !subtreeExiting(a) && hoverAllowed(a) && claimDragsWithPrimary(a)
    }

    private func claimIndex(of id: NodeId) -> Int? {
        flatNodes.firstIndex { $0.nodeId == id }
    }

    /// Evaluates mouse `El.claimsDragAxis` on the held press at window point `pos`. Returns
    /// `true` when a claiming ancestor took over the press and heard its `.down`
    /// (`claim.rs::try_claim_mouse_drag`).
    @discardableResult
    internal func tryClaimMouseDrag(to pos: Vec2, at now: Double) -> Bool {
        if dragClaimPress.claim == .settled { return false }
        let dx = pos.x - dragClaimPress.origin.x
        let dy = pos.y - dragClaimPress.origin.y
        if dx == 0 && dy == 0 { return false }
        if dragClaimPress.claim == .unchecked {
            let candidates = discoverMouseClaimCandidates()
            _ = stepClaim(&dragClaimPress.claim, .discover(candidates))
            if dragClaimPress.claim == .settled { return false }
        }
        let effects = stepClaim(&dragClaimPress.claim, .move(dx: dx, dy: dy))
        var claimed = false
        for case .claim(let node, let horizontal) in effects {
            if let i = claimIndex(of: node) {
                claimed = claimPressDrag(nodeIndex: i, horizontal: horizontal, at: now) || claimed
            }
        }
        return claimed
    }

    /// Validate the current pressed node before discovery and again when an
    /// ancestor crosses its threshold. Layout may have replaced the handler
    /// or its axis while the pointer was moving inside the slop.
    private func mouseClaimTarget() -> (index: Int, onlyAxis: Bool?)? {
        guard let path = pressedPath, modifiedPress == nil, !pressedByTouch,
              pressedButton == .primary, armedDragOut == nil,
              activeDrag?.isTextSelectionDrag != true,
              !selectionState.isDraggingSelection, inputTextDrag == nil,
              let i = nodeByPath[path], !subtreeExiting(i), hoverAllowed(i) else { return nil }
        let n = flatNodes[i]
        guard !claimNodeDragsOut(i), n.el.appDragSource == nil,
              !n.el.isSelectable, textboxInput(i) == nil else { return nil }
        if activeDrag != nil || n.el.handlers.onDrag != nil {
            guard let childAxis = n.el._cold?.claimsDragAxis else { return nil }
            return (i, !childAxis)
        }
        return (i, nil)
    }

    private func discoverMouseClaimCandidates() -> ClaimCandidates {
        guard let target = mouseClaimTarget() else { return ClaimCandidates() }
        let n = flatNodes[target.index]
        var candidates = ClaimCandidates()
        var p = n.parentIndex
        while let a = p {
            if claimAncestorEligible(a), let axis = flatNodes[a].el._cold?.claimsDragAxis,
               target.onlyAxis == nil || target.onlyAxis == axis {
                let threshold = flatNodes[a].el.handlers.dragThreshold ?? DragItem.defaultThreshold
                let slot = ClaimAxis(node: flatNodes[a].nodeId, threshold: threshold)
                if axis {
                    if candidates.horizontal == nil { candidates.horizontal = slot }
                } else if candidates.vertical == nil {
                    candidates.vertical = slot
                }
                if target.onlyAxis != nil || (candidates.horizontal != nil && candidates.vertical != nil) { break }
            }
            p = flatNodes[a].parentIndex
        }
        return candidates
    }

    /// Resolves the innermost live, allowed `El.claimsDragAxis` ancestor for `horizontal` when a
    /// finger leaves the touch slop, yielding to `sameAxisScroll` when that scroll viewport sits
    /// strictly inside the claiming ancestor (`claim.rs::touch_drag_claim`).
    internal func touchDragClaim(horizontal: Bool, sameAxisScroll: NodeId?) -> Int? {
        guard let path = pressedPath, pressedButton == .primary, modifiedPress == nil,
              armedDragOut == nil,
              let i = nodeByPath[path] else { return nil }
        let n = flatNodes[i]
        guard !claimNodeDragsOut(i) else { return nil }
        let yieldsAxis = pressDragAxis() == !horizontal
        if !yieldsAxis && (n.el.handlers.onDrag != nil || n.el.appDragSource != nil || activeDrag?.isTextSelectionDrag == false) {
            return nil
        }
        return claimingTouchAncestor(i, horizontal: horizontal, sameAxisScroll: sameAxisScroll)
    }

    /// A caught pan did not press the descendant. Resolve the original
    /// chain again when a perpendicular swipe leaves the touch slop.
    func touchDragClaim(at origin: Vec2, horizontal: Bool, sameAxisScroll: NodeId?) -> Int? {
        guard let i = primaryTargetPath(at: origin).flatMap({ nodeByPath[$0] }) ??
            hitTest(at: origin, predicate: { self.admitsNodeHit($0) })?.node.index,
            !claimNodeDragsOut(i), flatNodes[i].el.handlers.onDrag == nil,
            flatNodes[i].el.appDragSource == nil else { return nil }
        return claimingTouchAncestor(i, horizontal: horizontal, sameAxisScroll: sameAxisScroll)
    }

    private func claimingTouchAncestor(_ i: Int, horizontal: Bool, sameAxisScroll: NodeId?) -> Int? {
        var p = flatNodes[i].parentIndex
        while let a = p {
            if claimAncestorEligible(a), flatNodes[a].el._cold?.claimsDragAxis == horizontal {
                let innerScrollWins = sameAxisScroll.flatMap { claimIndex(of: $0) }.map { si in
                    si != a && claimNodeHolds(a, si)
                } ?? false
                return innerScrollWins ? nil : a
            }
            p = flatNodes[a].parentIndex
        }
        return nil
    }

    /// `hit.rs::node_holds`: `target` is `i` or one of its descendants.
    private func claimNodeHolds(_ i: Int, _ target: Int) -> Bool {
        var cur: Int? = target
        while let c = cur {
            if c == i { return true }
            cur = flatNodes[c].parentIndex
        }
        return false
    }

    /// Transfers the held primary press from its pressed descendant to the claiming ancestor at
    /// `nodeIndex`: drops the descendant's press without firing its press or changing focus, clears
    /// its pressed look, and delivers `.down` at the original press origin
    /// (`claim.rs::claim_press_drag`).
    @discardableResult
    internal func claimPressDrag(nodeIndex ai: Int, horizontal: Bool, at now: Double,
                                 caught finger: Slice2RuntimeState.TouchFinger? = nil) -> Bool {
        guard flatNodes.indices.contains(ai),
              claimAncestorEligible(ai),
              flatNodes[ai].el._cold?.claimsDragAxis == horizontal,
              pressedPath != nil || finger != nil,
              flatNodes[ai].el.handlers.onDrag != nil else {
            return false
        }
        if finger == nil && !pressedByTouch {
            guard let target = mouseClaimTarget(),
                  target.onlyAxis == nil || target.onlyAxis == horizontal,
                  target.index != ai, claimNodeHolds(ai, target.index) else { return false }
        }
        if let finger, pressedPath == nil {
            dragClaimPress.begin(at: finger.origin)
            dragPressBegan = (finger.downTime, inputClock(at: nowClock()), finger.downMods)
            primaryPointerHeld = true
        }
        let node = flatNodes[ai]
        let at = dragClaimPress.origin
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let sc = presentedScales[node.path] ?? Vec2(1, 1)
        let safeSc = Vec2(abs(sc.x) > 1e-6 ? sc.x : 1.0, abs(sc.y) > 1e-6 ? sc.y : 1.0)
        let local = Vec2((at.x - rect.x) / safeSc.x, (at.y - rect.y) / safeSc.y)
        let elemSize = Vec2(node.targetRect.width, node.targetRect.height)
        let mods = slice2State.currentMods
        if appDragState.isPending { cancelAppDragWith(escaped: false) }
        if let drag = activeDrag, !drag.isTextSelectionDrag, let callbacks = drag.callbacks {
            // Send a single cancelled release without clearing the held press.
            dragEdge.stop()
            activeDrag = nil
            let point = pressedByTouch ? drag.lastWindow : pointerPosition
            var local: Vec2?
            if !pressedByTouch, let hit = hitGeometryByPath[drag.path] {
                let p = hit.turn?.unturnPoint(point) ?? point
                let scale = presentedScales[drag.path] ?? drag.startScale
                local = Vec2((p.x - hit.rect.x) / (abs(scale.x) > 1e-6 ? scale.x : 1),
                             (p.y - hit.rect.y) / (abs(scale.y) > 1e-6 ? scale.y : 1))
            }
            sendHeldDrag(drag, callbacks, phase: .up, window: point, mods: drag.mods,
                         at: now, cancelled: true, escaped: false, syntheticLocal: local)
        }
        // The descendant lets go: no press, no double press, no link, no drag-out, no repeat.
        holdPress(path: node.path, key: node.key, button: .primary, touch: finger != nil || pressedByTouch)
        inputMachines.pressedClickSlop = nil
        pressedLink = nil
        armedDragOut = nil
        inputMachines.currentDoubleClickPair = nil
        endKitPressRepeat()
        let history = DragSampleHistory(time: dragPressBegan.time, now: dragPressBegan.clock, touch: pressedByTouch, pressMods: dragPressBegan.mods)
        activeDrag = DragSession(
            path: node.path,
            key: node.key,
            startWindow: at,
            lastWindow: at,
            startLocal: local,
            startElementOrigin: Vec2(rect.x, rect.y),
            startScale: safeSc,
            elementSize: elemSize,
            clicks: 1,
            button: .primary,
            mods: mods,
            isTextSelectionDrag: false,
            movedBeyondSlop: true,
            stateSnapshotBeforeDrag: state,
            telemetry: currentPointerTelemetry,
            history: history,
            callbacks: HeldDragCallbacks(node)
        )
        dragClaimPress.claim = .settled
        dragClaimPress.claimed = true
        syncPressScale(at: cxSettings.scaledTime(at: now), cut: false)
        logInputEvent("claim drag \(node.path)")
        var tx = makePressTx(at: now, button: .primary, source: node.index)
        var down = Drag(
            window: at, local: local, delta: .zero, startLocal: local, size: elemSize,
            clicks: 1, mods: mods, phase: .down, screen: screenPixels(at: at),
            direction: node.flow == .rtl ? .rtl : .ltr
        ).withTelemetry(currentPointerTelemetry)
        history.prepare(&down, eventTime: dragPressBegan.time, now: dragPressBegan.clock)
        invokeInputHandler(&tx, element: node.path) { state, tx in node.el.handlers.invokeDrag(&state, &down, &tx) }
        history.store(down)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
        dirtyCommit(at: now, why: CommitWhy.input, inputChange: false)
        return true
    }
}
