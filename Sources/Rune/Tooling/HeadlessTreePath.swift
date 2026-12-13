import Foundation

/// Encode one authored key as a Rust-compatible trace segment. An empty
/// key, a slash or a reserved index or portal spelling requires escaping.
public func pathSegment(_ key: String) -> String {
    guard key.isEmpty || key.utf8.contains(47) || key.utf8.starts(with: "#!".utf8)
            || InteractionNames.decodeKeySegment(key[...]) == nil else { return key }
    // A slash followed by a combining mark is one Swift Character.
    // Escape the delimiter byte even when it is part of a grapheme.
    var bytes = Array("#!".utf8)
    bytes.reserveCapacity(key.utf8.count + 2)
    for b in key.utf8 {
        switch b {
        case 47: bytes.append(contentsOf: "%2F".utf8)
        case 37: bytes.append(contentsOf: "%25".utf8)
        default: bytes.append(b)
        }
    }
    return String(decoding: bytes, as: UTF8.self)
}

/// Append an authored child key to a canonical trace path.
public func childPath(_ parent: String, _ key: String) -> String {
    let child = pathSegment(key)
    return parent.isEmpty ? child : parent + "/" + child
}

/// Serialized paths from upstream's runtime/commit/path.rs. Swift's
/// dispatch and focus paths keep their own spelling. Always take the
/// author's key from the node: it may itself contain one or more slashes.
enum HeadlessTreePath {
    /// Compare the decoded keys from the leaf up (runtime/commit/path.rs).
    /// A slash inside an authored key is data. Only a nil key represents a
    /// structural segment here, even when the authored bytes begin with #.
    static func matches<Node>(
        selector: String, key: String, ancestor: Int?, nodes: [Node],
        keyOf: (Node) -> String?, parentOf: (Node) -> Int?
    ) -> Bool {
        guard !selector.isEmpty else { return false }
        var rest = selector.utf8[...]
        var segment = key
        var parent = ancestor
        while true {
            let bytes = segment.utf8
            guard rest.suffix(bytes.count).elementsEqual(bytes) else { return false }
            rest = rest.dropLast(bytes.count)
            if rest.isEmpty { return true }
            guard rest.last == 0x2f else { return false }
            rest = rest.dropLast()
            var next: String?
            while let i = parent, nodes.indices.contains(i) {
                parent = parentOf(nodes[i])
                if let name = keyOf(nodes[i]) {
                    next = name
                    break
                }
            }
            guard let name = next else { return false }
            segment = name
        }
    }

    /// Exact trace paths are a fallback so existing author-key and Swift
    /// path lookups keep their precedence, including ambiguous literal keys.
    static func index(
        of selector: String, in elements: [ElementInfo],
        keyOf: (ElementInfo) -> String? = { $0.key },
        accepting: (Int) -> Bool = { _ in true }
    ) -> Int? {
        guard selector.utf8.first == 35 || selector.utf8.contains(47) else { return nil }
        let paths = paths(elements, keyOf: keyOf)
        return elements.indices.first {
            !elements[$0].exiting && paths[$0].utf8.elementsEqual(selector.utf8) && accepting($0)
        }
    }

    /// Only a mounted portal root has a synthetic slot. An ordinary
    /// author key can itself contain "/#p/", even under an overlay host.
    private static func portal(_ e: ElementInfo) -> (owner: String, slot: String)? {
        guard e.isPortalRoot else { return nil }
        let bytes = e.path.utf8
        guard let slash = bytes.lastIndex(of: 47),
              let start = bytes[..<slash].lastIndex(of: 47) else { return nil }
        let slot = bytes[bytes.index(after: start)..<slash]
        guard slot.starts(with: "#p".utf8), slot.dropFirst(2).allSatisfy({ (48...57).contains($0) }) else {
            return nil
        }
        return (String(decoding: bytes[..<start], as: UTF8.self), String(decoding: slot, as: UTF8.self))
    }

    static func paths(_ elements: [ElementInfo], keyOf: (ElementInfo) -> String? = { $0.key }) -> [String] {
        var names = Array(repeating: "", count: elements.count)
        var owners: [TextUTF8Key: Int]?
        var pending: [(Int, String)] = []
        var positions: [Int]?
        for start in elements.indices where names[start].isEmpty {
            // An overlay host can precede its owner. Resolve that chain
            // iteratively, then reuse each prefix for later descendants.
            var cursor: Int? = start
            var path = ""
            while let i = cursor, pending.count < elements.count {
                if !names[i].isEmpty { path = names[i]; break }
                let e = elements[i]
                var part: String
                if let key = keyOf(e) {
                    part = pathSegment(key)
                } else if e.key != nil {
                    // A Swift-only key hides the authored index in e.path.
                    // Derive all sibling positions once, only for these trees.
                    if positions == nil {
                        var next: [Int: Int] = [:]
                        positions = elements.map { item in
                            let parent = item.parentIndex ?? -1
                            let index = next[parent, default: 0]
                            next[parent] = index + 1
                            return index
                        }
                    }
                    part = "#\(positions![i])"
                } else {
                    part = "#" + (e.path.split(separator: "/").last ?? "0")
                }
                cursor = e.parentIndex.flatMap { $0 >= 0 && $0 < i ? $0 : nil }
                if let portal = portal(e) {
                    if owners == nil {
                        owners = Dictionary(elements.indices.map { (TextUTF8Key(elements[$0].path), $0) },
                                            uniquingKeysWith: { first, _ in first })
                    }
                    cursor = owners?[TextUTF8Key(portal.owner)]
                    part = portal.slot + "/" + part
                }
                pending.append((i, part))
            }
            while let (i, part) = pending.popLast() {
                if !path.isEmpty { path += "/" }
                path += part
                names[i] = path
            }
        }
        return names
    }
}

extension Runtime {
    /// Match a portable selector or a full escaped trace path. The layout
    /// index is only consulted on a miss in the native key space.
    func findTraceElement(
        _ key: String, in elements: [ElementInfo], accepting: (Int) -> Bool = { _ in true }
    ) -> ElementInfo? {
        if let i = HeadlessTreePath.index(of: key, in: elements, accepting: accepting) { return elements[i] }
        guard layoutObservers.hasTraceKeys else { return nil }
        func traceKey(_ element: ElementInfo) -> String? {
            guard let index = nodeByPath[element.path] else { return element.key }
            return flatNodes[index].el.reportedKey(element.key)
        }
        // Search the same reported snapshot as the caller. In particular,
        // an offstage alias must not mask a matching control on the stage.
        for i in elements.indices where !elements[i].exiting {
            let item = elements[i]
            if let name = traceKey(item),
               HeadlessTreePath.matches(selector: key, key: name, ancestor: item.parentIndex,
                                      nodes: elements, keyOf: traceKey, parentOf: { $0.parentIndex }),
               accepting(i) { return item }
        }
        return HeadlessTreePath.index(of: key, in: elements, keyOf: traceKey, accepting: accepting)
            .map { elements[$0] }
    }
}

extension Runtime {
    /// Rust promotes press handlers into tab stops only with web focus.
    /// Swift also permits implicit keyboard activation in native views.
    func traceCanFocus(_ index: Int, role: String) -> Bool {
        let node = flatNodes[index]
        let el = node.el
        guard !el.focusOptOut && !node.effectiveInert && !el.a11yDisabled else { return false }
        if !el.explicitlyFocusable && !el.hasEditAccess && !el.isCaretBrowsingHost &&
            el._cold?.nativeView?.takesTabFocus != true {
            guard cxSettings.viewDefaults.webFocus, el.handlers.onPress != nil else { return false }
            switch role {
            case "button", "checkbox", "combobox", "gridcell", "link", "radio", "switch", "tab", "treeitem":
                break
            default:
                return false
            }
        }
        // The trace treats every positive authored opacity as visible.
        return node.targetRect.width > 0 && node.targetRect.height > 0 &&
            !subtreeExiting(index) && focusPathEnabled(index, minimumOpacity: 0)
    }
}
