import Foundation

/// Resolution order for offscreen rows. A later list's scoped row beats
/// the descendant of an earlier row named after the list. Within a row
/// selector the longest matching authored key wins, even across slashes.
internal struct VirtualRowSelector {
    enum Match: CaseIterable { case direct, scopedDescendant, descendant }
    let key: String
    let separators: [String.Index]

    init(_ key: String) {
        self.key = key
        separators = key.utf8.indices.reversed().filter { key.utf8[$0] == 0x2F }
    }

    /// Rust paths use #! to escape reserved key segments. The Swift path
    /// encoder additionally preserves distinct, canonically equivalent keys.
    static func decodedSegment(_ raw: Substring) -> String {
        if raw.utf8.starts(with: "#!".utf8), let key = InteractionNames.decodeKeySegment(raw) {
            return key
        }
        return VirtualRowKeyEncoding.authoredComponent(raw)
    }

    static func decodedPath(_ key: String) -> String {
        guard key.utf8.contains(35) || key.contains(VirtualRowKeyEncoding.marker) else { return key }
        return VirtualRowKeyEncoding.components(key, omittingEmpty: false).map(decodedSegment).joined(separator: "/")
    }

    private func listMatches(_ path: String, prefix: Substring) -> Bool {
        guard !prefix.isEmpty else { return false }
        let scope = Self.decodedPath(String(prefix))
        if selectsElementSelector(scope, path: path, key: nil) { return true }
        if path.utf8.elementsEqual(scope.utf8) || path.utf8.suffix(scope.utf8.count + 1).elementsEqual(("/" + scope).utf8) {
            return true
        }
        guard let last = VirtualRowKeyEncoding.components(path).last, last.first == "@" else { return false }
        return matchesAuthoredKey(VirtualRowKeyEncoding.authoredComponent(last.dropFirst()), scope)
    }

    func row(in places: VirtualRowPlaces<String>, path: String, match: Match) -> Int? {
        guard !key.isEmpty else { return nil }
        func index(_ part: Substring) -> Int? {
            if let row = places.index(ofAuthoredKey: String(part)) { return row }
            guard part.utf8.starts(with: "#!".utf8) || part.hasPrefix(VirtualRowKeyEncoding.marker) else { return nil }
            return places.index(ofAuthoredKey: Self.decodedSegment(part))
        }
        switch match {
        case .direct:
            if let row = places.index(ofAuthoredKey: key) { return row }
            if let target = places.row(containing: key, below: path) { return target.rowIndex }
            for slash in separators where listMatches(path, prefix: key[..<slash]) {
                if let row = index(key[key.utf8.index(after: slash)...]) { return row }
            }
        case .scopedDescendant:
            for slash in separators.dropFirst() where listMatches(path, prefix: key[..<slash]) {
                let start = key.utf8.index(after: slash)
                for end in separators.prefix(while: { $0 > start }) {
                    if let row = index(key[start..<end]) { return row }
                }
            }
        case .descendant:
            for end in separators {
                if let row = index(key[..<end]) { return row }
            }
        }
        return nil
    }

    func row(in places: VirtualRowPlaces<String>, path: String) -> Int? {
        for match in Match.allCases {
            if let row = row(in: places, path: path, match: match) { return row }
        }
        return nil
    }
}

extension Runtime {
    /// Traverse lists in tree order within each rank. The selector and the
    /// ancestor scope are independent (including for a nested viewport).
    internal func resolveVirtualRow(key: String, scope: String?, horizontal: Bool = false) -> (list: Int, row: Int)? {
        guard !virtualLists.isEmpty, !key.isEmpty else { return nil }
        let selector = VirtualRowSelector(key)
        for rank in VirtualRowSelector.Match.allCases {
            if rank != .direct && selector.separators.isEmpty { break }
            for node in flatNodes {
                guard let list = virtualLists[node.path], list.axis.horizontal == horizontal,
                      Self.inScrollRevealScope(scope, path: node.path),
                      Self.inScrollRevealScope(scope, path: list.scrollPath),
                      !subtreeExiting(node.index) else { continue }
                if list.axis.isGrid,
                   let tile = selector.row(in: list.axis.gridTiles, path: node.path, match: rank) {
                    return (node.index, list.axis.row(of: tile))
                }
                if let row = selector.row(in: list.rowPlaces, path: node.path, match: rank) {
                    return (node.index, row)
                }
            }
        }
        return nil
    }
}
