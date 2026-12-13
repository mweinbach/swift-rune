import Rune

/// Semantic text ink. Unset roles follow the current palette, including later edits.
public enum TextRole: String, CaseIterable, Hashable, Sendable {
    case meta, link, code, added, removed, error
    public var name: String { rawValue }
}

public struct TextRoles: Sendable, Hashable {
    public var meta: Color?
    public var link: Color?
    public var code: Color?
    public var added: Color?
    public var removed: Color?
    public var error: Color?

    public init(meta: Color? = nil, link: Color? = nil, code: Color? = nil, added: Color? = nil,
                removed: Color? = nil, error: Color? = nil) {
        self.meta = meta
        self.link = link
        self.code = code
        self.added = added
        self.removed = removed
        self.error = error
    }

    public subscript(_ role: TextRole) -> Color? {
        get {
            switch role {
            case .meta: meta
            case .link: link
            case .code: code
            case .added: added
            case .removed: removed
            case .error: error
            }
        }
        set {
            switch role {
            case .meta: meta = newValue
            case .link: link = newValue
            case .code: code = newValue
            case .added: added = newValue
            case .removed: removed = newValue
            case .error: error = newValue
            }
        }
    }
    public func get(_ role: TextRole) -> Color? { self[role] }
    public func with(_ role: TextRole, _ color: Color) -> Self {
        var copy = self
        copy[role] = color
        return copy
    }
    public func resolve(_ role: TextRole, _ palette: Palette) -> Color {
        if let color = self[role] { return color }
        switch role {
        case .meta: return palette.textMuted
        case .link: return palette.textAccent
        case .code: return palette.textBase
        case .added: return palette.success.icon
        case .removed: return palette.danger.icon
        case .error: return palette.danger.fg
        }
    }
}

public extension Kit {
    func roleColor(_ role: TextRole) -> Color { roles.resolve(role, c) }
}
