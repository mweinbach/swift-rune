import Rune

/// Paint shared by search bars, code, logs, markdown and diff views.
public struct FindHighlightColors: Hashable, Sendable {
    public var bg: Color
    public var fg: Color?
    public var ring: TextRing?
    public var currentBg: Color
    public var currentFg: Color?
    public var currentRing: TextRing?

    public init(bg: Color, fg: Color? = nil, ring: TextRing? = nil,
                currentBg: Color, currentFg: Color? = nil, currentRing: TextRing? = nil) {
        self.bg = bg
        self.fg = fg
        self.ring = ring
        self.currentBg = currentBg
        self.currentFg = currentFg
        self.currentRing = currentRing
    }
    public static func fromKit(_ k: Kit) -> Self {
        let warn = k.c.warning.icon
        return Self(
            bg: k.dark ? k.alpha(warn, 0.24) : .oklcha(0.86, 0.15, 85, 0.42),
            currentBg: k.dark ? k.alpha(warn, 0.40) : .oklcha(0.82, 0.17, 75, 0.58),
            currentRing: TextRing(color: k.dark ? warn : .oklch(0.66, 0.16, 70), width: 1)
        )
    }

    public func highlight(_ range: Range<Int>, current: Bool) -> TextHighlight {
        let background = current ? currentBg : bg
        return TextHighlight(range, bg: background, fg: current ? currentFg : fg, ring: current ? currentRing : ring)
    }
    public func matchHighlight(_ range: Range<Int>) -> TextHighlight { highlight(range, current: false) }
    public func currentHighlight(_ range: Range<Int>) -> TextHighlight { highlight(range, current: true) }
}

public extension Kit {
    func findHighlightColors() -> FindHighlightColors { .fromKit(self) }
    func findHighlight(_ range: Range<Int>, current: Bool) -> TextHighlight {
        findHighlightColors().highlight(range, current: current)
    }
}
