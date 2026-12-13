import Foundation
import Rune

/// Shared list navigation helpers (`rune_kit::list_nav`).
public enum KitListNav {
    /// Seconds of pause after which typing starts a new type-ahead prefix (AppKit's type select,
    /// `list_nav::TYPE_PAUSE`).
    public static let typePause: Double = 1.0

    /// Rows a Page Up / Page Down jumps across in a viewport of `viewport` points with `rowHeight`
    /// rows: one less than a full screen so context stays visible, and at least one
    /// (`list_nav::page_size`).
    public static func pageSize(viewport: Float, rowHeight: Float) -> Int {
        let rows = (viewport / max(rowHeight, 1.0)).rounded(.down)
        guard rows > 1 else { return 1 }
        return rows >= Float(Int.max) ? Int.max - 1 : Int(rows) - 1
    }

    /// Returns true when modifiers do not carry Alt, non-command Ctrl, or non-command Logo
    /// (`list_nav::allows_list_mods`).
    public static func allowsListMods(_ m: Mods) -> Bool {
        !(m.alt || (m.ctrl && !m.cmd) || (m.logo && !m.cmd))
    }

    /// The row index typing `prefix` jumps to: the next item whose label starts with everything
    /// typed since the last pause, and the same letter repeated cycles through items starting with
    /// it (`list_nav::type_select`).
    public static func typeSelect(prefix: String, at: Int?, len: Int, labelAt: (Int) -> String) -> Int? {
        kitTypeSelect(prefix: prefix, at: at, len: len, labelAt: labelAt)
    }

    internal static func lowercase(_ text: String) -> String {
        text.unicodeScalars.contains("Σ")
            ? TextCaseMapping(source: text, textCase: .lowercase).displayed
            : text.lowercased()
    }

    /// Compare lowercase Unicode scalars without allocating a folded copy of
    /// each label. The Greek capital sigma is context-sensitive at word ends.
    internal static func labelHasPrefix(_ label: String, _ needle: Substring) -> Bool {
        if label.unicodeScalars.contains("Σ") {
            return TextCaseMapping(source: label, textCase: .lowercase).displayed.utf8.starts(with: needle.utf8)
        }
        var target = needle.unicodeScalars.makeIterator()
        var next = target.next()
        for scalar in label.unicodeScalars {
            guard let expected = next else { return true }
            if scalar.isASCII {
                let value = scalar.value
                let lower = (65...90).contains(value) ? value + 32 : value
                guard lower == expected.value else { return false }
                next = target.next()
            } else {
                for lower in scalar.properties.lowercaseMapping.unicodeScalars {
                    guard let expected = next else { return true }
                    guard lower == expected else { return false }
                    next = target.next()
                }
            }
        }
        return next == nil
    }

    internal static func matchingIndex(
        prefix: String, at: Int?, len: Int,
        labelAt: (Int) -> String, isDisabled: (Int) -> Bool
    ) -> Int? {
        guard len > 0, let first = prefix.unicodeScalars.first else { return nil }
        let cycle = prefix.unicodeScalars.allSatisfy { $0 == first }
        let needle = cycle ? prefix[..<prefix.unicodeScalars.index(after: prefix.startIndex)] : prefix[...]
        var row = at.map { max(0, $0) % len } ?? 0
        if cycle && at != nil { row = row == len - 1 ? 0 : row + 1 }
        for _ in 0..<len {
            if !isDisabled(row), labelHasPrefix(labelAt(row), needle) { return row }
            row = row == len - 1 ? 0 : row + 1
        }
        return nil
    }
}

/// A vertical index step within a list (`list_nav::NavStep`).
public enum NavStep: Sendable, Hashable {
    case up
    case down
    case pageUp(Int)
    case pageDown(Int)
    case home
    case end

    /// Resolves the target row index in a list of `len` items given the current index `at`.
    /// Returns `nil` when `len == 0`. When `wrap` is true, `.up` and `.down` loop around the ends;
    /// `.pageUp`, `.pageDown`, `.home` and `.end` always stop at the ends (`NavStep::target`).
    public func target(at: Int?, len: Int, wrap: Bool) -> Int? {
        guard len > 0 else { return nil }
        switch self {
        case .up where wrap:
            let row = max(0, at ?? 0) % len
            return row == 0 ? len - 1 : row - 1
        case .down where wrap:
            let row = max(0, at ?? 0) % len
            return row == len - 1 ? 0 : row + 1
        case .up:
            return at.map { max(0, max(0, $0) - 1) } ?? (len - 1)
        case .down:
            return at.map { $0 >= len - 1 ? len - 1 : max(0, $0) + 1 } ?? 0
        case .home:
            return 0
        case .end:
            return len - 1
        case .pageUp(let page):
            return at.map { max(0, max(0, $0) - max(0, page)) } ?? 0
        case .pageDown(let page):
            guard let at else { return 0 }
            let row = min(max(0, at), len - 1)
            return row + min(max(0, page), len - 1 - row)
        }
    }
}

/// What a key event asks a list widget to do (`list_nav::NavAction`).
public enum NavAction: Sendable, Hashable {
    /// Move the cursor or highlight by `step`. `extend` is true when Shift is held.
    case move(step: NavStep, extend: Bool)
    /// Select all rows (`Cmd+A`).
    case selectAll
    /// Activate or choose the current row (`Enter`, or `Space` when enabled).
    case activate
    /// Dismiss or collapse (`Escape`).
    case escape
}

/// Keybinding rules for decoding a `KeyEvent` into a `NavAction` (`list_nav::NavPolicy`).
public struct NavPolicy: Sendable, Hashable {
    private var selectAll: Bool
    private var spaceActivatesFlag: Bool
    private var searchField: Bool
    private var homeEnd: Bool

    /// Standalone focused list widget (`Table`, `Tree`): stops at the ends, Shift extends, and
    /// optional `Cmd+A` selects all (`NavPolicy::list`).
    public static func list(multiSelect: Bool) -> NavPolicy {
        NavPolicy(selectAll: multiSelect, spaceActivatesFlag: false, searchField: false, homeEnd: true)
    }

    /// Search-backed popup list (`Combobox`): bare Escape closes, Ctrl+N/P step like arrows,
    /// editor modifiers pass through, and Home/End jump only while `searchEmpty` is true
    /// (`NavPolicy::search_list`).
    public static func searchList(searchEmpty: Bool) -> NavPolicy {
        NavPolicy(selectAll: false, spaceActivatesFlag: false, searchField: true, homeEnd: searchEmpty)
    }

    /// Also treat Space as `NavAction.activate` (`NavPolicy::space_activates`).
    public func spaceActivates() -> NavPolicy {
        var copy = self
        copy.spaceActivatesFlag = true
        return copy
    }

    /// Decodes `ev` into a list navigation action, or `nil` if this key does not match
    /// (`NavPolicy::decode`).
    public func decode(_ ev: KeyEvent, page: Int) -> NavAction? {
        let m = ev.mods
        if searchField {
            if ev.key == .escape { return .escape }
            if m.alt || m.logo { return nil }
            if ev.key == .enter { return .activate }
            let control = m.ctrl && !m.shift
            let step: NavStep
            if [Key.pageDown, .pageUp, .home, .end].contains(ev.key) && (m.cmd || m.ctrl || m.shift) {
                return nil
            }
            switch ev.key {
            case .pageDown: step = .pageDown(page)
            case .pageUp: step = .pageUp(page)
            case .end where homeEnd: step = .end
            case .home where homeEnd: step = .home
            case .arrowDown where !m.cmd && !m.ctrl: step = .down
            case .arrowUp where !m.cmd && !m.ctrl: step = .up
            case .text(let c) where control && c == "n": step = .down
            case .text(let c) where control && c == "p": step = .up
            case .command("n") where control: step = .down
            case .command("p") where control: step = .up
            default: return nil
            }
            return .move(step: step, extend: false)
        }

        guard KitListNav.allowsListMods(m) else { return nil }
        if ev.isCommand("a") && selectAll { return .selectAll }
        if m.cmd { return nil }
        let step: NavStep
        switch ev.key {
        case .arrowUp: step = .up
        case .arrowDown: step = .down
        case .home where homeEnd: step = .home
        case .end where homeEnd: step = .end
        case .pageUp: step = .pageUp(page)
        case .pageDown: step = .pageDown(page)
        case .enter: return .activate
        case .text(let t) where spaceActivatesFlag && t == " ": return .activate
        case .space where spaceActivatesFlag: return .activate
        case .escape: return .escape
        default: return nil
        }
        return .move(step: step, extend: m.shift)
    }
}

/// Type-ahead prefix buffer: idle, or accumulating typed characters until a pause resets it
/// (`list_nav::TypeAhead`).
public enum TypeAhead: Sendable, Hashable {
    case idle
    case typing(prefix: String, at: Double)

    /// An idle buffer (`TypeAhead::default`).
    public init() {
        self = .idle
    }

    /// Adds `text`, typed at `now`, to the prefix: a key more than `KitListNav.typePause` after
    /// the last starts a new name. Returns the lowercased prefix to jump to (`TypeAhead::step`).
    public mutating func step(_ text: String, now: Double) -> String {
        var prefix: String
        // Relinquish the old enum’s reference before appending so an unshared
        // prefix can reuse its allocation, including after the typing pause.
        switch consume self {
        case .typing(let previous, let at):
            prefix = previous
            if now - at > KitListNav.typePause { prefix.removeAll(keepingCapacity: true) }
        case .idle:
            prefix = ""
        }
        if text.utf8.allSatisfy({ $0 < 128 && !(65...90).contains($0) }) {
            prefix.append(text)
        } else {
            prefix.append(KitListNav.lowercase(text))
        }
        self = .typing(prefix: prefix, at: now)
        return prefix
    }

    /// Resets any accumulated prefix back to `.idle` (`TypeAhead::reset`).
    public mutating func reset() {
        self = .idle
    }
}
