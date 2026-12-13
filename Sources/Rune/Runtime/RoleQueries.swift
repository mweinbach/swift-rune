import Foundation
import RuneMotion

/// Values used by role-based and key-based assistive actions are interchangeable.
public typealias AccessibilityActionData = AccessibilityActionValue

/// A role selector must identify one live accessible target for interaction.
public enum RoleQueryError: Error, Sendable, Equatable, CustomStringConvertible {
    case notFound(role: String, name: String, within: String?)
    case ambiguous(role: String, name: String, within: String?, candidates: [String])
    case notFocusable(role: String, name: String, within: String?, path: String)

    public var description: String {
        func target(_ role: String, _ name: String, _ within: String?) -> String {
            let scope = within.map { " within \(String(reflecting: $0))" } ?? ""
            return "role \(String(reflecting: role)) and accessible name \(String(reflecting: name))\(scope)"
        }
        switch self {
        case let .notFound(role, name, within):
            return "no live element with \(target(role, name, within))"
        case let .ambiguous(role, name, within, candidates):
            return "ambiguous match for \(target(role, name, within)): matched \(candidates.count) elements: [\(candidates.joined(separator: ", "))]"
        case let .notFocusable(role, name, within, path):
            return "element \(String(reflecting: path)) matching \(target(role, name, within)) is not focusable"
        }
    }
}

private struct RoleMatch {
    let index: Int
    let link: Int?
    let path: String
    let key: String?
    let role: String
    let name: String

    var description: String {
        let key = key.map { "key=\(String(reflecting: $0)), " } ?? ""
        return "\(path) (\(key)role=\(String(reflecting: role)), name=\(String(reflecting: name)))"
    }
}

private extension ElementRole {
    /// Include both WAI-ARIA and stable AccessKit spellings. Rune's default
    /// group is not an alias once a node has been promoted to a real control.
    func matchingRole(_ query: String, raw: String, isDefault: Bool = false) -> String? {
        let canonical: String
        let accessKit: String
        switch self {
        case .group where raw == "log" || raw == "feed" || raw == "scrollbar":
            canonical = raw
            accessKit = raw == "scrollbar" ? "scroll-bar" : raw
        case .text where raw == "list-marker": canonical = raw; accessKit = raw
        case .button where isDefault: canonical = "button"; accessKit = "default-button"
        case .text: canonical = "text"; accessKit = "label"
        case .textInput: canonical = "textbox"; accessKit = "text-input"
        case .multilineTextInput, .passwordInput: canonical = "textbox"; accessKit = rawValue
        case .image: canonical = "img"; accessKit = "image"
        case .splitter: canonical = "separator"; accessKit = "splitter"
        case .option: canonical = "option"; accessKit = "list-box-option"
        case .checkbox: canonical = "checkbox"; accessKit = "check-box"
        case .radio: canonical = "radio"; accessKit = "radio-button"
        case .progress: canonical = "progressbar"; accessKit = "progress-indicator"
        case .searchbox: canonical = "searchbox"; accessKit = "search-input"
        case .combobox: canonical = "combobox"; accessKit = "combo-box"
        case .spinbutton: canonical = "spinbutton"; accessKit = "spin-button"
        case .radiogroup: canonical = "radiogroup"; accessKit = "radio-group"
        case .tabList: canonical = "tablist"; accessKit = "tab-list"
        case .tabPanel: canonical = "tabpanel"; accessKit = "tab-panel"
        case .listbox: canonical = "listbox"; accessKit = "list-box"
        case .listItem: canonical = "listitem"; accessKit = "list-item"
        case .treeItem: canonical = "treeitem"; accessKit = "tree-item"
        case .treeGrid: canonical = "treegrid"; accessKit = "tree-grid"
        case .menuBar: canonical = "menubar"; accessKit = "menu-bar"
        case .menuItem: canonical = "menuitem"; accessKit = "menu-item"
        case .alertDialog: canonical = "alertdialog"; accessKit = "alert-dialog"
        case .rowGroup: canonical = "rowgroup"; accessKit = "row-group"
        case .rowHeader: canonical = "rowheader"; accessKit = "row-header"
        case .columnHeader: canonical = "columnheader"; accessKit = "column-header"
        case .gridCell: canonical = "gridcell"; accessKit = "grid-cell"
        case .contentInfo: canonical = "contentinfo"; accessKit = "content-info"
        default: canonical = AccessibilityRoleSpec.name(of: self); accessKit = rawValue
        }
        if query == canonical || query == accessKit { return canonical }
        return (raw != "group" || canonical == "group") && query == raw ? canonical : nil
    }
}

extension Runtime {
    private func roleMatches(within: String?, role: String, name: String) -> [RoleMatch] {
        let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !trimmed.isEmpty else { return [] }
        let query = String(decoding: trimmed.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
        let scope = within.flatMap(liveNamedIndex)
        if within != nil && scope == nil { return [] }

        let mask = a11yVisibleMask { scene.isExiting($0) }
        var names = ElementNameRead()
        var found: [RoleMatch] = []
        for i in flatNodes.indices {
            if let mask, !mask[i] { continue }
            let node = flatNodes[i]
            if let scope, !AccessibilityTreeEdges.hasAncestorOrSelf(
                i, count: flatNodes.count, parent: { flatNodes[$0].parentIndex }, matching: { $0 == scope }
            ) { continue }
            guard scene.contains(node.nodeId), !subtreeExiting(i),
                  !node.el.isSecure, !node.el.inheritsSecureText,
                  !AccessibilityTreeEdges.hasAncestorOrSelf(
                    i, count: flatNodes.count, parent: { flatNodes[$0].parentIndex },
                    matching: { j in
                        let ancestor = flatNodes[j]
                        return ancestor.isHidden || ancestor.el.isA11yHidden || ancestor.el.opacity <= 0.01
                            || ancestor.el.isSecure || !scene.contains(ancestor.nodeId)
                    }
                  ) else { continue }
            if let resolved = inspectionRole(at: i),
               let canonical = resolved.matchingRole(
                query, raw: node.el.a11yRawRole ?? node.el.role.rawValue, isDefault: node.el.isDefaultButton
               ), let candidate = inspectionName(at: i, role: resolved, read: &names),
               candidate.utf8.elementsEqual(name.utf8) {
                found.append(RoleMatch(index: i, link: nil, path: node.path, key: node.key,
                                       role: canonical, name: candidate))
            }
            for (k, link) in node.el.textLinks.enumerated() {
                let mapped = AccessibilityRoleRules.projectedRole(
                    link.role, keyed: true, labelled: true, pressable: true, takesFocus: true,
                    keyboardTarget: true, input: false, modal: false, scrolls: false, hasText: true, hasImage: false
                ) ?? .link
                guard let canonical = mapped.matchingRole(query, raw: link.role.rawValue) else { continue }
                let label = link.label ?? A11ySpokenText.spokenSlice(for: node.el, range: link.byteRange)
                guard label.utf8.elementsEqual(name.utf8), inlineLinkRect(at: i, linkIndex: k) != nil else { continue }
                found.append(RoleMatch(index: i, link: k, path: "\(node.path)#link-\(k)",
                                       key: link.id.isEmpty ? nil : link.id, role: canonical, name: label))
            }
        }
        return found
    }

    private func uniqueRoleMatch(_ scope: String?, _ role: String, _ name: String) throws(RoleQueryError) -> RoleMatch {
        let candidates = roleMatches(within: scope, role: role, name: name)
        guard let result = candidates.first else { throw .notFound(role: role, name: name, within: scope) }
        guard candidates.count == 1 else {
            throw .ambiguous(role: role, name: name, within: scope, candidates: candidates.map(\.description))
        }
        return result
    }

    private func matchingElements(_ scope: String?, _ role: String, _ name: String) -> [ElementInfo] {
        let matches = roleMatches(within: scope, role: role, name: name)
        guard !matches.isEmpty else { return [] }
        let all = elements()
        var wanted = Set(matches.map { TextUTF8Key($0.path) })
        var indices: [TextUTF8Key: Int] = [:]
        for i in all.indices where !all[i].exiting {
            let key = TextUTF8Key(all[i].path)
            if wanted.remove(key) != nil { indices[key] = i }
            if wanted.isEmpty { break }
        }
        return matches.compactMap { match in indices[TextUTF8Key(match.path)].map { all[$0] } }
    }

    private func matchingElement(_ scope: String?, _ role: String, _ name: String) throws(RoleQueryError) -> ElementInfo {
        let match = try uniqueRoleMatch(scope, role, name)
        guard let result = elements().first(where: { !$0.exiting && $0.path.utf8.elementsEqual(match.path.utf8) })
        else { throw .notFound(role: role, name: name, within: scope) }
        return result
    }

    private func clickRole(_ scope: String?, _ role: String, _ name: String) throws(ClickError) {
        settleAll()
        _ = frame(at: currentTime + 1.0 / 60)
        syncRetainedHitsForInput()
        let within = scope.map { " within=\(String(reflecting: $0))" } ?? ""
        let selector = "role=\(String(reflecting: role)) name=\(String(reflecting: name))\(within)"
        let match: RoleMatch
        do {
            match = try uniqueRoleMatch(scope, role, name)
        } catch .ambiguous(_, _, _, let candidates) {
            throw .ambiguous(selector: selector, candidates: candidates)
        } catch {
            throw .notFound(key: selector)
        }
        let rect: MotionRect?
        if let link = match.link { rect = inlineLinkRect(at: match.index, linkIndex: link) }
        else { rect = presentedRectByPath[match.path] ?? drawnRectByPath[match.path] }
        guard let rect else { throw .notFound(key: selector) }
        try clickSettledPoint(clickPointInNode(selector, index: match.index, rect: rect))
    }

    private func focusRole(_ scope: String?, _ role: String, _ name: String) throws(RoleQueryError) {
        settleAll()
        _ = frame(at: currentTime + 1.0 / 60)
        let match = try uniqueRoleMatch(scope, role, name)
        guard canFocusIndex(match.index), a11yAllowed(match.index),
              accessibilityAction(match.path, .focus, at: currentTime) else {
            throw .notFocusable(role: role, name: name, within: scope, path: match.path)
        }
        _ = frame(at: currentTime + 1.0 / 60)
    }
}

public extension Runtime {
    /// Live elements in tree order. Names match exactly, including whitespace and UTF-8 spelling.
    func findAllByRole(_ role: String, name: String) -> [ElementInfo] {
        matchingElements(nil, role, name)
    }

    /// Search the live keyed scope and its descendants, including visible inline links.
    func findAllByRoleIn(_ within: String, role: String, name: String) -> [ElementInfo] {
        matchingElements(within, role, name)
    }

    func findByRole(_ role: String, name: String) throws(RoleQueryError) -> ElementInfo {
        try matchingElement(nil, role, name)
    }

    func findByRoleIn(_ within: String, role: String, name: String) throws(RoleQueryError) -> ElementInfo {
        try matchingElement(within, role, name)
    }

    func tryClickByRole(_ role: String, name: String) throws(ClickError) {
        try clickRole(nil, role, name)
    }

    func tryClickByRoleIn(_ within: String, role: String, name: String) throws(ClickError) {
        try clickRole(within, role, name)
    }

    func clickByRole(_ role: String, name: String, file: StaticString = #fileID, line: UInt = #line) {
        do { try tryClickByRole(role, name: name) }
        catch { preconditionFailure(error.description, file: file, line: line) }
    }

    func clickByRoleIn(_ within: String, role: String, name: String, file: StaticString = #fileID, line: UInt = #line) {
        do { try tryClickByRoleIn(within, role: role, name: name) }
        catch { preconditionFailure(error.description, file: file, line: line) }
    }

    func tryFocusByRole(_ role: String, name: String) throws(RoleQueryError) {
        try focusRole(nil, role, name)
    }

    func tryFocusByRoleIn(_ within: String, role: String, name: String) throws(RoleQueryError) {
        try focusRole(within, role, name)
    }

    func focusByRole(_ role: String, name: String, file: StaticString = #fileID, line: UInt = #line) {
        do { try tryFocusByRole(role, name: name) }
        catch { preconditionFailure(error.description, file: file, line: line) }
    }

    func focusByRoleIn(_ within: String, role: String, name: String, file: StaticString = #fileID, line: UInt = #line) {
        do { try tryFocusByRoleIn(within, role: role, name: name) }
        catch { preconditionFailure(error.description, file: file, line: line) }
    }

    /// Returns false when the unique match does not support the requested action.
    @discardableResult
    func accessibilityActionByRole(_ role: String, name: String, action: AccessibilityAction,
                                   data: AccessibilityActionData? = nil) throws(RoleQueryError) -> Bool {
        let match = try uniqueRoleMatch(nil, role, name)
        return accessibilityAction(match.path, action, value: data, at: currentTime)
    }

    @discardableResult
    func accessibilityActionByRoleIn(_ within: String, role: String, name: String, action: AccessibilityAction,
                                     data: AccessibilityActionData? = nil) throws(RoleQueryError) -> Bool {
        let match = try uniqueRoleMatch(within, role, name)
        return accessibilityAction(match.path, action, value: data, at: currentTime)
    }
}
