import Foundation
#if os(Android)
import Android
#endif

// MARK: - Focus & Modal State Machines (`runtime/input/focus_machine.rs`, `modal_focus.rs`, `focus.rs`)

/// Arrow navigation behavior of a focus-group container (`focus_machine.rs`).
public enum MenuListKind: Equatable, Sendable {
    /// Menus and listboxes wrap vertically at ends.
    case wrapMenu
    /// Lists, trees, and grids clamp at first and last items.
    case clampedList
}

/// How the active modal/menu was opened (`modal_focus.rs`).
public enum ModalOpenedKind: Equatable, Sendable {
    case dialog
    case pointerMenu
}

/// Type-ahead selection state with a 1-second rolling prefix buffer (`focus_machine.rs`).
public struct TypeSelect: Sendable {
    public static let windowSeconds: Double = 1.0

    public private(set) var query: String = ""
    public private(set) var lastAt: Double = -.infinity

    public init() {}

    public mutating func reset() {
        query = ""
        lastAt = -.infinity
    }

    public mutating func push(_ text: String, at now: Double) -> (query: String, cycleSingleChar: Bool) {
        let lower = text.lowercased()
        if !lastAt.isFinite || (now - lastAt) > Self.windowSeconds {
            query = lower
        } else {
            query += lower
        }
        lastAt = now
        guard let scalar = query.unicodeScalars.first else { return ("", false) }
        if query.unicodeScalars.allSatisfy({ $0 == scalar }) { return (String(scalar), true) }
        return (query, false)
    }

    /// Compare the lowercase scalar stream rather than normalized graphemes.
    /// U+0130 lowercases to i + combining dot, so a single i should match.
    static func lowerStartsWith(_ label: String, _ prefix: String) -> Bool {
        struct Folded {
            var input: String.UnicodeScalarView.Iterator
            var tail: String.UnicodeScalarView.Iterator?
            mutating func next() -> Unicode.Scalar? {
                if let value = tail?.next() { return value }
                guard let scalar = input.next() else { return nil }
                if scalar.isASCII {
                    if 65...90 ~= scalar.value { return Unicode.Scalar(scalar.value + 32) }
                    return scalar
                }
                tail = scalar.properties.lowercaseMapping.unicodeScalars.makeIterator()
                return tail?.next()
            }
        }
        var want = Folded(input: prefix.unicodeScalars.makeIterator())
        var candidate = Folded(input: label.unicodeScalars.makeIterator())
        while let next = want.next() {
            if candidate.next() != next { return false }
        }
        return true
    }

    internal func match(
        count: Int, current: Int?, query: String, cycleSingleChar: Bool, label: (Int) -> String
    ) -> Int? {
        guard !query.isEmpty, count > 0 else { return nil }
        let start = cycleSingleChar ? current.map { ($0 % count + 1 + count) % count } ?? 0 : 0
        for offset in 0..<count {
            let idx = (start + offset) % count
            if Self.lowerStartsWith(label(idx), query) { return idx }
        }
        return nil
    }

    public func match(
        labels: [String],
        current: Int?,
        query: String,
        cycleSingleChar: Bool
    ) -> Int? {
        match(count: labels.count, current: current, query: query, cycleSingleChar: cycleSingleChar) { labels[$0] }
    }
}

/// Tracks a non-repeat physical key press that may trigger a delayed commit focus change (`physical.rs:624`).
public struct PendingPhysicalFocusCheck: Sendable {
    public var code: PhysicalKeyCode
    public var key: Key?
    public var beforeFocus: String?
    public init(code: PhysicalKeyCode, key: Key?, beforeFocus: String?) {
        self.code = code
        self.key = key
        self.beforeFocus = beforeFocus
    }
}

/// How focus came to the element that has it (`focus_machine.rs::Entry`, #1297): by the keys
/// (Tab, an arrow in a group, `Tx.focus` with a ring), or otherwise (a press, a hand-over
/// without a ring, nothing focused). A field's keyboard-entry ring follows it, not modality.
public enum FocusEntry: Equatable, Sendable {
    case other
    case keys
}

/// Focus entry state-machine events (`focus_machine.rs::FocusEvent`, #1297).
public enum FocusEvent: Equatable, Sendable {
    /// Focus moves to `path` (or nowhere) and shows as `keyboard` says.
    case set(path: String?, keyboard: Bool)
    /// The window came to the front again with focus where it was: that isn't the keys moving
    /// focus there.
    case windowReturned
}

/// Coordinated keyboard highlight, type-select, and modal focus metadata (`focus_machine.rs`, `modal_focus.rs`).
public struct FocusMachine: Sendable {
    public var highlightHidden: Bool = false
    public var highlightedPath: String? = nil
    public var hoveredHighlight: Bool = false
    public var openedModalKind: ModalOpenedKind = .dialog
    public var typeSelect = TypeSelect()
    internal var landmarks = FocusLandmarks()
    public var disarmedScrimReturn: Bool = false
    /// The focus the gesture or commit underway took away (`Focus::None { blurred }`); a commit
    /// that settles with no press held clears it (`FocusEvent::Settled`).
    public var blurredFocusPath: String? = nil
    /// Whether the keyboard drove focus last (`Modality::Keyboard`); it outlives a blur.
    public var focusKeyboard: Bool = false
    /// How focus arrived at the currently focused element (`focus_machine.rs::Entry`, #1297).
    public var entry: FocusEntry = .other
    /// Whether the keys put focus where it is (`FocusState::entered_by_keys`, #1297).
    public var enteredByKeys: Bool { entry == .keys }
    /// Whether focus the element lost may go to a neighbour once it leaves the tree
    /// (`Focus::None { handoff }`): Escape hands on, `Tx::blur` doesn't.
    public var focusHandoff: Bool = false
    public var lastPressedWasPointer: Bool = false
    public var suppressedRepeatKey: Key? = nil
    public var suppressedRepeatPhysicalKeys: Set<PhysicalKeyCode> = []
    public var pendingPhysicalFocusCheck: PendingPhysicalFocusCheck? = nil
    public var lastFocusSelectedByGroup: [String: String] = [:]

    public init() {}

    public mutating func step(_ event: FocusEvent) {
        switch event {
        case .set(let path, let keyboard):
            focusKeyboard = keyboard
            entry = (keyboard && path != nil) ? .keys : .other
        case .windowReturned:
            entry = .other
        }
    }

    internal mutating func clearModalPresentation() {
        highlightHidden = false
        highlightedPath = nil
        hoveredHighlight = false
        openedModalKind = .dialog
        disarmedScrimReturn = false
    }

    public mutating func resetForModalClose() {
        clearModalPresentation()
        typeSelect.reset()
    }

    public static func listKind(for role: ElementRole) -> MenuListKind? {
        switch role {
        case .menu:
            return .wrapMenu
        case .listbox, .list, .tree, .grid:
            return .clampedList
        default:
            return nil
        }
    }
}

extension Runtime {
    /// Returns the element key of the currently visible menu/list focus highlight, if any (`focus_machine.rs`).
    public func highlightedElementKey() -> String? {
        let fm = inputMachines.focusMachine
        guard !fm.highlightHidden else { return nil }
        if let hp = fm.highlightedPath, let idx = currentNodeIndex(hp) {
            return flatNodes[idx].key
        }
        if focusVisible, let fp = focusedPath, let idx = currentNodeIndex(fp), flatNodes[idx].el.focusHighlightColor != nil {
            return flatNodes[idx].key
        }
        return nil
    }

    internal func isMenuLikeContainer(_ groupIdx: Int) -> Bool {
        FocusMachine.listKind(for: flatNodes[groupIdx].el.role) != nil
    }

    internal func groupMemberIndices(groupIndex: Int) -> [Int] {
        guard flatNodes.indices.contains(groupIndex) else { return [] }
        var members: [Int] = []
        var i = groupIndex + 1
        while i < flatNodes.count, let parent = flatNodes[i].ancestorIndex, parent >= groupIndex {
            if canFocusIndex(i), findFocusGroupAncestor(of: i) == groupIndex { members.append(i) }
            i += 1
        }
        return members
    }

    internal func menuItemLabel(at idx: Int) -> String {
        let el = flatNodes[idx].el
        if let lbl = el.a11yLabel, !lbl.isEmpty { return lbl }
        if let txt = el.plainText, !txt.isEmpty { return txt }
        if let k = flatNodes[idx].key, !k.isEmpty { return k }
        return ""
    }

    /// A field left mid-composition keeps what it showed (`set_focus` → `finish_field_composition`,
    /// focus.rs:247-255). `why`: the focus move's cause, `INPUT` when a press or key moved it
    /// (the action is input), `DIRTY` when the commit's focus sync did.
    internal func finishPreeditIfNeeded(forPath path: String?, at now: Double, why: UInt16 = CommitWhy.input) {
        guard let path else { return }
        guard let idx = currentNodeIndex(path),
              let editLens = flatNodes[idx].el.handlers.activeEditLens(in: state) else {
            return
        }
        var edit = editLens.get(state)
        if let activePreedit = edit.preedit?.text, edit.finishPreedit() {
            inputMachines.compositionGeneration &+= 1
            writeEdit(edit, through: editLens, source: idx)
            var tx = makeTx(at: now, source: idx)
            if flatNodes[idx].el.layoutAnim == nil { tx.instant() }
            if let callback = flatNodes[idx].el.handlers.onTextChange {
                invokeInputHandler(&tx) { state, tx in callback(&state, edit.text, &tx) }
            }
            if let callback = flatNodes[idx].el.handlers.onInputChange {
                _ = invokeInputHandler(&tx, onFailure: true) { state, tx in callback(&state, edit.text, &tx) }
            }
            if tx.discardedForPanic { return }
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: false, why: why)
            _ = dispatchIme(.commit(activePreedit), at: now)
            imeReset = true
            needsCommit = true
            commitWhyPending |= why
        }
    }

    @discardableResult
    internal func updateMenuHoverHighlight(hoveredPath newHover: String?) -> Bool {
        var hoverRowIdx: Int? = nil
        if let hp = newHover, let hIdx = currentNodeIndex(hp), !flatNodes[hIdx].effectiveInert {
            var walk: Int? = hIdx
            while let cur = walk {
                if flatNodes[cur].effectiveInert { break }
                if canFocusIndex(cur) {
                    if flatNodes[cur].el.focusHighlightColor != nil
                        || (findFocusGroupAncestor(of: cur).map { isMenuLikeContainer($0) } ?? false) {
                        hoverRowIdx = cur
                    }
                    break
                }
                walk = flatNodes[cur].parentIndex
            }
        }
        // A click hides the keyboard ring and its replacement highlight.
        // Repainting the click under a stationary pointer must not restore
        // the highlight before the pointer actually moves.
        if hasFocusedTextInput || hoverPaused {
            hoverRowIdx = nil
        }
        if let rowIdx = hoverRowIdx {
            let rowPath = flatNodes[rowIdx].path
            let rowKey = flatNodes[rowIdx].key
            let changed = inputMachines.focusMachine.highlightHidden
                || inputMachines.focusMachine.highlightedPath != rowPath
                || !inputMachines.focusMachine.hoveredHighlight
            focusedPath = rowPath
            focusedKey = rowKey
            focusVisible = false
            inputMachines.focusMachine.entry = .other
            inputMachines.focusMachine.highlightHidden = false
            inputMachines.focusMachine.highlightedPath = rowPath
            inputMachines.focusMachine.hoveredHighlight = true
            // A repaint can replace the item under a stationary pointer. Preserve how
            // focus arrived even after commit clears the transient menu presentation.
            hoveredHighlightActive = flatNodes[rowIdx].el.focusHighlightColor != nil
            return changed
        } else if inputMachines.focusMachine.hoveredHighlight || hoveredHighlightActive {
            hoveredHighlightActive = false
            inputMachines.focusMachine.hoveredHighlight = false
            inputMachines.focusMachine.highlightedPath = nil
            inputMachines.focusMachine.highlightHidden = true
            return true
        }
        return false
    }

    internal func findSearchFollowsGroup(forFocusedIndex fIdx: Int) -> Int? {
        guard flatNodes[fIdx].el.handlers.editLens != nil else { return nil }
        // Look inside the active modal (or nearest shared parent container) for a `.menu`/`.listbox` with `.focusFollows()`.
        let scopeIndices: AnySequence<Int>
        if activeModalPath != nil {
            scopeIndices = AnySequence(flatNodes.indices.filter { modalMemberPaths.contains(flatNodes[$0].path) })
        } else if let p = flatNodes[fIdx].parentIndex {
            let prefix = flatNodes[p].path + "/"
            scopeIndices = AnySequence(flatNodes.indices.filter { flatNodes[$0].path.hasPrefix(prefix) })
        } else {
            return nil
        }
        for i in scopeIndices {
            let el = flatNodes[i].el
            if el.focusGroup && el.isFocusFollowsSelection && FocusMachine.listKind(for: el.role) != nil {
                return i
            }
        }
        return nil
    }

    internal func invokeKeyboardPress(_ node: FlatNode, at now: Double) -> Bool {
        if let onClick = node.el.handlers.onClick {
            var tx = makeTx(at: now, source: node.index)
            invokeInputHandler(&tx, element: node.path, onClick)
            applyTx(tx, at: now)
            return true
        }
        if let onClickPress = node.el.handlers.onClickPress ?? node.el.handlers.onBackgroundPress {
            let r = presentedRectByPath[node.path] ?? node.targetRect
            let press = PointerPress(
                window: Vec2(r.x + r.width * 0.5, r.y + r.height * 0.5),
                local: Vec2(r.width * 0.5, r.height * 0.5),
                elementSize: Vec2(r.width, r.height),
                button: .primary,
                mods: .none,
                clicks: 1
            )
            var tx = makeTx(at: now, source: node.index)
            invokeInputHandler(&tx, element: node.path) { state, tx in onClickPress(&state, press, &tx) }
            applyTx(tx, at: now)
            return true
        }
        return false
    }

    internal func isHighlightedMenuNode(_ snap: FlatNode, isFocused: Bool) -> Bool {
        let fm = inputMachines.focusMachine
        if let hp = fm.highlightedPath {
            return !fm.highlightHidden && hp == snap.path
        }
        return !fm.highlightHidden && isFocused && focusVisible
    }

    internal func handleMenuOrGroupNavigation(
        _ ev: KeyEvent,
        focusedIndex fIdx: Int,
        isRepeat: Bool,
        at now: Double
    ) -> Bool {
        let fNode = flatNodes[fIdx]
        let fm = inputMachines.focusMachine
        if ev.key == .arrowDown && ev.mods == Mods(alt: true),
           fNode.el.role == .combobox && !fNode.el.hasEditLens && canFocusIndex(fIdx) {
            if !isRepeat {
                inputMachines.focusMachine.lastPressedWasPointer = false
                focusVisible = true
                _ = invokeKeyboardPress(fNode, at: now)
            }
            return true
        }

        // 1. Search field paired with `.focusFollows()` menu/listbox (`focus.rs` searchable menu).
        if let followsGroupIdx = findSearchFollowsGroup(forFocusedIndex: fIdx) {
            let members = groupMemberIndices(groupIndex: followsGroupIdx)
            if !members.isEmpty {
                if ev.mods == .none && (ev.key == .arrowDown || ev.key == .arrowUp) {
                    let down = (ev.key == .arrowDown)
                    let curPos = fm.highlightedPath.flatMap { hp in
                        members.firstIndex(where: { flatNodes[$0].path == hp })
                    }
                    let nextPos: Int
                    if fm.highlightHidden || curPos == nil {
                        nextPos = members.firstIndex(where: { flatNodes[$0].el.isFocusSelected || flatNodes[$0].el.itemSelected })
                            ?? (down ? 0 : members.count - 1)
                    } else {
                        nextPos = down ? (curPos! + 1) % members.count : (curPos! - 1 + members.count) % members.count
                    }
                    inputMachines.focusMachine.highlightHidden = false
                    inputMachines.focusMachine.highlightedPath = flatNodes[members[nextPos]].path
                    inputMachines.focusMachine.hoveredHighlight = false
                    ensureNodeVisibleInScrollAncestors(index: members[nextPos], at: now)
                    dirtyCommit(at: now, why: CommitWhy.input)
                    return true
                }
                if ev.mods == .none && ev.key == .enter && !isRepeat && !fm.highlightHidden,
                   let hp = fm.highlightedPath, let hIdx = currentNodeIndex(hp),
                   invokeKeyboardPress(flatNodes[hIdx], at: now) {
                    return true
                }
            }
        }

        // 2. Hidden highlight inside a pointer-opened menu blocks Return/Space without revealing (`focus.rs:1490`).
        if let groupIdx = findFocusGroupAncestor(of: fIdx),
           isMenuLikeContainer(groupIdx),
           fm.highlightHidden,
           ev.mods == .none,
           (ev.key == .enter || ev.key == .space) {
            return true
        }

        // 3. Popup/combobox trigger opens on unmodified Up/Down once per press (`focus.rs:647`: only
        // `role == "combobox"` without an input; a disclosure such as a sidebar toggle merely reports
        // `expanded` and must not toggle on arrows).
        if fNode.el.handlers.editLens == nil,
           fNode.el.role == .combobox,
           fNode.el.role != .slider,
           findFocusGroupAncestor(of: fIdx) == nil,
           ev.mods == .none,
           (ev.key == .arrowDown || ev.key == .arrowUp) {
            if isRepeat { return true }
            if invokeKeyboardPress(fNode, at: now) {
                inputMachines.focusMachine.lastPressedWasPointer = false
                inputMachines.focusMachine.highlightHidden = false
                focusVisible = true
                return true
            }
        }

        // 4. Direct focus-group keyboard navigation: arrows, Home/End, PageUp/PageDown, TypeSelect.
        // Inside an active `El.keyLayer`, only a group within the layer navigates (`1e4bd1e79`).
        guard !fNode.el.hasEditLens, !isCaretBrowsingEnabled(at: fIdx),
              let groupIdx = findFocusGroupAncestor(of: fIdx), keyLayerAllows(groupIdx) else {
            return false
        }
        return navigateGroupContainer(groupIdx, focusedNode: fNode, ev: ev, isRepeat: isRepeat, at: now)
    }

    internal func handleUnfocusedMenuNavigation(
        _ ev: KeyEvent,
        isRepeat: Bool,
        at now: Double
    ) -> Bool {
        let scopePrefix: String?
        if let mPath = activeModalPath, let mIdx = currentNodeIndex(mPath) {
            scopePrefix = flatNodes[mIdx].path
        } else {
            scopePrefix = nil
        }
        let candidates = flatNodes.indices.filter { idx in
            let n = flatNodes[idx]
            guard n.el.focusGroup, isMenuLikeContainer(idx), !n.effectiveInert else { return false }
            if let prefix = scopePrefix {
                return n.path == prefix || n.path.hasPrefix(prefix + "/")
            }
            return true
        }
        guard let groupIdx = candidates.last else { return false }
        let fm = inputMachines.focusMachine
        if !fm.highlightHidden,
           let hp = fm.highlightedPath,
           let hIdx = currentNodeIndex(hp),
           ev.mods == .none,
           (ev.key == .enter || ev.key == .space),
           !isRepeat,
           invokeKeyboardPress(flatNodes[hIdx], at: now) {
            return true
        }
        return navigateGroupContainer(groupIdx, focusedNode: nil, ev: ev, isRepeat: isRepeat, at: now)
    }

    private func navigateGroupContainer(
        _ groupIdx: Int,
        focusedNode fNode: FlatNode?,
        ev: KeyEvent,
        isRepeat: Bool,
        at now: Double
    ) -> Bool {
        let fm = inputMachines.focusMachine
        let members = groupMemberIndices(groupIndex: groupIdx)
        if let focused = fNode?.index, let handled = virtualFocusGroupKey(
            group: groupIdx, focused: focused, members: members, event: ev, at: now
        ) { return handled }
        guard !members.isEmpty else { return false }
        let role = flatNodes[groupIdx].el.role
        let vertical = role == .menu || role == .listbox || role == .list || role == .tree
        let horizontalArrow = ev.key == .arrowLeft || ev.key == .arrowRight
        let plain = !ev.mods.ctrl && !ev.mods.alt && !ev.mods.cmd && !ev.mods.logo
        if plain && !ev.mods.shift && (ev.key == .arrowDown || ev.key == .arrowUp || (!vertical && horizontalArrow)) {
            inputMachines.focusMachine.typeSelect.reset()
            let isRtl = flatNodes[groupIdx].flow == .rtl
            let forward: Bool
            switch ev.key {
            case .arrowDown: forward = true
            case .arrowUp: forward = false
            case .arrowRight: forward = !isRtl
            case .arrowLeft: forward = isRtl
            default: forward = true
            }
            if (fm.highlightHidden || (fm.highlightedPath == nil && focusedPath == nil)) && isMenuLikeContainer(groupIdx) {
                let checkedPos = members.firstIndex(where: { flatNodes[$0].el.isFocusSelected || flatNodes[$0].el.itemSelected })
                let curPos = checkedPos ?? focusedPath.flatMap { fp in
                    members.firstIndex(where: { flatNodes[$0].path == fp })
                }
                let entryPos: Int
                if let checkedPos {
                    entryPos = checkedPos
                } else if let curPos, forward {
                    entryPos = curPos
                } else {
                    entryPos = forward ? 0 : members.count - 1
                }
                return moveFocusToGroupMember(members[entryPos], at: now)
            }
            guard let curPath = fm.highlightedPath ?? focusedPath,
                  let curPos = members.firstIndex(where: { flatNodes[$0].path == curPath }) else {
                return moveFocusToGroupMember(forward ? members[0] : members[members.count - 1], at: now)
            }
            let nextPos: Int
            // Preserve Swift's non-wrapping, selection-following listboxes.
            // A transient options list wraps like a menu.
            if role == .list || role == .grid || role == .tree ||
                (role == .listbox && flatNodes[groupIdx].el.isFocusFollowsSelection) {
                nextPos = forward ? min(members.count - 1, curPos + 1) : max(0, curPos - 1)
            } else {
                nextPos = forward ? (curPos + 1) % members.count : (curPos - 1 + members.count) % members.count
            }
            return moveFocusToGroupMember(members[nextPos], at: now)
        }

        let focusedIsSlider = fNode.map {
            $0.el.role == .slider || $0.el.handlers.onStep != nil || $0.el.handlers.onStepLimit != nil
        } ?? false
        let page = (ev.key == .pageUp || ev.key == .pageDown) && (role == .menu || role == .listbox)
        if !focusedIsSlider && plain && !ev.mods.shift && (ev.key == .home || ev.key == .end || page) {
            inputMachines.focusMachine.typeSelect.reset()
            let curPath = fm.highlightedPath ?? focusedPath
            let curPos = curPath.flatMap { cp in members.firstIndex(where: { flatNodes[$0].path == cp }) }
            let nextPos: Int
            if page, let curPos {
                nextPos = pageItem(members, at: curPos, down: ev.key == .pageDown)
            } else {
                nextPos = ev.key == .home || ev.key == .pageUp ? 0 : members.count - 1
            }
            return moveFocusToGroupMember(members[nextPos], at: now)
        }

        if plain, vertical || role == .tabList, case .text(let ch) = ev.key,
           ch.contains(where: { !$0.isWhitespace }), fNode?.el.handlers.editLens == nil {
            let curPath = fm.highlightedPath ?? focusedPath
            let curPos = curPath.flatMap { cp in members.firstIndex(where: { flatNodes[$0].path == cp }) }
            let (query, cycle) = inputMachines.focusMachine.typeSelect.push(ch, at: now)
            let hit = inputMachines.focusMachine.typeSelect.match(
                count: members.count, current: curPos, query: query, cycleSingleChar: cycle
            ) { self.menuItemLabel(at: members[$0]) }
            if let hit { return moveFocusToGroupMember(members[hit], at: now) }
        }
        return false
    }

    /// Select the farthest item entirely contained in one viewport starting
    /// at the focused item, always advancing at least one for tall rows.
    internal func pageItem(_ members: [Int], at pos: Int, down: Bool) -> Int {
        let node = flatNodes[members[pos]]
        var cursor = node.ancestorIndex
        var height = Float.infinity
        while let i = cursor {
            if !flatNodes[i].el.layout.scrollAxes.isEmpty {
                height = flatNodes[i].localRect.height
                break
            }
            cursor = flatNodes[i].ancestorIndex
        }
        let step = down ? 1 : -1
        var last = pos
        while members.indices.contains(last + step) {
            let rect = flatNodes[members[last + step]].targetRect
            let distance = down ? rect.bottom - node.targetRect.top : node.targetRect.bottom - rect.top
            if distance > height + 0.5 { break }
            last += step
        }
        if last != pos { return last }
        return min(members.count - 1, max(0, pos + step))
    }

    @discardableResult
    internal func moveFocusToGroupMember(_ memberIdx: Int, at now: Double, landed: Bool = false) -> Bool {
        let nextNode = flatNodes[memberIdx]
        let previous = focusedPath.flatMap(currentNodeIndex).map { flatNodes[$0] }
        let moved = (focusedPath != nextNode.path)
        if moved {
            finishPreeditIfNeeded(forPath: focusedPath, at: now)
        }
        // Arrow and type-ahead navigation take ownership of the highlight.
        // A later exit from the row under the pointer must leave it intact.
        hoveredHighlightActive = false
        assignFocusPath(nextNode.path, keyboard: true)
        focusedKey = nextNode.key
        inputMachines.focusMachine.highlightHidden = false
        inputMachines.focusMachine.highlightedPath = nextNode.path
        inputMachines.focusMachine.hoveredHighlight = false
        inputMachines.focusMachine.step(.set(path: nextNode.path, keyboard: true))
        inputMachines.focusMachine.blurredFocusPath = nil
        inputMachines.focusMachine.focusHandoff = false
        clearTabStartFocusPath()
        focusVisible = true
        handleKitFocusTransition(prevNode: previous, newPath: nextNode.path, at: now,
                                 revealKeyboardTarget: memberIdx)
        dirtyCommit(at: now, why: CommitWhy.input)
        if let g = findFocusGroupAncestor(of: memberIdx),
           rovingFollows(group: g, item: memberIdx), moved || landed {
            _ = invokeKeyboardPress(nextNode, at: now)
        }
        return true
    }

    internal func ensureNodeVisibleInScrollAncestors(index targetIdx: Int, at now: Double) {
        _ = now
        let targetRect = flatNodes[targetIdx].targetRect
        var walk = flatNodes[targetIdx].parentIndex
        while let cur = walk {
            let node = flatNodes[cur]
            if node.el.layout.scrollAxes.contains(.vertical) {
                let vpTop = node.targetRect.y
                let vpBottom = node.targetRect.y + node.targetRect.height
                let curOff = scrollOffsets[node.path] ?? .zero
                var nextY = curOff.y
                if targetRect.y < vpTop {
                    nextY -= (vpTop - targetRect.y)
                } else if targetRect.y + targetRect.height > vpBottom {
                    nextY += (targetRect.y + targetRect.height - vpBottom)
                }
                if nextY != curOff.y {
                    let maxY = scrollMaxExtents[node.path]?.y ?? max(0, (scrollContentSizes[node.path]?.y ?? node.targetRect.height) - node.targetRect.height)
                    let clampedY = min(max(0, nextY), maxY)
                    let nextVec = Vec2(curOff.x, clampedY)
                    scrollOffsets[node.path] = nextVec
                    scrollStore.snap(NodeId.hash("scroll:" + node.path), Props.SCROLL, to: nextVec)
                    scrollMovedSinceLastFrame = true
                }
            }
            walk = node.parentIndex
        }
    }
}
