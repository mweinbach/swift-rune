import RuneMotion

/// The enlarged title and artwork presented by iOS for fixed-size controls.
public struct LargeContentSpec: Sendable, Equatable {
    public let title: String?
    public let icon: IconSource?
    public var isEmpty: Bool { title == nil && icon == nil }

    public init(_ title: String, icon: IconSource? = nil) {
        self.title = title.isEmpty ? nil : title
        self.icon = icon
    }

    public static func fromStatic(_ title: String, icon: IconSource? = nil) -> Self {
        Self(title, icon: icon)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.title ?? "").utf8.elementsEqual((rhs.title ?? "").utf8) && lhs.icon == rhs.icon
    }
}

extension El {
    /// Supplies metadata for the iOS Large Content Viewer. An empty title
    /// without an icon clears the metadata and never allocates a cold record.
    public func largeContent(_ title: String, icon: IconSource? = nil) -> Self {
        var copy = self
        let spec = LargeContentSpec(title, icon: icon)
        if !spec.isEmpty { copy.ensureCold().largeContent = spec }
        else if _cold?.largeContent != nil { copy.ensureCold().largeContent = nil }
        return copy
    }

    public func largeContent(_ title: String, _ icon: IconSource?) -> Self {
        largeContent(title, icon: icon)
    }

    public func largeContentRef() -> LargeContentSpec? { _cold?.largeContent }
}

/// An item resolved from the last presented geometry. A later activation
/// revalidates the node, its ancestors and the current press target.
public struct LargeContentItem: Sendable, Equatable {
    let nodeID: NodeId
    public let path: String
    public let key: String?
    public let spec: LargeContentSpec
    public var title: String? { spec.title }
    public var icon: IconSource? { spec.icon }
}
