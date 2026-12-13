import Foundation

/// Share tree walks among the names requested during one inspection. No index
/// or accessibility snapshot is constructed for ordinary text and labels.
struct ElementNameRead {
    fileprivate var edges: AccessibilityTreeEdges?
    fileprivate var relations: AccessibilityKeyIndex?
}

extension Runtime {
    func inspectionRole(at index: Int) -> ElementRole? {
        let node = flatNodes[index]
        let takesFocus = nodeTakesFocus(node.el) && !isNodeHardDisabled(index)
        let keyboardTarget = takesFocus && !node.effectiveInert
            && (node.el.role != .presentation || node.el.explicitlyFocusable)
        return AccessibilityRoleRules.projectedRole(
            for: node.el, takesFocus: takesFocus, keyboardTarget: keyboardTarget
        )
    }

    /// Resolve against the mounted tree, preserving source bytes and leaving
    /// focus, editor lenses, and the host accessibility cache undisturbed.
    func inspectionName(at index: Int, role: ElementRole? = nil, read: inout ElementNameRead) -> String? {
        let node = flatNodes[index]
        let el = node.el
        guard !el.isSecure, !el.inheritsSecureText else { return nil }
        if let label = AccessibilityNameSource.nonblank(el.a11yLabel) { return label }
        if let selector = el.a11yLabelledBy, !selector.isEmpty,
           let label = inspectionLabelledBy(index, selector: selector, read: &read) {
            return label
        }
        let role = role ?? inspectionRole(at: index)
        let readThrough = role == .listItem && !nodeTakesFocus(el)
            && !el.isFocusSelected && !el.itemSelected
        let spoken = el.hasEditLens ? nil : A11ySpokenText.spokenText(for: el)
        if let words = AccessibilityNameSource.nonblank(spoken) {
            return readThrough ? nil : words
        }
        if let role, spoken == nil, (readThrough || Self.roleNamedByContent(role)),
           let content = inspectionContentWords(index, read: &read) {
            return readThrough ? nil : content
        }
        return AccessibilityNameSource.helpName(help: el.a11yHelp, helpWhenTruncated: el.isHelpWhenTruncated)
    }

    private static func roleNamedByContent(_ role: ElementRole) -> Bool {
        if AccessibilityRoleRules.isNamedByAccessKit(role) { return true }
        switch role {
        case .listItem, .option, .treeItem, .tab, .switchControl, .row, .cell, .gridCell,
             .columnHeader, .rowHeader, .tooltip, .status, .heading, .alert, .menuItemCheckbox, .menuItemRadio:
            return true
        default: return false
        }
    }

    private func inspectionEdges(_ read: inout ElementNameRead) -> AccessibilityTreeEdges {
        if let edges = read.edges { return edges }
        let edges = AccessibilityTreeEdges(count: flatNodes.count) { flatNodes[$0].parentIndex }
        read.edges = edges
        return edges
    }

    private func inspectionSource(_ index: Int) -> AccessibilityNameSource {
        let node = flatNodes[index]
        return AccessibilityNameSource(node.el, securePath: node.el.inheritsSecureText)
    }

    private func inspectionLabelledBy(_ index: Int, selector: String, read: inout ElementNameRead) -> String? {
        let edges = inspectionEdges(&read)
        if read.relations == nil {
            read.relations = AccessibilityKeyIndex(count: flatNodes.count, roots: edges.roots, children: edges.children) {
                (flatNodes[$0].parentIndex, flatNodes[$0].key, flatNodes[$0].path)
            }
        }
        let reference = read.relations?.resolve(selector, from: index, as: .label) { candidate in
            !AccessibilityTreeEdges.hasAncestorOrSelf(
                candidate, count: flatNodes.count, parent: { flatNodes[$0].parentIndex },
                matching: { flatNodes[$0].isHidden || scene.isExiting(flatNodes[$0].nodeId) }
            )
        }
        guard let reference else { return nil }
        return AccessibilityNameSource.nonblank(AccessibilityNameSource.words(
            of: reference, source: inspectionSource, children: edges.children
        ))
    }

    private func inspectionContentWords(_ index: Int, read: inout ElementNameRead) -> String? {
        let edges = inspectionEdges(&read)
        return AccessibilityNameSource.contentWords(of: index, source: inspectionSource, children: edges.children)
    }

    func completeAccessibleName(_ info: inout ElementInfo, read: inout ElementNameRead) {
        guard !info.secure, !info.exiting else {
            info.accessibleName = nil
            return
        }
        // Inline link reports already carry the exact (possibly blank) label.
        guard var i = currentNodeIndex(info.path) else { return }
        if !flatNodes[i].path.utf8.elementsEqual(info.path.utf8) {
            guard let exact = flatNodes.firstIndex(where: { $0.path.utf8.elementsEqual(info.path.utf8) }) else { return }
            i = exact
        }
        if info.editRange != nil, flatNodes[i].el.isSingleLineInput {
            info.singleLineScroll = inputScroll[info.path] ?? 0
        }
        info.accessibleName = inspectionName(at: i, read: &read)
    }
}
