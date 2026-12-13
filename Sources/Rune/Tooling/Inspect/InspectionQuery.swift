#if !os(WASI)
import Foundation

extension InspectionWait {
    /// Frame zero can satisfy a pure frame predicate. Element and idle
    /// predicates need a presented frame and all active predicates must match.
    func matches<State>(_ runtime: Runtime<State>, frame presented: UInt64, idle hostIdle: Bool) -> Bool {
        if let frame, frame > presented { return false }
        if presented == 0 && (key != nil || text != nil || idle) { return false }
        if idle && !hostIdle { return false }
        if let key, runtime.element(byKey: key)?.exiting != false { return false }
        if let text {
            return runtime.elements().contains { element in
                guard !element.exiting, !element.secure, !runtime.elementIsSecure(element.path) else { return false }
                return element.text?.utf8.contains(text.utf8) == true ||
                    element.label?.utf8.contains(text.utf8) == true
            }
        }
        return true
    }
}

extension InspectionQuery {
    private func matches(_ element: ElementInfo, selector: String) -> Bool {
        if matchesAuthoredKey(element.key, selector) || TextUTF8Key.equalBytes(element.path, selector) {
            return true
        }
        let suffix = selector.utf8
        let path = element.path.utf8
        return path.dropLast(suffix.count).last == 0x2f &&
            path.suffix(suffix.count).elementsEqual(suffix)
    }

    func evaluate<State>(_ runtime: Runtime<State>, window: String, frame: UInt64) -> InspectionObject {
        let elements = runtime.elements()
        let ancestors: [String] = within.map { name in
            elements.compactMap { !$0.exiting && matches($0, selector: name) ? $0.path : nil }
        } ?? []
        // Rust's eq_ignore_ascii_case folds A–Z only. Custom roles may
        // contain UTF-8 and retain their original byte spelling.
        func asciiLower(_ byte: UInt8) -> UInt8 {
            (65...90).contains(byte) ? byte + 32 : byte
        }
        let roleFilter = role?.utf8.map(asciiLower)
        var total = 0
        var chosen: InspectionObject?
        var candidates: [InspectionObject] = []
        for el in elements {
            if el.exiting { continue }
            if within != nil && !ancestors.contains(where: {
                let bytes = el.path.utf8, ancestor = $0.utf8
                guard bytes.starts(with: ancestor) else { return false }
                let rest = bytes.dropFirst(ancestor.count)
                return rest.isEmpty || rest.first == 0x2f
            }) { continue }
            if let roleFilter {
                guard el.roleName.utf8.lazy.map(asciiLower).elementsEqual(roleFilter)
                    || (el.authoredRole == nil && el.role.rawValue.utf8.lazy.map(asciiLower).elementsEqual(roleFilter))
                    else { continue }
            }
            if let key, !matches(el, selector: key) { continue }
            if let testID, !matchesAuthoredKey(el.testId, testID) { continue }
            let secure = el.secure || runtime.elementIsSecure(el.path)
            if let label, secure || el.label?.utf8.contains(label.utf8) != true { continue }
            if let text, secure || el.text?.utf8.contains(text.utf8) != true { continue }
            let index = total
            total += 1
            // nth is an index in the complete match set, independent of the
            // candidate display limit, and can intentionally select past it.
            let selected = nth.map { $0 == UInt64(index) } ?? (index == 0)
            let include = index < min(max(1, limit), 100)
            guard include || selected else { continue }
            var row: InspectionObject = [
                "path": el.path, "role": el.roleName, "rect": el.rect.map { (Double($0) * 100).rounded() / 100 },
                "focusable": el.focusable, "focused": el.focused, "inert": el.inert, "secure": secure,
            ]
            row["key"] = el.key
            row["testId"] = el.testId
            if !secure {
                row["label"] = el.label
                row["text"] = el.text
            }
            if selected { chosen = row }
            if include { candidates.append(row) }
        }
        let ambiguous = nth == nil && total > 1
        if ambiguous { chosen = nil }
        return [
            "frame": frame, "revision": runtime.commitCount, "window": window, "total": total,
            "matched": chosen != nil, "ambiguous": ambiguous, "match": chosen as Any, "candidates": candidates,
        ]
    }
}
#endif
