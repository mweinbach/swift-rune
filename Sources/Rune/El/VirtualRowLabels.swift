extension El {
    /// Provide the type-select label of any virtual row, including rows
    /// outside the current mounted window. The key identifies the row,
    /// while the label is the text a user would type to reach it.
    public func virtualRowLabels(_ label: @escaping (State, Int) -> String) -> Self {
        var copy = self
        copy.ensureCold().runtimeExtras["virtualRowLabels"] = label
        return copy
    }

    public func virtualRowLabelsErased(_ label: @escaping (StateRef, Int) -> String) -> Self {
        virtualRowLabels { label(StateRef($0), $1) }
    }

    internal var virtualRowLabel: ((State, Int) -> String)? {
        _cold?.runtimeExtras["virtualRowLabels"] as? (State, Int) -> String
    }

    /// Require explicit activation, even in a group that normally invokes
    /// each item as keyboard focus moves. Items may override their group.
    public func noFocusFollows() -> Self {
        var copy = self
        copy.isFocusFollowsSelection = false
        copy.ensureCold().runtimeExtras["manualActivation"] = true
        return copy
    }

    internal var focusActivation: Bool? {
        if isFocusFollowsSelection { return true }
        return _cold?.runtimeExtras["manualActivation"] as? Bool == true ? false : nil
    }
}

extension Runtime {
    internal func rovingFollows(group: Int, item: Int) -> Bool {
        let node = flatNodes[item].el
        return node.focusActivation ?? flatNodes[group].el.focusActivation
            ?? (node.role == .radio || node.role == .tab)
    }

    internal func groupTakesReturn(_ index: Int) -> Bool {
        guard let group = findFocusGroupAncestor(of: index), group != index else { return false }
        switch flatNodes[group].el.role {
        case .list, .listbox, .tree, .grid, .menu: return true
        default:
            return flatNodes[index].el.role == .tab && !rovingFollows(group: group, item: index)
                && nodeTakesFocus(flatNodes[index].el)
        }
    }
}
