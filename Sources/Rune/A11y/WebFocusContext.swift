import Foundation

// The web mirror already retains real container and row ancestors, including
// their names, orientation, counts and selection mode. Resolve the context
// that depends on the focused run before producing either kind of packet.
extension AccessibilityNode {
    func webActiveDescendant() -> String? {
        guard !isSecure else { return nil }
        if isFocused { return activeDescendant }
        for child in children {
            if let active = child.webActiveDescendant() { return active }
        }
        return nil
    }
}

private enum WebFocusSet {
    case list, options, tree, tabs, menu, radios, feed, treeGrid

    init?(_ role: ElementRole, raw: String?) {
        if raw == "feed" { self = .feed; return }
        switch role {
        case .list: self = .list
        case .listbox: self = .options
        case .tree: self = .tree
        case .tabList: self = .tabs
        case .menu, .menuBar: self = .menu
        case .radiogroup: self = .radios
        case .treeGrid: self = .treeGrid
        default: return nil
        }
    }

    func owns(_ role: ElementRole) -> Bool {
        switch self {
        case .list: role == .listItem
        case .options: role == .option
        case .tree: role == .treeItem
        case .tabs: role == .tab
        case .menu: role == .menuItem || role == .menuItemCheckbox || role == .menuItemRadio
        case .radios: role == .radio
        case .feed: role == .article
        case .treeGrid: role == .row
        }
    }
}

extension Runtime {
    /// Return a zero-based position, as used by AccessibilityNode. ARIA
    /// serialization performs the conversion to one-based indices.
    func webFocusSetPosition(_ target: Int) -> (position: Int, size: Int)? {
        let item = flatNodes[target].el
        let level = item.a11yLevel
        let nestedTree = item.role == .treeItem && level == nil
        func semanticGroup(_ el: borrowing El<State>) -> Bool {
            el.role == .group && (el.a11yRawRole ?? "group") == "group" && (
                el.a11yExplicitGroup || el.a11yExpanded != nil ||
                AccessibilityNameSource.nonblank(el.a11yLabel) != nil ||
                AccessibilityNameSource.nonblank(el.a11yLabelledBy) != nil)
        }
        func boundary(_ role: ElementRole) -> Bool {
            role == .dialog || role == .alertDialog || role == .document || role == .window
        }

        var cursor = flatNodes[target].parentIndex
        var branch: Int?
        var set: WebFocusSet?
        while let index = cursor {
            let node = flatNodes[index]
            // A filtered virtual list may intentionally omit a position. Never
            // infer the total from its mounted slice.
            guard virtualLists[node.path] == nil, !boundary(node.el.role) else { return nil }
            if let candidate = WebFocusSet(node.el.role, raw: node.el.a11yRawRole), candidate.owns(item.role) {
                set = candidate
                break
            }
            if nestedTree, branch == nil, node.el.role == .treeItem || semanticGroup(node.el) {
                branch = index
            }
            cursor = node.parentIndex
        }
        guard let set, let root = branch ?? cursor else { return nil }

        // Mounted nodes are in pre-order. Each excluded branch is skipped
        // until the next node whose parent precedes that branch.
        var skip: Int?
        var position: Int?
        var count = 0
        for j in (root + 1)..<flatNodes.count {
            let peer = flatNodes[j]
            guard let parent = peer.parentIndex, parent >= root else { break }
            if let skip, parent >= skip { continue }
            skip = nil
            let el = peer.el
            if peer.effectiveInert || peer.isHidden || el.isA11yHidden || el.opacity <= 0.01 ||
                subtreeExiting(j) || !scene.contains(peer.nodeId) || el.isSecure ||
                boundary(el.role) || el.role == .table || el.role == .grid ||
                WebFocusSet(el.role, raw: el.a11yRawRole) != nil ||
                (nestedTree && semanticGroup(el)) {
                skip = j
                continue
            }
            guard set.owns(el.role) else { continue }
            if let level {
                let current = el.a11yLevel ?? 1
                if current < level {
                    if position != nil { break }
                    count = 0
                } else if current == level {
                    if j == target { position = count }
                    count += 1
                }
                if item.role != .treeItem { skip = j }
            } else {
                if j == target { position = count }
                count += 1
                skip = j
            }
        }
        return position.map { ($0, count) }
    }
}
