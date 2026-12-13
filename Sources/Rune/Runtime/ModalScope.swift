import Foundation

// Host-scoped modal isolation (`El.modalScope`), ported from upstream e8ce021c5 (#3176):
// `runtime/input/focus/mod.rs` (`ActiveModal`, `ModalScope::build`, `resolve_modal_host`,
// `build_own_mask`, `build_host_mask`), `focus/query.rs` (layer queries, `escape_modal`,
// `modal_tab_scope`), `hit.rs` (`modal_blocking_point`, `point_in_modal_layer`, `point_in_host`)
// and `modal_focus.rs` (per-layer focus on open / rescue), plus c2cf59210 (a modal returning
// focus to nothing drops the focus hand-off).
//
// Swift keeps the whole-window modal in `activeModalPath` / `modalMemberPaths` (Rust's
// `window_modal` / `has_window_modal`) and records host-scoped layers here. Host-scoped
// isolation marks the host's nodes `effectiveInert`, so every consumer that already honours
// inertness (hit testing, hover, Tab order, key layers, selection) isolates the host while
// controls outside it stay live.

/// One active host-scoped modal layer (`focus/mod.rs::ActiveModal` with `host: Some`). Swift
/// resolves nodes by path across commits, so the masks are path sets.
internal struct ModalScopeLayer: Sendable, Equatable {
    /// The modal element's path.
    var modalPath: String
    /// The resolved host container's path.
    var hostPath: String
    /// The modal's own live surface: itself, its descendants, transitively anchored popovers,
    /// and the window's caption controls (`ActiveModal::own`).
    var ownPaths: Set<String>
    /// The host nodes this layer isolates: the host, its descendants outside `ownPaths`, and
    /// popovers anchored inside the host (`ActiveModal::host_nodes`).
    var hostPaths: Set<String>
}

/// Host-scoped modal layers in effect after the last commit, ordered outermost host first
/// (`ModalScope::layers` minus the whole-window layer, which stays in `activeModalPath`).
internal struct ModalScopeState: Sendable {
    var layers: [ModalScopeLayer] = []
    /// Modal paths of the layers the last focus reconcile saw (`ModalFocus::holds`).
    var reconciledModalPaths: Set<String> = []
    /// Set while `scopedModalBlockingPoint` probes the unblocked hit beneath a point.
    var suspendHitBlocking = false

    var isEmpty: Bool { layers.isEmpty }
}

/// Which mounted modals isolate the whole window and which a resolved host (`ModalScope::build`).
internal struct ModalScopePlan: Sendable {
    /// The topmost modal with no resolved host (`window_modal`): the existing whole-window modal.
    var windowIndex: Int? = nil
    /// Every modal whose `El.modalScope` resolved, in tree order, with its host index.
    var scoped: [ScopedModal] = []
    /// Indices of the scoped modals in `scoped`.
    var scopedIndices: Set<Int> = []

    struct ScopedModal: Sendable, Equatable {
        var modal: Int
        var host: Int
    }
}

/// Upper bound on followed anchor hops (`runtime/anchor.rs::MAX_ANCHOR_CHAIN`).
private let modalScopeMaxAnchorChain = 32

extension Runtime {
    // MARK: - Build (`focus/mod.rs`)

    /// Whether `candidate` is `root` or one of its descendants (`node_in_subtree`).
    private static func modalScopeInSubtree(_ nodes: [FlatNode], _ candidate: Int, root: Int) -> Bool {
        var cur: Int? = candidate
        var remaining = nodes.count
        while let c = cur, nodes.indices.contains(c), remaining > 0 {
            remaining -= 1
            if c == root { return true }
            cur = nodes[c].ancestorIndex
        }
        return false
    }

    /// Whether node `n` matches a modal scope selector `key`: its key, its path, or a keyed
    /// suffix such as `pane/body` (`matches_scope_key`, via `Node::named` / `flight::selects`).
    private static func modalScopeMatches(_ n: borrowing FlatNode, _ key: String) -> Bool {
        n.path == key || selectsElementSelector(key, path: n.path, key: n.key)
    }

    /// Find the nearest portal's logical owner outside this subtree.
    private static func modalPortalOwner(_ nodes: [FlatNode], _ root: Int) -> Int? {
        var cursor: Int? = root
        while let i = cursor {
            if let path = nodes[i].el.portalMeta?.ownerPath {
                return nodes.indices.first {
                    nodes[$0].path == path && !modalScopeInSubtree(nodes, $0, root: root)
                }
            }
            cursor = nodes[i].ancestorIndex
        }
        return nil
    }

    private static func modalAnchor(_ nodes: [FlatNode], _ root: Int) -> Int? {
        guard let key = nodes[root].el.anchor?.key else { return nil }
        return nodes.indices.first {
            matchesAuthoredKey(nodes[$0].key, key) && !modalScopeInSubtree(nodes, $0, root: root)
        }
    }

    private static func modalLogicallyInside(_ nodes: [FlatNode], _ candidate: Int, _ outer: Int) -> Bool {
        var cursor = candidate
        for _ in 0..<modalScopeMaxAnchorChain {
            if modalScopeInSubtree(nodes, cursor, root: outer) { return true }
            guard let next = modalPortalOwner(nodes, cursor) ?? modalAnchor(nodes, cursor) else { return false }
            cursor = next
        }
        return false
    }

    /// Resolves `El.modalScope(key)` for modal `modal` to a live container outside the modal's
    /// subtree: nearest enclosing ancestor of the modal first, then the nearest enclosing ancestor
    /// along its anchor chain, then the first match in tree order (`resolve_modal_host`).
    internal static func resolveModalScopeHost(_ nodes: [FlatNode], modal: Int, key: String) -> Int? {
        guard !key.isEmpty, nodes.indices.contains(modal) else { return nil }
        func ok(_ j: Int) -> Bool {
            !nodes[j].isHidden && j != modal && !modalScopeInSubtree(nodes, j, root: modal) && modalScopeMatches(nodes[j], key)
        }
        var anc = nodes[modal].ancestorIndex
        while let a = anc {
            if ok(a) { return a }
            anc = nodes[a].ancestorIndex
        }
        var cur = modal
        for _ in 0..<modalScopeMaxAnchorChain {
            guard let anchor = modalAnchor(nodes, cur) ?? modalPortalOwner(nodes, cur) else { break }
            var p: Int? = anchor
            while let j = p {
                if ok(j) { return j }
                p = nodes[j].ancestorIndex
            }
            cur = anchor
        }
        return nodes.indices.first(where: ok)
    }

    /// Splits the mounted modals into the whole-window modal and host-scoped modals
    /// (`ModalScope::build`'s `all` / `window_modal`). A modal whose `El.modalScope` is empty or
    /// unresolved isolates the whole window.
    internal func planModalScopes(
        _ nodes: [FlatNode], order: AnchorPaintOrder, isModal: (Int) -> Bool
    ) -> ModalScopePlan {
        var plan = ModalScopePlan()
        var positions: [Int]?
        func rank(_ i: Int, _ base: [Int]) -> (Int, Int) {
            var current: Int? = i
            while let n = current {
                if let layer = order.lifted[nodes[n].nodeId] { return (layer, base[i]) }
                if nodes[n].el.isRaised { return (0, base[i]) }
                current = nodes[n].ancestorIndex
            }
            return (-1, base[i])
        }
        func wins(_ candidate: Int, over current: Int) -> Bool {
            let nested = Self.modalLogicallyInside(nodes, candidate, current)
            if nested != Self.modalLogicallyInside(nodes, current, candidate) { return nested }
            if positions == nil { positions = Self.basePaintPositions(nodes) }
            guard let base = positions else { return candidate > current }
            return rank(candidate, base) >= rank(current, base)
        }
        for i in nodes.indices where isModal(i) {
            if let key = nodes[i].el.modalScopeHost,
               let host = Self.resolveModalScopeHost(nodes, modal: i, key: key) {
                if let slot = plan.scoped.firstIndex(where: { $0.host == host }) {
                    if wins(i, over: plan.scoped[slot].modal) { plan.scoped[slot].modal = i }
                } else {
                    plan.scoped.append(.init(modal: i, host: host))
                }
                plan.scopedIndices.insert(i)
            } else if plan.windowIndex.map({ wins(i, over: $0) }) ?? true {
                plan.windowIndex = i
            }
        }
        plan.scoped.sort { $0.host < $1.host }
        return plan
    }

    /// The window caption controls that stay outside modal isolation (`is_window_caption`),
    /// detected as the whole-window modal block does.
    private func modalScopeCaptionIndices(_ nodes: [FlatNode]) -> [Int] {
        guard kitHooks.titlebar.caption != nil, nodes.first?.key == TitlebarCaption.frameKey,
              let strip = nodes.first(where: { $0.ancestorIndex == 0 && $0.key == TitlebarCaption.buttonsKey }) else {
            return []
        }
        var out: [Int] = []
        for i in strip.index..<nodes.count {
            let path = nodes[i].path
            if path == strip.path || path.hasPrefix(strip.path + "/") { out.append(i) }
        }
        return out
    }

    /// Grows `mask` to a fixed point over parent and anchor ownership (portals are root siblings,
    /// so chained popovers follow their anchor rather than their layout parent).
    private static func modalScopeClose(
        _ nodes: [FlatNode],
        _ mask: inout [Bool],
        byKey: [String: [Int]],
        skip: (Int) -> Bool
    ) {
        var changed = true
        while changed {
            changed = false
            for i in nodes.indices where !mask[i] && !skip(i) {
                let parentInside = nodes[i].ancestorIndex.map { mask.indices.contains($0) && mask[$0] } ?? false
                let anchorInside = nodes[i].el.anchor.map { a in byKey[a.key]?.contains(where: { mask[$0] }) ?? false } ?? false
                let portalInside = nodes[i].el.portalMeta.map { meta in
                    nodes.indices.contains { mask[$0] && nodes[$0].path == meta.ownerPath }
                } ?? false
                if parentInside || anchorInside || portalInside {
                    mask[i] = true
                    changed = true
                }
            }
        }
    }

    /// Applies host-scoped isolation after the whole-window modal pass (`ModalScope::build`'s
    /// per-host loop): per host the topmost modal wins; hosts are processed outermost first so an
    /// enclosing whole-window or outer-host modal takes precedence over nested or occluded hosts.
    /// Each layer's host nodes (outside its own surface) become `effectiveInert`.
    internal func applyScopedModalLayers(_ pass: MeasurePassResult, plan: ModalScopePlan) {
        guard !plan.scoped.isEmpty else {
            if !modalScopeState.layers.isEmpty { modalScopeState.layers = [] }
            return
        }
        let windowActive = activeModalPath != nil
        var blocked: [Int] = []
        var ancestors: [String] = []
        var layers: [ModalScopeLayer] = []
        do {
            let nodes = pass.nodes
            let n = nodes.count
            var members = [Bool](repeating: true, count: n)
            if windowActive {
                for i in 0..<n { members[i] = modalMemberPaths.contains(nodes[i].path) }
            }
            let captions = modalScopeCaptionIndices(nodes)
            var isCaption = [Bool](repeating: false, count: n)
            for c in captions { isCaption[c] = true }
            var byKey: [String: [Int]] = [:]
            for i in 0..<n {
                if let k = nodes[i].key { byKey[k, default: []].append(i) }
            }
            for entry in plan.scoped {
                let (h, m) = (entry.host, entry.modal)
                guard members[h], members[m] else { continue }
                // `build_own_mask`: the modal, its descendants, anchored popovers and captions.
                var own = isCaption
                own[m] = true
                Self.modalScopeClose(nodes, &own, byKey: byKey, skip: { _ in false })
                // `build_host_mask`: the host, its descendants outside `own`, and popovers
                // anchored inside it outside `own` (captions never).
                var host = [Bool](repeating: false, count: n)
                if !own[h] && !isCaption[h] { host[h] = true }
                Self.modalScopeClose(nodes, &host, byKey: byKey, skip: { own[$0] || isCaption[$0] })
                var ownPaths = Set<String>()
                var hostPaths = Set<String>()
                for i in 0..<n {
                    if own[i] { ownPaths.insert(nodes[i].path) }
                    if host[i] {
                        hostPaths.insert(nodes[i].path)
                        members[i] = false
                        blocked.append(i)
                    }
                }
                // Inert host containers that hold the modal stay in the accessibility tree as
                // containers, as an inert window ancestor holding a whole-window modal does.
                for i in 0..<n where own[i] {
                    var p = nodes[i].ancestorIndex
                    while let q = p, host[q] {
                        ancestors.append(nodes[q].path)
                        p = nodes[q].ancestorIndex
                    }
                }
                layers.append(ModalScopeLayer(
                    modalPath: nodes[m].path, hostPath: nodes[h].path,
                    ownPaths: ownPaths, hostPaths: hostPaths
                ))
            }
        }
        for i in blocked {
            pass.nodes[i].effectiveInert = true
            if windowActive { modalMemberPaths.remove(pass.nodes[i].path) }
        }
        for path in ancestors { modalAncestorPaths.insert(path) }
        modalScopeState.layers = layers
    }

    /// Menu semantics are inherited only from a direct, non-modal menu
    /// body. A dialog containing a menu remains a dialog.
    static func isMenuModalNode(_ nodes: [FlatNode], _ index: Int) -> Bool {
        guard nodes.indices.contains(index) else { return false }
        switch nodes[index].el.role {
        case .menu: return true
        case .dialog, .alertDialog, .listbox: return false
        default: break
        }
        var i = index + 1
        while i < nodes.count, let parent = nodes[i].parentIndex, parent >= index {
            if parent == index && nodes[i].el.role == .menu && !nodes[i].el.isModal { return true }
            i += 1
        }
        return false
    }

    /// Resolve a second mask without menus only when a menu is showing.
    /// Dismissing menus may expose a dialog or a scoped sheet in the same
    /// host. Its occluded controls must remain excluded from selection.
    func nonMenuBlockersBehindMenus(
        _ nodes: [FlatNode], order: AnchorPaintOrder, plan: ModalScopePlan, isModal: (Int) -> Bool
    ) -> Set<String> {
        guard plan.windowIndex.map({ Self.isMenuModalNode(nodes, $0) }) == true ||
                plan.scoped.contains(where: { Self.isMenuModalNode(nodes, $0.modal) }) else { return [] }
        let outer = planModalScopes(nodes, order: order) { isModal($0) && !Self.isMenuModalNode(nodes, $0) }
        guard outer.windowIndex != nil || !outer.scoped.isEmpty else { return [] }
        var keys: [String: [Int]] = [:]
        var caption = [Bool](repeating: false, count: nodes.count)
        for i in modalScopeCaptionIndices(nodes) { caption[i] = true }
        for i in nodes.indices {
            if let key = nodes[i].key { keys[key, default: []].append(i) }
        }
        func ownMask(_ i: Int) -> [Bool] {
            var own = caption
            own[i] = true
            Self.modalScopeClose(nodes, &own, byKey: keys, skip: { _ in false })
            return own
        }
        var members = outer.windowIndex.map(ownMask) ?? [Bool](repeating: true, count: nodes.count)
        for entry in outer.scoped where members[entry.host] && members[entry.modal] {
            let own = ownMask(entry.modal)
            var host = [Bool](repeating: false, count: nodes.count)
            if !own[entry.host] { host[entry.host] = true }
            Self.modalScopeClose(nodes, &host, byKey: keys, skip: { own[$0] || caption[$0] })
            for i in nodes.indices where host[i] { members[i] = false }
        }
        return Set(nodes.indices.compactMap { members[$0] ? nil : nodes[$0].path })
    }

    /// Preserve text selections behind menus, including a host-scoped
    /// menu, without bypassing any surrounding non-menu surface.
    func blockedOnlyByMenuModal(_ index: Int) -> Bool {
        guard flatNodes.indices.contains(index) else { return false }
        let path = flatNodes[index].path
        guard !outerNonMenuBlockedPaths.contains(path) else { return false }
        var blocker = false
        for layer in modalScopeState.layers where layer.hostPaths.contains(path) {
            guard let modal = currentNodeIndex(layer.modalPath), isMenuModal(modal) else { return false }
            blocker = true
        }
        if let window = activeModalPath, !modalMemberPaths.contains(path) {
            // Host isolation removes a path from modalMemberPaths too.
            // The outer mask already checks whole-window dialog membership.
            guard let modal = currentNodeIndex(window) else { return false }
            if isMenuModal(modal) { blocker = true }
            else if !blocker { return false }
        }
        return blocker
    }

    // MARK: - Queries (`focus/query.rs`)

    /// Whether any host-scoped modal layer is active.
    internal var hasScopedModalLayers: Bool { !modalScopeState.layers.isEmpty }

    /// Whether `path` is an active host-scoped modal (`is_scoped_modal`).
    internal func isScopedModalPath(_ path: String) -> Bool {
        modalScopeState.layers.contains { $0.modalPath == path }
    }

    /// The innermost host-scoped layer whose own surface holds `path` (`modal_containing`).
    internal func scopedModalLayer(containing path: String?) -> ModalScopeLayer? {
        guard let path else { return nil }
        return modalScopeState.layers.last { $0.ownPaths.contains(path) }
    }

    /// The innermost active modal (scoped layer, else the whole-window modal) holding `path`.
    internal func modalContainingPath(_ path: String) -> String? {
        if let layer = scopedModalLayer(containing: path) { return layer.modalPath }
        if let w = activeModalPath, path == w || path.hasPrefix(w + "/") || modalMemberPaths.contains(path) {
            return w
        }
        return nil
    }

    /// The host-scoped layer trapping Tab: the innermost one containing focus (`modal_tab_scope`;
    /// the whole-window modal traps Tab through inertness).
    internal var modalScopeTabTrap: ModalScopeLayer? {
        scopedModalLayer(containing: focusedPath)
    }

    /// Restricts a Tab order to the trapping scoped layer's own surface, if focus is in one.
    internal func modalScopeTabOrder(_ order: [Int]) -> [Int] {
        guard let trap = modalScopeTabTrap else { return order.filter(flatNodes.indices.contains) }
        return order.filter { flatNodes.indices.contains($0) && trap.ownPaths.contains(flatNodes[$0].path) }
    }

    /// The modal Escape dismisses (`escape_modal`): the innermost scoped layer containing focus,
    /// else the whole-window modal; with nothing focused, the topmost active modal.
    internal func escapeModalPath() -> String? {
        if focusedPath != nil {
            return modalScopeTabTrap?.modalPath ?? activeModalPath
        }
        var best = activeModalPath
        func rank(_ path: String?) -> Int32 {
            path.flatMap(currentNodeIndex).flatMap(effectiveEscapeBand)?.rank ?? EscapeBand.default.rank
        }
        for layer in modalScopeState.layers where best == nil || rank(layer.modalPath) >= rank(best) {
            best = layer.modalPath
        }
        return best
    }

    /// The app-level paste root (`app_paste_handler` via `modal_tab_scope`): the scoped layer
    /// holding focus, else the whole-window modal.
    internal var modalScopePasteRootPath: String? {
        modalScopeTabTrap?.modalPath ?? activeModalPath
    }

    // MARK: - Accessibility (`a11y/node.rs`)

    /// Whether the accessibility tree prunes nodes behind a modal (`a11y_modal_mask` is `Some`).
    internal var a11yModalGateActive: Bool { activeModalPath != nil || !modalScopeState.layers.isEmpty }

    /// Gate path for platform snapshots that read `activeModalPath` (`active_modal()`): the
    /// whole-window modal, else the topmost host-scoped modal.
    internal var a11yModalGatePath: String? { activeModalPath ?? modalScopeState.layers.last?.modalPath }

    /// The combined reachability mask (`ModalScope::members`) as paths, for platform snapshots.
    internal var a11yModalMemberPaths: Set<String> {
        if activeModalPath != nil || modalScopeState.layers.isEmpty { return modalMemberPaths }
        var out = Set<String>(minimumCapacity: flatNodes.count)
        for node in flatNodes where !modalScopeState.layers.contains(where: { $0.hostPaths.contains(node.path) }) {
            out.insert(node.path)
        }
        return out
    }

    /// `ElementA11yInput.modalMember` for `path`: `nil` with no modal, else whether it is reachable.
    internal func a11yModalMember(_ path: String) -> Bool? {
        if activeModalPath != nil { return modalMemberPaths.contains(path) }
        guard !modalScopeState.layers.isEmpty else { return nil }
        return !modalScopeState.layers.contains { $0.hostPaths.contains(path) }
    }

    /// `ElementInfo.modalAncestor` for `path`: an inert container holding a reachable modal.
    internal func a11yModalAncestor(_ path: String) -> Bool {
        a11yModalGateActive && modalAncestorPaths.contains(path)
    }

    /// Host-scoped dialogs do not carry the window-wide modal state (`node.set_modal()` skips
    /// `is_scoped_modal`).
    internal func applyScopedModalA11yState(_ input: inout ElementA11yInput, path: String) {
        if input.isModal && isScopedModalPath(path) { input.isModal = false }
    }

    // MARK: - Points (`hit.rs`)

    /// A transparent portal wrapper often fills the whole window. Only
    /// the modal itself, real surfaces and interactive children shield it
    /// from outside presses and wheel dismissal.
    internal func contributesToModalSurface(_ path: String, modal: String) -> Bool {
        if path == modal { return true }
        guard let i = currentNodeIndex(path), !flatNodes[i].effectiveInert else { return false }
        let el = flatNodes[i].el
        if admitsNodeHit(flatNodes[i]) || el.anchor != nil { return true }
        guard el.portalMeta != nil else { return false }
        return el.explicitHit || el.background.a > 0 || el.borderWidth > 0 ||
            el.attachedSystemMaterial != nil || el.gradient != nil || el.pixelsPayload != nil ||
            el.surfacePayload != nil || el.imagePayload != nil || !el.shapes.isEmpty || el._cold?.shapeBuilder != nil
    }

    /// Whether `pos` lies inside `layer`'s own live surface (`point_in_modal_layer`).
    private func pointInScopedModalLayer(_ layer: ModalScopeLayer, _ pos: Vec2) -> Bool {
        pointInModalSurface(root: layer.modalPath, members: layer.ownPaths, host: false, at: pos)
    }

    private func pointInScopedHost(_ layer: ModalScopeLayer, _ pos: Vec2) -> Bool {
        pointInModalSurface(root: layer.hostPath, members: layer.hostPaths, host: true, at: pos)
    }

    /// The innermost host-scoped modal whose isolation blocks `pos`, if any
    /// (`modal_blocking_point` for host layers): inside a scoped modal's host outside that modal's
    /// own surface, unless a live element painted above the host covers the point.
    internal func scopedModalBlockingPoint(_ pos: Vec2) -> Int? {
        let layers = modalScopeState.layers
        guard !layers.isEmpty, !modalScopeState.suspendHitBlocking else { return nil }
        var checkedTop = false
        var topAllowed: Int?
        for layer in layers.reversed() {
            if let t = topAllowed, layer.ownPaths.contains(flatNodes[t].path) { return nil }
            if pointInScopedModalLayer(layer, pos) { return nil }
            if !checkedTop {
                modalScopeState.suspendHitBlocking = true
                topAllowed = hitTestDetailed(at: pos, ignoreBlockers: true, predicate: { self.admitsNodeHit($0) })?.node.index
                modalScopeState.suspendHitBlocking = false
                checkedTop = true
            }
            // A live element painted above the host (neither inside the host nor an ancestor
            // behind it, e.g. a global overlay over the pane) is not blocked by this layer.
            if let t = topAllowed, !layer.hostPaths.contains(flatNodes[t].path),
               let h = currentNodeIndex(layer.hostPath), !Self.modalScopeInSubtree(flatNodes, h, root: t) {
                continue
            }
            if pointInScopedHost(layer, pos) { return currentNodeIndex(layer.modalPath) }
        }
        return nil
    }

    /// Hit testing skips points occluded by a host-scoped modal's isolation (`top_hit`,
    /// `top_hover_hit`, `top_target`, `cursor_target`, `chain_start`, drop targets).
    @inline(__always)
    internal func scopedModalBlocksHit(at pos: Vec2) -> Bool {
        !modalScopeState.layers.isEmpty && scopedModalBlockingPoint(pos) != nil
    }

    // MARK: - Pointer (`pointer/press.rs`, `secondary.rs`, `gesture.rs`)

    /// A wheel blocked by a host-scoped modal scrolls nothing in the host; a modal that closes on
    /// outside wheels (`modalWheelOutside` / `wheelDismissBelow`) closes and the wheel reposts
    /// beneath (`gesture.rs::wheel_event`, `chain_start`). Returns whether the wheel is blocked.
    internal func scopedModalWheelBlocks(at pos: Vec2, mods: Mods, now: Double) -> Bool {
        guard let mIdx = scopedModalBlockingPoint(pos) else { return false }
        let modalEl = flatNodes[mIdx].el
        let wantsWheelDismiss = (modalEl._cold?.modalWheelOutside == true) || (modalEl._cold?.wheelDismissBelow == true)
        guard wantsWheelDismiss, let dismiss = modalEl.handlers.modalDismiss else { return true }
        var tx = makeTx(at: now, mods: mods, source: mIdx)
        invokeInputHandler(&tx, dismiss)
        applyTx(tx, at: now)
        flushPendingCommitIfNeeded(at: now)
        return scopedModalBlockingPoint(pos) != nil
    }

    // MARK: - Focus (`modal_focus.rs`)

    /// What scoped modal `layer` focuses: its `autofocus` control, else under `Cx.webFocus` its
    /// first text field and otherwise its first Tab stop inside it, else the modal itself when it
    /// can hold focus (`modal_initial_focus`).
    private func scopedModalInitialFocus(_ layer: ModalScopeLayer, tabOrder: [Int]) -> Int? {
        guard let m = currentNodeIndex(layer.modalPath) else { return nil }
        let inside: (Int) -> Bool = { j in self.flatNodes.indices.contains(j) && j != m && layer.ownPaths.contains(self.flatNodes[j].path) }
        if let a = flatNodes.indices.first(where: { inside($0) && flatNodes[$0].el.autofocus && canFocusIndex($0) }) {
            return a
        }
        let first: Int?
        if cxSettings.viewDefaults.webFocus {
            first = flatNodes.indices.first(where: {
                inside($0) && (flatNodes[$0].el.handlers.editLens != nil || flatNodes[$0].el.role == .textInput) && canFocusIndex($0)
            })
        } else {
            first = tabOrder.first(where: inside)
        }
        if let first { return first }
        return canFocusIndex(m) ? m : nil
    }

    /// Per-layer focus sync for host-scoped modals (`sync_modal_focus`'s layer loop): a layer that
    /// opened this commit pulls focus inside unless focus already is; an open layer rescues focus
    /// that sits on an inert node or was lost inside it. Focus may otherwise stay on controls
    /// outside the host. Returns the (possibly unchanged) focus target.
    internal func reconcileScopedModalFocus(current: Int?, prevFocusedPath: String?, apply: Bool, tabOrder: () -> [Int]) -> Int? {
        let layers = modalScopeState.layers
        let seen = modalScopeState.reconciledModalPaths
        modalScopeState.reconciledModalPaths = Set(layers.map(\.modalPath))
        var focus = current.flatMap { flatNodes.indices.contains($0) ? $0 : nil }
        guard apply, !layers.isEmpty else { return focus }
        var order: [Int]? = nil
        for layer in layers {
            let inside = focus.map { layer.ownPaths.contains(flatNodes[$0].path) } ?? false
            let wanted: Bool
            if !seen.contains(layer.modalPath) {
                wanted = !inside
            } else {
                let disallowed = focus.map { flatNodes[$0].effectiveInert } ?? false
                let lostInside = focus == nil && prevFocusedPath.map {
                    $0 == layer.modalPath || $0.hasPrefix(layer.modalPath + "/")
                } == true
                wanted = disallowed || lostInside
            }
            guard wanted else { continue }
            if order == nil { order = tabOrder() }
            if let target = scopedModalInitialFocus(layer, tabOrder: order ?? []) { focus = target }
        }
        return focus
    }

    /// A modal that closed returning focus to nowhere drops the hand-off and settles the blur, as
    /// `Tx.blur` does, so a field exiting with the modal cannot hand focus to a control behind it
    /// on a later commit (c2cf59210: `FocusEvent::Dropped` + `Settled`).
    internal func dropFocusHandoffAfterModalReturnedNowhere() {
        focusHandoff = false
        blurredFocusPath = nil
    }
}
