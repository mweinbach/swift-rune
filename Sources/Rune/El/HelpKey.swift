/// Keycap chip rendered inside a tooltip help footer (`rune::HelpKey`).
public struct HelpKey: Sendable, Equatable, Hashable {
    public var label: String
    public var icon: SVGIcon?
    public var iconSize: Float?

    public init(label: String, icon: SVGIcon? = nil, iconSize: Float? = nil) {
        self.label = label
        self.icon = icon
        self.iconSize = icon == nil ? nil : iconSize.map { $0.isFinite ? max(0, $0) : 0 }
    }

    public static func text(_ label: String) -> HelpKey { HelpKey(label: label) }
    public static func icon(_ icon: SVGIcon, label: String, size: Float? = nil) -> HelpKey {
        HelpKey(label: label, icon: icon, iconSize: size)
    }
    public static func cmd() -> HelpKey { .icon(cmdIcon, label: "⌘") }
    public static func shift() -> HelpKey { .icon(shiftIcon, label: "⇧") }
    public static func option() -> HelpKey { .icon(optionIcon, label: "⌥") }
    public static func ctrl() -> HelpKey { .icon(ctrlIcon, label: "⌃") }

    public func label(_ text: String) -> Self {
        var copy = self
        copy.label = text
        return copy
    }

    public func size(_ points: Float) -> Self {
        guard icon != nil else { return self }
        var copy = self
        copy.iconSize = points.isFinite ? max(0, points) : 0
        return copy
    }

    /// Suitable as the resolver passed to HelpLook.keycapIcon for keycaps
    /// built from ordinary shortcut strings.
    public static func modifierIcon(_ label: String) -> SVGIcon? {
        switch label {
        case "⌘": return cmdIcon
        case "⇧": return shiftIcon
        case "⌥": return optionIcon
        case "⌃": return ctrlIcon
        default: return nil
        }
    }

    private static let cmdIcon = SVGIcon(viewBox: 16, body: #"<path d="M6 4A2 2 0 1 0 4 6H12A2 2 0 1 0 10 4V12A2 2 0 1 0 12 10H4A2 2 0 1 0 6 12Z" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>"#)
    private static let shiftIcon = SVGIcon(viewBox: 16, body: #"<path d="M8 2.5L2.5 8.5H5.5V13.5H10.5V8.5H13.5Z" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>"#)
    private static let optionIcon = SVGIcon(viewBox: 16, body: #"<path d="M2 4H5.5L10.5 12H14M9.5 4H14" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>"#)
    private static let ctrlIcon = SVGIcon(viewBox: 16, body: #"<path d="M3 10.5L8 5L13 10.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>"#)
}

final class HelpKeyIconResolver: Equatable, Sendable {
    let resolve: @Sendable (String) -> SVGIcon?
    init(_ resolve: @escaping @Sendable (String) -> SVGIcon?) { self.resolve = resolve }
    static func == (lhs: HelpKeyIconResolver, rhs: HelpKeyIconResolver) -> Bool { lhs === rhs }
}
