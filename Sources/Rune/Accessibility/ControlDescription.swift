import Foundation

public extension El {
    /// Append a description to the control inside a styled wrapper. Decorative
    /// siblings are skipped. A composite with multiple inputs keeps the description
    /// on its own accessible node so no individual input acquires a sibling's error.
    consuming func appendControlDescription(_ text: String) -> Self {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return self }
        var copy = self
        copy.appendControlDescriptionInPlace(text)
        return copy
    }

    private var opaqueControl: Bool {
        memoLayoutChildren != nil || memoRegionReused || memoRegionEnvHash != 0
    }

    /// Stop searching as soon as there is a second eligible input.
    private func findControlInput(path: inout [Int], found: inout [Int]?) -> Bool {
        if isA11yHidden || opaqueControl { return true }
        if handlers.editLens != nil {
            guard found == nil else { return false }
            found = path
            return true
        }
        for index in children.indices {
            path.append(index)
            let unique = children[index].findControlInput(path: &path, found: &found)
            path.removeLast()
            if !unique { return false }
        }
        return true
    }

    private mutating func appendControlDescriptionInPlace(_ extra: String) {
        if !opaqueControl && handlers.editLens == nil {
            if role == .textInput || role == .searchbox {
                var path: [Int] = []
                var input: [Int]?
                if findControlInput(path: &path, found: &input), let input {
                    appendDescription(extra, at: input[...])
                    return
                }
            } else if role == .group && !a11yExplicitGroup && (a11yRawRole ?? "group") == "group"
                        && (a11yLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !focusable && handlers.onPress == nil && a11yDescription == nil && a11yDescribedBy == nil {
                let nodes = children
                var visible = nodes.indices.lazy.filter { !nodes[$0].isA11yHidden }.makeIterator()
                if let index = visible.next(), visible.next() == nil,
                   ![ElementRole.text, .icon, .image].contains(children[index].role) {
                    children[index].appendControlDescriptionInPlace(extra)
                    return
                }
            }
        }
        appendDescription(extra, at: [])
    }

    private mutating func appendDescription(_ extra: String, at path: ArraySlice<Int>) {
        if let index = path.first {
            children[index].appendDescription(extra, at: path.dropFirst())
        } else if let current = a11yDescription, !current.isEmpty {
            guard !current.utf8.elementsEqual(extra.utf8) else { return }
            let separator = current.last.map { ".!?".contains($0) } == true ? " " : ". "
            a11yDescription = current + separator + extra
        } else {
            a11yDescription = extra
        }
    }
}
