import Foundation

/// The words an element contributes to a related label or a default button's name.
internal struct AccessibilityNameSource {
    let label: String?
    let text: String?
    let secure: Bool
    let hidden: Bool
    let isListMarker: Bool

    init<State>(_ el: El<State>, securePath: Bool = false) {
        label = el.a11yLabel
        text = !el.hasEditLens ? A11ySpokenText.spokenText(for: el) : nil
        secure = el.isSecure || securePath
        hidden = el.isA11yHidden || el.opacity <= 0.01
        isListMarker = el.a11yRawRole == "list-marker"
    }

    init(_ info: ElementInfo, securePaths: Set<String>) {
        label = info.label
        text = info.a11yInput?.isInput == true ? nil : info.text
        secure = info.secure || securePaths.contains(info.path)
        hidden = info.a11yHidden || info.opacity <= 0.01
        isListMarker = info.a11yInput?.rawRole == "list-marker"
    }

    static func nonblank(_ text: String?) -> String? {
        guard let text, text.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        return text
    }

    /// Tooltip words that can serve as fallback accessible name (AccName 1.2 / HTML `title`, commit 1869b7386):
    /// non-blank `runeHelpWords(help)` when `helpWhenTruncated` is false.
    static func helpName(help: String?, helpWhenTruncated: Bool) -> String? {
        guard !helpWhenTruncated, let help else { return nil }
        let words = runeHelpWords(help)
        return nonblank(words)
    }

    /// Tooltip words that describe an element (commit 1869b7386), omitted when blank, truncation-only
    /// while not cut, or starting with the element's accessible `name`.
    static func helpDescription(help: String?, helpWhenTruncated: Bool, textCut: Bool, name: String?) -> String? {
        if helpWhenTruncated && !textCut { return nil }
        guard let help else { return nil }
        let words = runeHelpWords(help)
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let name {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty && trimmed.hasPrefix(trimmedName) {
                return nil
            }
        }
        return words
    }

    static func words<Node, Children: Sequence>(
        of node: Node, source: (Node) -> Self, children: (Node) -> Children
    ) -> String? where Children.Element == Node {
        let root = source(node)
        guard !root.secure else { return nil }
        if let label = nonblank(root.label) { return label }
        if let text = root.text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        // Upstream caps a composite name at 400 UTF-8 bytes, on a scalar boundary.
        var name = ""
        func append(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !name.isEmpty { name.append(" ") }
            if name.utf8.count + trimmed.utf8.count <= 400 {
                name.append(trimmed)
                return
            }
            for scalar in trimmed.unicodeScalars {
                guard name.utf8.count + scalar.utf8.count <= 400 else { break }
                name.unicodeScalars.append(scalar)
            }
        }
        func visit(_ parent: Node) {
            for child in children(parent) {
                guard name.utf8.count < 400 else { return }
                let part = source(child)
                guard !part.secure, !part.hidden, !part.isListMarker else { continue }
                if let label = nonblank(part.label) {
                    append(label)
                } else {
                    if let text = part.text { append(text) }
                    visit(child)
                }
            }
        }
        visit(node)
        return name.isEmpty ? nil : name
    }

    /// Content name from descendants only (for `a11y_content_name`), skipping list markers, hidden, and secure nodes.
    static func contentWords<Node, Children: Sequence>(
        of node: Node, source: (Node) -> Self, children: (Node) -> Children
    ) -> String? where Children.Element == Node {
        var name = ""
        func append(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !name.isEmpty { name.append(" ") }
            if name.utf8.count + trimmed.utf8.count <= 400 {
                name.append(trimmed)
                return
            }
            for scalar in trimmed.unicodeScalars {
                guard name.utf8.count + scalar.utf8.count <= 400 else { break }
                name.unicodeScalars.append(scalar)
            }
        }
        func visit(_ parent: Node) {
            for child in children(parent) {
                guard name.utf8.count < 400 else { return }
                let part = source(child)
                guard !part.secure, !part.hidden, !part.isListMarker else { continue }
                if let label = nonblank(part.label) {
                    append(label)
                } else {
                    if let text = part.text { append(text) }
                    visit(child)
                }
            }
        }
        visit(node)
        return name.isEmpty ? nil : name
    }

    /// Look for a referenced key inside the nearest common ancestor first, skipping excluded (e.g. exiting) nodes (`#1219`).
    static func relatedIndex<Children: Sequence>(
        _ key: String, from index: Int, parent: (Int) -> Int?, children: (Int) -> Children, keyAt: (Int) -> String?,
        isExcluded: (Int) -> Bool = { _ in false }
    ) -> Int? where Children.Element == Int {
        func find(in scope: Int) -> Int? {
            for child in children(scope) {
                if child != index, !isExcluded(child), matchesAuthoredKey(keyAt(child), key) { return child }
                if !isExcluded(child), let found = find(in: child) { return found }
            }
            return nil
        }
        var scope = parent(index)
        while let ancestor = scope {
            if let found = find(in: ancestor) { return found }
            scope = parent(ancestor)
        }
        return nil
    }

    /// Resolves `El.controls` / `El.owns` target key: own subtree first, then enclosing ancestors,
    /// falling back to the full tree, never resolving to `index` itself or an excluded node (`a11y/node.rs::a11y_related_target`).
    static func relatedTargetIndex<Children: Sequence>(
        _ key: String,
        from index: Int,
        roots: [Int],
        parent: (Int) -> Int?,
        children: (Int) -> Children,
        keyAt: (Int) -> String?,
        isUsable: (Int) -> Bool
    ) -> Int? where Children.Element == Int {
        guard !key.isEmpty else { return nil }
        func find(in scope: Int) -> Int? {
            for child in children(scope) {
                if child != index, matchesAuthoredKey(keyAt(child), key), isUsable(child) {
                    return child
                }
                if let found = find(in: child) { return found }
            }
            return nil
        }
        var scope: Int? = index
        while let current = scope {
            if let found = find(in: current) { return found }
            scope = parent(current)
        }
        for root in roots {
            if root != index, matchesAuthoredKey(keyAt(root), key), isUsable(root) {
                return root
            }
            if let found = find(in: root) { return found }
        }
        return nil
    }
}
