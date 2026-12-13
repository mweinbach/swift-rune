extension ScrollRevealRequest {
    public static func centerUnlessVisible(scope: String?, key: String, animated: Bool = true) -> Self {
        .init(scope: scope, key: key, center: true, unlessVisible: true, animated: animated)
    }

    public static func centerHighlight(
        scope: String?, row: String, highlight: String, unlessVisible: Bool = false, animated: Bool = true
    ) -> Self {
        .init(scope: scope, key: row, highlight: highlight, center: true,
              unlessVisible: unlessVisible, animated: animated)
    }
}

extension Tx {
    /// Centers a hidden row or mark, leaving a fully visible match in place.
    public mutating func scrollCenterUnlessVisibleIn(_ scope: String, _ key: String) {
        scrollRevealRequests.append(.centerUnlessVisible(scope: scope, key: key))
    }

    public mutating func scrollCenterUnlessVisibleInInstant(_ scope: String, _ key: String) {
        scrollRevealRequests.append(.centerUnlessVisible(scope: scope, key: key, animated: false))
    }

    /// Mounts the named row, then centers a text highlight anywhere in its subtree.
    /// A missing highlight falls back to the row. Row keys can contain literal slashes.
    public mutating func scrollCenterHighlightIn(_ scope: String, _ row: String, _ highlight: String) {
        scrollRevealRequests.append(.centerHighlight(scope: scope, row: row, highlight: highlight))
    }

    public mutating func scrollCenterHighlightInInstant(_ scope: String, _ row: String, _ highlight: String) {
        scrollRevealRequests.append(.centerHighlight(scope: scope, row: row, highlight: highlight, animated: false))
    }

    public mutating func scrollCenterHighlightUnlessVisibleIn(_ scope: String, _ row: String, _ highlight: String) {
        scrollRevealRequests.append(.centerHighlight(scope: scope, row: row, highlight: highlight, unlessVisible: true))
    }

    public mutating func scrollCenterHighlightUnlessVisibleInInstant(_ scope: String, _ row: String, _ highlight: String) {
        scrollRevealRequests.append(.centerHighlight(scope: scope, row: row, highlight: highlight,
                                                     unlessVisible: true, animated: false))
    }
}
