#if DEBUG
import Foundation

/// Emit at most one message for repeated instances of a numbered control.
final class AccessibilityRoleWarnings: @unchecked Sendable {
    static let shared = AccessibilityRoleWarnings()
    static let enabled = ProcessInfo.processInfo.environment["RUNE_A11Y_WARN"] != "0"

    private let lock = NSLock()
    private var reported = Set<TextUTF8Key>()

    func insert(path: String) -> Bool {
        let site = String(decoding: path.utf8.map { (48...57).contains($0) ? 35 : $0 }, as: UTF8.self)
        return lock.withLock { reported.insert(TextUTF8Key(site)).inserted }
    }
}

extension Runtime {
    /// Sample the committed tree without projecting a reader tree or asking
    /// fields for their current values. Labels can refer to a sibling, so
    /// build the relationship index only if such a lookup is needed.
    func warnNamelessControls(_ warnings: AccessibilityRoleWarnings = .shared,
                              write: (String) -> Void = RuneStandardIO.error) {
        var edges: AccessibilityTreeEdges?
        var relations: AccessibilityKeyIndex?
        func tree() -> AccessibilityTreeEdges {
            if let edges { return edges }
            let built = AccessibilityTreeEdges(count: flatNodes.count) { flatNodes[$0].ancestorIndex }
            edges = built
            return built
        }
        func related(_ name: String, owner: Int) -> String? {
            let edges = tree()
            if relations == nil {
                relations = AccessibilityKeyIndex(count: flatNodes.count, roots: edges.roots, children: edges.children) {
                    (flatNodes[$0].ancestorIndex, flatNodes[$0].key, flatNodes[$0].path)
                }
            }
            guard let id = relations?.resolve(name, from: owner, as: .label, usable: {
                !flatNodes[$0].isHidden && !subtreeExiting($0)
            }) else { return nil }
            return AccessibilityNameSource.words(of: id, source: {
                AccessibilityNameSource(flatNodes[$0].el)
            }, children: edges.children)
        }
        for i in flatNodes.indices {
            let node = flatNodes[i]
            guard !node.path.isEmpty, !node.isHidden, !node.effectiveInert else { continue }
            let el = node.el
            let field = el.hasEditLens
            let role = el.a11yRawRole ?? AccessibilityRoleSpec.name(of: el.role)
            guard field || AccessibilityRoleSpec.byName[role]?.warnNameless == true,
                  !el.isA11yHidden, canFocusIndex(i), !subtreeExiting(i),
                  AccessibilityNameSource.nonblank(el.a11yLabel) == nil else { continue }
            if let label = el.a11yLabelledBy, related(label, owner: i) != nil { continue }
            if !field {
                if AccessibilityNameSource.nonblank(A11ySpokenText.spokenText(for: el)) != nil { continue }
                if AccessibilityNameSource.contentWords(of: i, source: {
                    AccessibilityNameSource(flatNodes[$0].el)
                }, children: tree().children) != nil { continue }
            }
            if AccessibilityNameSource.helpName(help: el.a11yHelp, helpWhenTruncated: el.isHelpWhenTruncated) != nil {
                continue
            }
            guard warnings.insert(path: node.path) else { continue }
            let what = field ? "text field" : role
            write("rune: focusable \(what) at \(node.path) has no accessible name. " +
                  "Use El.label or El.labelledBy. Set RUNE_A11Y_WARN=0 to silence debug warnings.\n")
        }
    }
}
#endif
