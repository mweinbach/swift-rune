import Foundation
import Rune

// Public port of `crates/rune-kit/src/list_nav.rs` as exposed by upstream `1dcbb2c30`
// (`pub mod list_nav`, re-exported as `rune_kit::headless::list_nav`): shared vertical keyboard
// navigation and type-ahead helpers for list-like widgets (`Combobox`, `Table`, `Tree`) and the
// headless roving-focus primitives.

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
        let whole = rows.isFinite && rows > 0 ? Int(rows) : 0
        return max(whole - 1, 1)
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

    /// Whether `label` starts with `needle` (already lowercased), folding ASCII byte for byte and
    /// lowercasing only non-ASCII pairs (`list_nav::type_select` matcher).
    internal static func labelHasPrefix(_ label: String, _ needle: Substring) -> Bool {
        let needleASCII = needle.utf8.allSatisfy { $0 < 0x80 }
        if needleASCII && label.utf8.allSatisfy({ $0 < 0x80 }) {
            let l = Array(label.utf8)
            let n = Array(needle.utf8)
            guard l.count >= n.count else { return false }
            for i in 0..<n.count {
                let a = (l[i] >= 65 && l[i] <= 90) ? l[i] &+ 32 : l[i]
                let b = (n[i] >= 65 && n[i] <= 90) ? n[i] &+ 32 : n[i]
                if a != b { return false }
            }
            return true
        }
        return label.lowercased().hasPrefix(needle)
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
            let r = (at ?? 0) - 1
            return ((r % len) + len) % len
        case .down where wrap:
            return ((at ?? 0) + 1) % len
        case .up:
            return at.map { max($0 - 1, 0) } ?? (len - 1)
        case .down:
            return at.map { min($0 + 1, len - 1) } ?? 0
        case .home:
            return 0
        case .end:
            return len - 1
        case .pageUp(let page):
            return at.map { max($0 - page, 0) } ?? 0
        case .pageDown(let page):
            return at.map { min($0 &+ page, len - 1) } ?? 0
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
        switch self {
        case .typing(let prev, let at) where now - at <= KitListNav.typePause:
            prefix = prev
        default:
            prefix = ""
        }
        prefix.append(text.lowercased())
        self = .typing(prefix: prefix, at: now)
        return prefix
    }

    /// Resets any accumulated prefix back to `.idle` (`TypeAhead::reset`).
    public mutating func reset() {
        self = .idle
    }
}
