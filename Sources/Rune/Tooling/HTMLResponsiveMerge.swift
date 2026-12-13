import Foundation

extension HTMLPageExporter {
    /// A merged node retains indices into the original snapshots. Keeping a
    /// separate slot per width prevents two same-key siblings sharing a rule.
    final class MergedNode {
        let representative: ExportNode
        var found: [Int?]
        var children: [MergedNode] = []

        init(_ node: ExportNode, index: Int, width: Int, widthCount: Int) {
            representative = node
            found = Array(repeating: nil, count: widthCount)
            found[width] = index
        }
    }

    struct FlatNode {
        let depth: Int
        let node: MergedNode
    }

    static func mergeSnapshots(_ widths: [(Float, [ExportNode])]) -> [FlatNode] {
        var roots: [MergedNode] = []
        for (k, item) in widths.enumerated() {
            var incoming: [MergedNode] = []
            var stack: [MergedNode] = []
            for (index, node) in item.1.enumerated() {
                while stack.count > max(0, node.depth) { stack.removeLast() }
                let next = MergedNode(node, index: index, width: k, widthCount: widths.count)
                if let parent = stack.last { parent.children.append(next) }
                else { incoming.append(next) }
                if node.tag != "img" { stack.append(next) }
            }
            roots = mergeSiblings(roots, incoming, width: k)
        }

        var flat: [FlatNode] = []
        var stack = roots.reversed().map { FlatNode(depth: 0, node: $0) }
        while let current = stack.popLast() {
            flat.append(current)
            for child in current.node.children.reversed() {
                stack.append(FlatNode(depth: current.depth + 1, node: child))
            }
        }
        return flat
    }

    private static func mergeSiblings(_ old: [MergedNode], _ incoming: [MergedNode], width: Int) -> [MergedNode] {
        guard !old.isEmpty else { return incoming }
        guard !incoming.isEmpty else { return old }
        let matches = orderedMatches(old, incoming, width: width)
        var children: [MergedNode] = []
        children.reserveCapacity(old.count + incoming.count - matches.count)
        var i = 0
        var j = 0
        for (prior, next) in matches {
            children.append(contentsOf: old[i..<prior])
            children.append(contentsOf: incoming[j..<next])
            let target = old[prior]
            target.found[width] = incoming[next].found[width]
            target.children = mergeSiblings(target.children, incoming[next].children, width: width)
            children.append(target)
            i = prior + 1
            j = next + 1
        }
        children.append(contentsOf: old[i...])
        children.append(contentsOf: incoming[j...])
        return children
    }

    /// Longest common subsequence of compatible siblings via a path-indexed
    /// increasing subsequence. This keeps both document orders without a
    /// quadratic matrix when sibling paths are distinct.
    private static func orderedMatches(
        _ old: [MergedNode], _ incoming: [MergedNode], width: Int
    ) -> [(Int, Int)] {
        var byPath: [String: [Int]] = [:]
        for i in old.indices.reversed() where old[i].found[width] == nil {
            byPath[old[i].representative.path, default: []].append(i)
        }
        var tails: [Int] = []
        var links: [(old: Int, next: Int, previous: Int?)] = []
        for (j, candidate) in incoming.enumerated() {
            let node = candidate.representative
            guard let indices = byPath[node.path] else { continue }
            for i in indices where compatible(old[i].representative, node) {
                var lower = 0
                var upper = tails.count
                while lower < upper {
                    let mid = (lower + upper) / 2
                    if links[tails[mid]].old < i { lower = mid + 1 } else { upper = mid }
                }
                let link = links.count
                links.append((i, j, lower > 0 ? tails[lower - 1] : nil))
                if lower == tails.count { tails.append(link) } else { tails[lower] = link }
            }
        }
        var result: [(Int, Int)] = []
        var current = tails.last
        while let link = current {
            let item = links[link]
            result.append((item.old, item.next))
            current = item.previous
        }
        return result.reversed()
    }

    private static func compatible(_ a: ExportNode, _ b: ExportNode) -> Bool {
        guard a.path.utf8.elementsEqual(b.path.utf8), a.tag == b.tag, a.text == b.text,
              a.inner.utf8.elementsEqual(b.inner.utf8) else { return false }
        if a.attrs.utf8.elementsEqual(b.attrs.utf8) { return true }
        guard a.tag == "img", let left = attributes(a.attrs), let right = attributes(b.attrs) else { return false }
        func stable(_ attr: Attribute) -> Bool {
            attr.name != "width" && attr.name != "height" && attr.name != "loading"
        }
        return left.filter(stable).elementsEqual(right.filter(stable)) {
            $0.name == $1.name && $0.value.utf8.elementsEqual($1.value.utf8)
        }
    }

    private struct Attribute {
        var name: Substring
        var value: Substring
        var range: Range<String.Index>
    }

    /// Parse only the quoted attributes emitted by the HTML exporter. Using
    /// complete names avoids matching "id" inside data-testid or aria text.
    private static func attributes(_ source: String) -> [Attribute]? {
        var attrs: [Attribute] = []
        var cursor = source.startIndex
        while cursor < source.endIndex {
            let start = cursor
            while cursor < source.endIndex, source[cursor] == " " { cursor = source.index(after: cursor) }
            if cursor == source.endIndex { break }
            guard let eq = source[cursor...].range(of: "=\"") else { return nil }
            let name = source[cursor..<eq.lowerBound]
            guard !name.isEmpty && !name.contains(where: \.isWhitespace),
                  let end = source[eq.upperBound...].firstIndex(of: "\"") else { return nil }
            cursor = source.index(after: end)
            attrs.append(Attribute(name: name, value: source[eq.upperBound..<end], range: start..<cursor))
        }
        return attrs
    }

    static func emittedAttributes(
        _ node: MergedNode, widths: [(Float, [ExportNode])], seenIDs: inout Set<String>
    ) -> (text: String, hasSrcSet: Bool) {
        var text = node.representative.attrs
        guard !text.isEmpty, let parsed = attributes(text) else { return (text, false) }
        var removed: [Range<String.Index>] = []
        if widths.count > 1, let id = parsed.first(where: { $0.name == "id" }),
           !seenIDs.insert(String(id.value)).inserted {
            removed.append(id.range)
        }
        if node.representative.tag == "img", let loading = parsed.first(where: { $0.name == "loading" }),
           loading.value == "lazy" {
            for (k, index) in node.found.enumerated() {
                guard let index else { continue }
                let values = attributes(widths[k].1[index].attrs)
                if values?.first(where: { $0.name == "loading" })?.value != "lazy" {
                    removed.append(loading.range)
                    break
                }
            }
        }
        for range in removed.sorted(by: { $0.lowerBound > $1.lowerBound }) { text.removeSubrange(range) }
        return (text, parsed.contains { $0.name == "srcset" })
    }
}
