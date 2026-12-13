import Foundation
import RuneMotion

// MARK: - Hover hold under moving layout (`crates/rune/src/runtime/input/hover.rs`)

/// Hover under a pointer that hasn't moved while layout carries content under it: a row
/// expanding and the rows below sliding, a growth stack, a flight, a glide the app asked for.
/// As on macOS, where tracking areas enter and exit as the mouse moves and re-sync once layout
/// settles, hover doesn't light each row that passes: it waits for the motion to settle or the
/// pointer to move. What leaves the tree or turns inert lets go at once, and presses are never
/// held (`hover.rs::HoverHold`).
internal struct HoverHold: Sendable, Equatable {
    /// `hover.rs::Hold`.
    internal enum Hold: Sendable, Equatable {
        /// Hover follows the pointer, and moving layout may hold it.
        case free
        /// The last pass held hover: moving layout carried an element whose hover would change.
        case held
        /// The pointer moved, pressed or a hand scrolled while layout moved: hover follows the
        /// pointer until the motion settles.
        case released
        /// A previous frame released hover. A new coast sample can hold it again.
        case previousRelease
    }

    internal private(set) var hold: Hold = .free
    /// Nodes with non-rest hover, group-lit, or press tracks (`hover.rs::HoverHold::active_tracks`, `64e388254`).
    internal var activeTracks: [NodeId] = []
    /// Set whenever a press capture is held (`capture.rs::PointerState::hold_press`, `64e388254`).
    internal var hoverDirty: Bool = false

    internal init() {}

    /// True when no node holds a non-rest hover, group-lit, or press track (`PointerState::active_tracks_empty`).
    internal var activeTracksEmpty: Bool { activeTracks.isEmpty }

    /// Records `id` as holding a non-rest interaction track without duplicating entries.
    internal mutating func trackActive(_ id: NodeId) {
        if !activeTracks.contains(id) {
            activeTracks.append(id)
        }
    }

    /// The last pass held hover.
    internal var held: Bool { hold == .held }

    /// Hover follows the pointer until layout settles.
    internal var released: Bool { hold == .released || hold == .previousRelease }

    internal var releasedBeforeFrame: Bool { hold == .previousRelease }

    internal mutating func finishFrame() {
        if hold == .released { hold = .previousRelease }
    }

    /// Notes whether this pass held hover. Released, nothing holds it.
    internal mutating func setHeld(_ held: Bool) {
        if !released { hold = held ? .held : .free }
    }

    /// The hand moved: with layout `moving`, hover follows the pointer until it settles.
    internal mutating func release(moving: Bool) {
        hold = (released || moving) ? .released : .free
    }

    /// Layout settled: a released hold may hold again.
    internal mutating func settled() {
        if released { hold = .free }
    }

    /// Resets hold state to `.free` while preserving `activeTracks` for retention/pruning.
    internal mutating func resetHold() {
        hold = .free
    }
}

extension Runtime {
    // MARK: Scroll carries & nudges (`hover.rs::scroll_carries`, `offset.rs::step_nudges`)

    /// A glide, a wheel's ease, an instant scroll or stick-bottom slack carries content under a
    /// still pointer (`hover.rs::scroll_carries`: `s.mode.wheel().is_some()` / `XMotion::Wheel`).
    internal func scrollCarries(path: String, at now: Double) -> Bool {
        scrollGlidingPaths.contains(path)
            || handScrollCarries(path: path, at: now)
            || scrollNudges[path]?.holdAt(now: now) == true
            || slice2State.scrollSlacks[path]?.moving == true
    }

    internal func anyScrollCarries(at now: Double) -> Bool {
        if case .coasting(let id, _)? = slice2State.touchScroll,
           let i = nodeIndexById[id], handScrollCarries(path: flatNodes[i].path, at: now) { return true }
        return !scrollGlidingPaths.isEmpty || hasActiveWheelGlides || isHoverHeldByNudge(at: now)
            || inputMachines.wheelLock.phasedCarrying(at: now)
            || scrollHands.values.contains { $0.holdAt(now: now) }
            || slice2State.scrollSlacks.values.contains(where: \.moving)
    }

    internal var tracksHandScrollHover: Bool {
        !pointerHasLeft && pointerPosition.x > -9000 && pointerPosition.y > -9000 && !isTouchInput && currentPointerTelemetry.kind != .touch &&
            !buttonHoldsPointer() && activeDrag == nil && !selectionState.isDraggingSelection
    }

    internal func handScrollCarries(path: String, at now: Double) -> Bool {
        scrollHands[path]?.holdAt(now: now) == true || wheelCurvesY[path] != nil || wheelCurvesX[path] != nil
            || inputMachines.wheelLock.phasedCarries(viewport: path, at: now)
            || abs(slice2State.scrollModes[path]?.coast() ?? 0) > 1
            || abs(slice2State.scrollHorizontalVelocities[path] ?? 0) > 1
    }

    internal func handCarries(_ index: Int) -> Bool {
        var parent = flatNodes[index].parentIndex
        while let i = parent, flatNodes.indices.contains(i) {
            if handScrollCarries(path: flatNodes[i].path, at: currentTime) { return true }
            parent = flatNodes[i].parentIndex
        }
        return false
    }

    private func pointerUnderScrollViewport(_ path: String) -> Bool {
        guard !pointerHasLeft, let viewport = nodeByPath[path], hoverAllowed(viewport),
              !subtreeExiting(viewport) else { return false }
        var node = hoverScrollStartIndex(at: pointerPosition)
        while let current = node, flatNodes.indices.contains(current) {
            if current == viewport { return true }
            let info = flatNodes[current]
            if info.el.anchor != nil { break }
            node = info.parentIndex
        }
        return false
    }

    internal func armHandScroll(path: String, at now: Double) {
        armHandScroll(path: path, at: now, fromFrame: false)
    }

    internal func armHandScroll(path: String, at now: Double, fromFrame: Bool) {
        guard tracksHandScrollHover && now.isFinite else { return }
        scrollHands[path, default: ScrollNudge()].armFor(now, hold: ScrollNudge.handHold)
        updateScrollHoldWake()
        // A fresh wheel event can re-arm immediately. Coast samples in the
        // release frame must first let the pointer move reveal its target.
        guard fromFrame ? hoverHold.releasedBeforeFrame : hoverHold.released,
              pointerUnderScrollViewport(path) else { return }
        hoverHold.settled()
        hoverHold.hoverDirty = true
    }

    /// These holds slide on each wheel sample. A separate deadline keeps
    /// active loops and caret wakes intact instead of accumulating stale timers.
    internal func updateScrollHoldWake(at now: Double? = nil) {
        guard liveVisible && cxSettings.viewTimeScale > 0 else { scrollHoldWake = nil; return }
        let a = scrollNudges.values.lazy.compactMap { $0.due() }.min()
        let b = scrollHands.values.lazy.compactMap { $0.due() }.min()
        var due = a.flatMap { x in b.map { min(x, $0) } } ?? a ?? b
        // Slow fingers can pause past the ordinary hand deadline, then
        // lift before the OS starts momentum. Keep that gap observable.
        if hoverHold.held && tracksHandScrollHover,
           let phased = inputMachines.wheelLock.phasedHoverHoldDue(at: now ?? currentTime) {
            due = min(due ?? phased, phased)
        }
        if let chrome = earliestChromeHoldWake(at: now ?? currentTime) {
            due = min(due ?? chrome, chrome)
        }
        scrollHoldWake = due
        if scrollHoldWake != nil { cyclePaint.otherDeadline() }
    }

    /// An app's instant scroll moved viewport `path` at `now` (`offset.rs::apply_jumps`): hover
    /// holds for `ScrollNudge.nudgeHold`, and the wake for its due time is the frame that ends it.
    internal func armScrollNudge(path: String, at now: Double) {
        var nudge = scrollNudges[path] ?? ScrollNudge()
        // The arm's due is taken back from the state each frame (`stepScrollNudges`), so a later
        // arm in the same frame wins and nothing here has to keep it.
        _ = nudge.arm(now: now)
        scrollNudges[path] = nudge
        updateScrollHoldWake()
    }

    /// Steps the holds an app's instant scrolls armed, and returns the earliest due one still
    /// pending: the frame that carries it resolves hover at the pointer (`offset.rs::step_nudges`).
    @discardableResult
    internal func stepScrollNudges(at now: Double) -> Double? {
        guard !scrollNudges.isEmpty || !scrollHands.isEmpty || hoverHold.held else {
            scrollHoldWake = liveVisible && cxSettings.viewTimeScale > 0 ? earliestChromeHoldWake(at: now) : nil
            return scrollHoldWake
        }
        func advance(_ holds: inout [String: ScrollNudge]) {
            for path in Array(holds.keys) {
                holds[path]?.tick(now: now)
                if holds[path]?.due() == nil || nodeByPath[path] == nil { holds.removeValue(forKey: path) }
            }
        }
        advance(&scrollNudges)
        advance(&scrollHands)
        updateScrollHoldWake(at: now)
        return scrollHoldWake
    }

    /// The earliest pending nudge due time after `now`, for the frame's end to wake for.
    internal func scrollNudgeWakeDeadline(after now: Double) -> Double? {
        guard let due = scrollHoldWake, due > now else { return nil }
        return due
    }

    // MARK: Held hover (`hover.rs::held_hover`)

    /// While moving layout holds hover, the hovered element, as the cursor and tooltips see it:
    /// what the pointer was over, not what slid under it. `nil` when nothing holds hover; `.some(nil)`
    /// when hover is held but the held element left the tree or turned inert.
    internal func heldHover() -> Int?? {
        guard hoverHold.held, !buttonHoldsPointer() else { return nil }
        return .some(hoveredPath.flatMap { hoverLive($0) })
    }

    /// A button holds the pointer: a primary press, a secondary capture, or a middle/secondary
    /// button's press tint, exactly upstream's `pointer.rs::pointer_captured` (the Swift
    /// `Runtime.pointerCaptured` property also counts drags and drag-outs for hosts).
    internal func buttonHoldsPointer() -> Bool {
        pressedPath != nil || longPress.active != nil || inputMachines.secondaryCapture.isHeld || pressedTint != nil
    }

    // MARK: Hover tracks (`hover.rs::hover_flip`, `paint/tracks.rs::ready_from_rest`)

    /// Readies node `nid`'s hover track, which reads 0 without a track, to move to `to`: false
    /// when it has no track and `to` is the rest value, so there's nothing to do; otherwise it
    /// has a track, made at rest if it had none (`paint/tracks.rs::ready_from_rest`).
    internal func readyHoverFromRest(_ nid: NodeId, to: Float) -> Bool {
        let trackId = Self.hoverTrackId(nid)
        if liveStore.has(trackId, Self.hoverProp) { return true }
        if to == 0.0 { return false }
        liveStore.snap(trackId, Self.hoverProp, to: 0.0)
        return true
    }

    /// What every hover flip of one pass reads (`hover.rs::update_interaction` /
    /// `decide_hold`): the captured press, the innermost `hoverAlone` element under the pointer,
    /// and the `hoverGroupShared` keys the pointer or keyboard focus is in.
    internal struct HoverFlipContext {
        let captured: String?
        let top: String?
        let alone: Int?
        let alonePath: String?
        let shared: Set<String>
    }

    /// `focus.rs::allowed`: not inert and not behind a modal.
    internal func hoverAllowed(_ i: Int) -> Bool {
        flatNodes.withUnsafeBufferPointer { hoverAllowed($0[i]) }
    }

    internal func hoverAllowed(_ n: borrowing FlatNode) -> Bool {
        if n.effectiveInert { return false }
        if activeModalPath != nil && !modalMemberPaths.contains(n.path) { return false }
        return true
    }

    /// `hit.rs::node_contains`: node `i`'s drawn rect, inside its clip, holds the pointer. Purely
    /// geometric: an element drawn over it doesn't stop it containing the pointer.
    internal func hoverNodeContains(_ node: borrowing FlatNode) -> Bool {
        !isTouchInput && GroupHoverContext.isPtrInside(
            node,
            ptrPos: pointerPosition,
            topmostPtrPath: nil,
            hitGeometryByPath: hitGeometryByPath,
            presentedRectByPath: presentedRectByPath,
            presentedRectById: [:]
        )
    }

    internal func hoverIsExiting(_ i: Int) -> Bool {
        subtreeExiting(i)
    }

    /// Keyboard focus shows on node `i` or inside it (CSS `:has(:focus-visible)`): a hover group
    /// lights for it as for the pointer (`hover.rs::keyboard_within`).
    internal func hoverKeyboardWithin(_ node: borrowing FlatNode) -> Bool {
        focusVisible && isFocusWithin(node.path)
    }

    /// Ancestors of the top hit count as hovered. A lower sibling behind
    /// an explicit hit surface does not, even when both boxes contain the pointer.
    func pointerHovers(_ node: borrowing FlatNode, top: String?) -> Bool {
        guard !isTouchInput, !pointerHasLeft else { return false }
        if let top {
            if Self.hoverHolds(outer: node.path, inner: top) { return true }
            if !Self.hoverHolds(outer: top, inner: node.path) { return false }
        }
        return hoverNodeContains(node)
    }

    private func hoverTopPath() -> String? {
        guard !isTouchInput, !pointerHasLeft, pointerPosition.x > -9000, pointerPosition.y > -9000 else { return nil }
        return topHoverHit(at: pointerPosition)?.node.path
    }

    /// The innermost `hoverAlone` element shadows its ancestors even without a paint track.
    internal func hoveredAlone() -> Int? {
        hoveredAlone(top: hoverTopPath(), captured: hoverCapturedPath)
    }

    private func hoveredAlone(top: String?, captured: String?) -> Int? {
        guard !isTouchInput, !pointerHasLeft, pointerPosition.x > -9000, pointerPosition.y > -9000 else { return nil }
        var best: Int? = nil
        flatNodes.withUnsafeBufferPointer { nodes in
            for i in layoutObservers.hoverGroups where nodes[i].el.isHoverAlone {
                guard !hoverIsExiting(i), hoverAllowed(nodes[i]), pointerHovers(nodes[i], top: top) else { continue }
                if let captured, activeHoverAlone != nodes[i].nodeId,
                   !Self.hoverHolds(outer: nodes[i].path, inner: captured) { continue }
                // `max_by_key(path.len())`: of equally deep matches, the last wins.
                if best.map({ nodes[i].path.count >= nodes[$0].path.count }) ?? true { best = i }
            }
        }
        return best
    }

    /// A stale row or malformed parent cannot escape its mounted tree.
    internal func ancestorHasHoverShare(_ index: Int, key: String) -> Bool {
        var current: Int? = index
        while let i = current, flatNodes.indices.contains(i) {
            if flatNodes[i].el.hoverGroupShare == key { return true }
            current = flatNodes[i].ancestorIndex
        }
        return false
    }

    /// A captured press authorizes its own group, a lit member under its
    /// ancestor, or a text selection anchored inside the same shared group.
    internal func captureAllowsSharedMember(
        _ node: borrowing FlatNode, key: String, captured: String?, selectionAnchor: Int?
    ) -> Bool {
        guard let captured else { return true }
        if Self.hoverHolds(outer: node.path, inner: captured) { return true }
        if Self.hoverHolds(outer: captured, inner: node.path), hoverTarget(node.nodeId) > 0 { return true }
        if let selectionAnchor { return ancestorHasHoverShare(selectionAnchor, key: key) }
        return false
    }

    internal func hoverSelectionAnchor(captured: String?) -> Int? {
        guard captured != nil, selectionState.isDraggingSelection,
              let selection = selectionState.coordinator.phase.selection else { return nil }
        return nodeByPath[selection.path]
    }

    /// The `hoverGroupShared` keys of the elements under the pointer or holding keyboard focus
    /// (`hover.rs::shared_hovered`).
    private func sharedHovered(top: String?, captured: String?) -> Set<String> {
        var keys: Set<String> = []
        let anchor = hoverSelectionAnchor(captured: captured)
        flatNodes.withUnsafeBufferPointer { nodes in
            for i in layoutObservers.hoverGroups {
                guard let key = nodes[i].el.hoverGroupShare else { continue }
                let pointer = pointerHovers(nodes[i], top: top)
                    && captureAllowsSharedMember(nodes[i], key: key, captured: captured, selectionAnchor: anchor)
                let keyboard = nodes[i].el._cold?.hoverGroupPointer != true && hoverKeyboardWithin(nodes[i])
                    && (captured.map { Self.hoverHolds(outer: nodes[i].path, inner: $0) } ?? true)
                if !hoverIsExiting(i) && hoverAllowed(nodes[i]) && (pointer || keyboard) {
                    keys.insert(key)
                }
            }
        }
        return keys
    }

    internal func hoverFlipContext() -> HoverFlipContext {
        let needsTop = !layoutObservers.hoverTracks.isEmpty || !layoutObservers.hoverGroups.isEmpty
            || !layoutObservers.groupMotions.isEmpty || !layoutObservers.interactionScales.isEmpty
        let top = needsTop ? hoverTopPath() : nil
        let captured = hoverCapturedPath
        let alone = hoveredAlone(top: top, captured: captured)
        let alonePath = alone.map { flatNodes[$0].path }
        return HoverFlipContext(captured: captured, top: top, alone: alone, alonePath: alonePath,
                                shared: sharedHovered(top: top, captured: captured))
    }

    /// Whether node `i`'s hover track goes on (`hover.rs::hover_flip`'s `on`): every hover element
    /// whose drawn rect holds the pointer lights, a shared group the pointer is over, or a group
    /// keyboard focus is in; a held press keeps its own element lit while it's inside. The
    /// innermost `hoverAlone` element under the pointer shadows the elements around it, and a
    /// captured press preserves authorized shared peers and lit descendants.
    internal func hoverFlip(_ n: borrowing FlatNode, at i: Int, _ ctx: HoverFlipContext) -> (on: Bool, allowed: Bool) {
        let share = n.el.hoverGroupShare
        let isGroup = n.el.isHoverGroup || share != nil
        let pointerInside = pointerHovers(n, top: ctx.top)
        let shared = share.map { ctx.shared.contains($0) } ?? false
        let inside = pointerInside || shared
            || (isGroup && n.el._cold?.hoverGroupPointer != true && hoverKeyboardWithin(n))
        let captureInside = inputMachines.secondaryCapture.isHeld ? inside : pressedPointerInside
        let held = ctx.captured == n.path && captureInside
        let allowed = hoverAllowed(n)
        let shadowed = ctx.alone != i && (ctx.alonePath.map { Self.hoverHolds(outer: n.path, inner: $0) } ?? false)
        if !shared, let cap = ctx.captured, !Self.hoverHolds(outer: n.path, inner: cap) {
            guard pointerInside, Self.hoverHolds(outer: cap, inner: n.path),
                  hoverTarget(n.nodeId) > 0 else { return (false, allowed) }
        }
        return (allowed && (inside || held) && !shadowed, allowed)
    }

    /// `hover.rs::holds`: `inner` is `outer` or inside it.
    internal static func hoverHolds(outer: String, inner: String) -> Bool {
        inner == outer || inner.hasPrefix(outer + "/")
    }

    /// The hover target node `nid`'s track holds, 0 without one (`store.target(id, P_HOVER).unwrap_or(0.0)`).
    internal func hoverTarget(_ nid: NodeId) -> Float {
        liveStore.target(Self.hoverTrackId(nid), Self.hoverProp) ?? 0.0
    }

    /// The hover curves node `n` goes by: its own `hoverMotion`, else the nearest
    /// `hoverMotionWithin` above it or its anchor's (`Node::hover_motion`).
    internal func hoverMotion(of n: FlatNode) -> (enter: Anim<Float>, exit: Anim<Float>)? {
        hoverCurvesById[n.nodeId]
    }
}

extension Runtime {
    /// Match the end of a screen-space flight to the destination's current paint
    /// transform. Applying the whole destination transform at takeoff would move
    /// the source, especially when the pointer starts a hover scale mid-flight.
    func matchedFlightPose(
        _ node: borrowing FlatNode, current: MotionRect, shift: Vec2,
        inherited: PresentedTransform, ownScale: Vec2, origin: Vec2
    ) -> (drawn: MotionRect, landing: MotionRect)? {
        let id = node.nodeId
        guard activeFlightIds.contains(id), node.el.flightId != nil,
              let pathEnd = scene.pathEnd(id) else { return nil }
        let end = pathEnd.offsetBy(scene.get(id, Props.OFFSET) ?? .zero)
        var rest = end.offsetBy(shift)
        let pivot = Vec2(rest.x + origin.x * rest.width, rest.y + origin.y * rest.height)
        node.el.applyLiveSizeFractions(&rest, store: liveStore, path: node.path)

        var anchor = inherited.anchor
        var destination = inherited.anchorTo
        let parent = inherited.scale
        if abs(ownScale.x - 1) > 1e-5 || abs(ownScale.y - 1) > 1e-5 {
            destination.x += (pivot.x - anchor.x) * parent.x
            destination.y += (pivot.y - anchor.y) * parent.y
            anchor = pivot
        }
        let sx = parent.x * ownScale.x
        let sy = parent.y * ownScale.y
        if abs(sx - 1) > 1e-5 || abs(sy - 1) > 1e-5 || anchor != destination {
            rest = MotionRect(
                left: destination.x + (rest.left - anchor.x) * sx,
                top: destination.y + (rest.top - anchor.y) * sy,
                right: destination.x + (rest.right - anchor.x) * sx,
                bottom: destination.y + (rest.bottom - anchor.y) * sy
            )
        }
        if rest == end { return (current, rest) }
        let progress = scene.get(id, Props.TRAVEL) ?? Vec2(1, 1)
        let drawn = MotionRect(
            left: current.left + (rest.left - end.left) * progress.x,
            top: current.top + (rest.top - end.top) * progress.y,
            right: current.right + (rest.right - end.right) * progress.x,
            bottom: current.bottom + (rest.bottom - end.bottom) * progress.y
        )
        return (drawn, rest)
    }

    /// A match must cover the pointer both now and at its painted destination.
    /// Checking just one of those boxes would light a passing or incoming tile.
    func fliesToPointer(_ node: borrowing FlatNode) -> Bool {
        guard !pointerHasLeft, activeFlightIds.contains(node.nodeId), let key = node.el.flightId,
              let match = seenMatchedByFlightId[key], match.id == node.nodeId,
              let rest = match.landing else { return false }
        return halfOpenContains(match.rect, pointerPosition) && halfOpenContains(rest, pointerPosition)
    }

    /// On an untransformed parent, only edges that the child rides can
    /// translate it. For example a growing bottom edge leaves a top row still.
    func frameCarries(_ node: borrowing FlatNode, child: Int?) -> Bool {
        let id = node.nodeId
        guard scene.store.isAnimating(id, Props.FRAME) else { return false }
        guard let child else { return true }
        let scale = node.el.authoredScale
        if abs(scale.x - 1) > 1e-5 || abs(scale.y - 1) > 1e-5 ||
            abs(interactionScale(node.el, id: id) - 1) > 1e-5 || node.el._cold?.affine != nil {
            return true
        }
        let pose = scene.presented(id)
        if let pose, abs(pose.scale.x - 1) > 1e-5 || abs(pose.scale.y - 1) > 1e-5 || pose.rotate != 0 {
            return true
        }
        if node.el.hasTransform3D || presentedRotateX(node.el, path: node.path, presented: pose) != 0
            || presentedRotateY(node.el, path: node.path, presented: pose) != 0 { return true }
        let column = flatNodes[child].el.isRideTrailing ? 2 : 0
        let ride = scene.rideVertical(flatNodes[child].nodeId)
        return scene.store.isLaneAnimating(id, Props.FRAME, lane: column)
            || (ride < 1 && scene.store.isLaneAnimating(id, Props.FRAME, lane: 1))
            || (ride > 0 && scene.store.isLaneAnimating(id, Props.FRAME, lane: 3))
    }
}
