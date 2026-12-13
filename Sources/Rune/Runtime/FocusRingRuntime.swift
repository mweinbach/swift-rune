/// Forced focus rings ask for every control's default outline in a single
/// paint. Index explicit overrides once per committed tree, including child
/// parts that draw the ring on behalf of their nearest focusable ancestor.
struct FocusRingOwners {
    var commit = -1
    var values: [Bool] = []
    #if DEBUG
    var scanned = 0
    #endif
}

extension Runtime {
    internal var defaultFocusRingOutline: Outline {
        cxSettings.viewDefaults.focusRing ??
            Outline(width: 3, offset: 0, color: cxSettings.systemAccent.focus(dark: systemDark))
    }

    private func ownsCustomFocusRing(_ index: Int) -> Bool {
        if focusRingOwners.commit != viewCommitCount || focusRingOwners.values.count != flatNodes.count {
            var owners = [Bool](repeating: false, count: flatNodes.count)
            for (i, node) in flatNodes.enumerated() where node.el.noFocusRing || node.el.drawsCustomFocusRing {
                var current: Int? = i
                while let candidate = current, flatNodes.indices.contains(candidate) {
                    if canFocusIndex(candidate) {
                        owners[candidate] = true
                        break
                    }
                    current = flatNodes[candidate].ancestorIndex
                }
            }
            focusRingOwners.commit = viewCommitCount
            focusRingOwners.values = owners
            #if DEBUG
            focusRingOwners.scanned += flatNodes.count
            #endif
        }
        return focusRingOwners.values.indices.contains(index) && focusRingOwners.values[index]
    }

    /// Walk actual parents to preserve authored keys containing slashes,
    /// numeric segments or escapes. The owner itself is never an exception.
    private func withinRingActive(_ index: Int, focus: ElColdData<State>) -> Bool {
        if focus.focusWithinKeyboard && !focus.focusRingAlways && !inputMachines.focusMachine.enteredByKeys {
            return false
        }
        guard let path = focusedPath, let child = currentNodeIndex(path) else { return false }
        var current: Int? = child
        while let i = current, flatNodes.indices.contains(i) {
            if i == index { return true }
            if let key = flatNodes[i].key,
               focus.focusRingExclusions.contains(where: { matchesAuthoredKey($0, key) }) {
                return false
            }
            current = flatNodes[i].ancestorIndex
        }
        return false
    }

    func ringOwnerFocused(_ index: Int, forced: Bool) -> Bool {
        var current: Int? = index
        while let i = current, flatNodes.indices.contains(i) {
            if forced {
                if canFocusIndex(i) { return true }
            } else {
                if focusedPath == flatNodes[i].path { return true }
                if nodeTakesFocus(flatNodes[i].el) { return false }
            }
            current = flatNodes[i].ancestorIndex
        }
        return false
    }

    internal func nodeFocusRing(_ el: borrowing El<State>, at index: Int, path: String, focused: Bool,
                                forced: Bool, fallback: Outline?) -> Outline? {
        guard !el.noFocusRing, flatNodes.indices.contains(index), flatNodes[index].path == path else { return nil }
        if let focus = el._cold {
            if let target = focus.focusRingFor {
                guard focus.focusRingAlways || focusVisible, let selected = focusedPath,
                      let i = currentNodeIndex(selected),
                      selectsElementSelector(target.key, path: selected, key: flatNodes[i].key) else { return nil }
                return Outline(width: target.width, offset: target.offset, color: target.color)
            }
            if let within = focus.focusWithinRing {
                guard withinRingActive(index, focus: focus) else { return nil }
                return Outline(width: within.width, offset: within.offset, color: within.color)
            }
            if let color = focus.focusRingColor {
                guard forced || focus.focusRingAlways || focusVisible, ringOwnerFocused(index, forced: forced)
                else { return nil }
                return Outline(width: focus.focusRingWidth, offset: focus.focusRingOffset, color: color)
            }
        }
        guard forced || (focused && focusVisible), el.focusHighlightColor == nil,
              !el.hasEditLens, el.role != .textInput, !hasActiveTextLinks(el), canFocusIndex(index) else { return nil }
        if let hosted = el._cold?.nativeView, nativeViewState?.focus.suppressesDefaultRing(hosted.id) == true { return nil }
        if let group = findFocusGroupAncestor(of: index), flatNodes.indices.contains(group) {
            switch flatNodes[group].el.role {
            case .listbox, .list, .tree, .grid, .menu: return nil
            default: break
            }
        }
        return ownsCustomFocusRing(index) ? nil : fallback
    }
}
