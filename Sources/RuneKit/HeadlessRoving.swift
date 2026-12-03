import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/roving.rs` (upstream `1dcbb2c30`): roving keyboard focus
// and list navigation with disabled-item skipping, RTL support, and type-ahead matching.

/// Which arrow keys step through a roving focus group (`headless::RovingAxis`).
public enum RovingAxis: Sendable, Hashable {
    /// `Up` and `Down` step backward and forward (listboxes, menus, trees).
    case vertical
    /// `Left` and `Right` step backward and forward, inverting automatically under `.rtl`
    /// (horizontal tabs, toolbars, segmented controls).
    case horizontal
    /// Both vertical and horizontal arrows step backward and forward, with horizontal arrows
    /// inverting under `.rtl`.
    case both

    /// The default axis (`.vertical`).
    public init() {
        self = .vertical
    }
}

/// The result of feeding a `KeyEvent` into `RovingFocus.handleKey` (`headless::RovingOutcome`).
public enum RovingOutcome: Sendable, Hashable {
    /// Focus moved to the enabled item at this index.
    case moved(Int)
    /// The user activated the enabled item at this index (`Enter`, or `Space` when enabled).
    case activate(Int)
    /// The user pressed `Escape`.
    case escape
    /// The key event did not match this roving group.
    case ignored
}

/// Roving keyboard focus controller for composite widgets (listboxes, menus, tabs, toolbars,
/// radio groups) (`headless::RovingFocus`).
///
/// Tracks the active item index and type-ahead prefix buffer, skips disabled items on every
/// motion (`Up`/`Down`/`Left`/`Right`, `Home`, `End`, `PageUp`, `PageDown`, and type-ahead), and
/// respects `wrap` and text direction (`.rtl`).
public struct RovingFocus: Sendable, Hashable {
    private var activeIndex: Int?
    private var axisValue: RovingAxis
    private var wrapValue: Bool
    private var pageSizeValue: Int
    private var spaceActivatesValue: Bool
    private var typeAheadEnabledValue: Bool
    private var typeAheadBuffer: TypeAhead

    /// Creates a vertical roving focus controller that wraps at ends with page size 10, Space
    /// activation off, and type-ahead on (`RovingFocus::new`).
    public init() {
        activeIndex = nil
        axisValue = .vertical
        wrapValue = true
        pageSizeValue = 10
        spaceActivatesValue = false
        typeAheadEnabledValue = true
        typeAheadBuffer = .idle
    }

    /// Creates a vertical roving focus controller (listboxes, menus).
    public static func vertical() -> RovingFocus { RovingFocus().axis(.vertical) }

    /// Creates a horizontal roving focus controller (tabs, toolbars).
    public static func horizontal() -> RovingFocus { RovingFocus().axis(.horizontal) }

    /// Creates a bidirectional roving focus controller (radio groups, grids).
    public static func both() -> RovingFocus { RovingFocus().axis(.both) }

    /// Sets which arrow keys move focus.
    public func axis(_ axis: RovingAxis) -> RovingFocus {
        var copy = self
        copy.axisValue = axis
        return copy
    }

    /// Sets the initially active index.
    public func active(_ index: Int?) -> RovingFocus {
        var copy = self
        copy.activeIndex = index
        return copy
    }

    /// Whether arrow navigation wraps around from the last enabled item to the first and vice
    /// versa (default `true`). `Home`, `End`, `PageUp`, and `PageDown` always clamp.
    public func wrap(_ wrap: Bool) -> RovingFocus {
        var copy = self
        copy.wrapValue = wrap
        return copy
    }

    /// Sets how many items `PageUp` and `PageDown` jump (clamped to at least 1).
    public func pageSize(_ pageSize: Int) -> RovingFocus {
        var copy = self
        copy.pageSizeValue = max(pageSize, 1)
        return copy
    }

    /// Whether pressing `Space` emits `RovingOutcome.activate` in addition to `Enter`.
    public func spaceActivates(_ enabled: Bool) -> RovingFocus {
        var copy = self
        copy.spaceActivatesValue = enabled
        return copy
    }

    /// Enables or disables printable-character type-ahead jumping (default `true`).
    public func typeAheadEnabled(_ enabled: Bool) -> RovingFocus {
        var copy = self
        copy.typeAheadEnabledValue = enabled
        return copy
    }

    /// Returns the currently active index, if any.
    public func current() -> Int? { activeIndex }

    /// Updates the active index directly and resets any in-flight type-ahead prefix.
    public mutating func setActive(_ index: Int?) {
        activeIndex = index
        typeAheadBuffer.reset()
    }

    /// Clears the type-ahead prefix buffer.
    public mutating func resetTypeAhead() {
        typeAheadBuffer.reset()
    }

    /// First enabled index in `0..<len`.
    public static func firstEnabled(_ len: Int, isDisabled: (Int) -> Bool) -> Int? {
        (0..<max(len, 0)).first { !isDisabled($0) }
    }

    /// Last enabled index in `0..<len`.
    public static func lastEnabled(_ len: Int, isDisabled: (Int) -> Bool) -> Int? {
        (0..<max(len, 0)).reversed().first { !isDisabled($0) }
    }

    /// Resolves `step` from the current active index across `len` items, skipping disabled items,
    /// and updates the active index when an enabled target exists.
    @discardableResult
    public mutating func step(_ step: NavStep, len: Int, isDisabled: (Int) -> Bool) -> Int? {
        typeAheadBuffer.reset()
        guard let next = rovingResolveStep(activeIndex, step, len: len, wrap: wrapValue, isDisabled: isDisabled) else {
            return nil
        }
        activeIndex = next
        return next
    }

    /// Jumps to the next enabled item matching typed `text` at clock time `now` (seconds),
    /// accumulating multi-character prefixes and cycling repeated characters.
    @discardableResult
    public mutating func typeAhead(
        _ text: String,
        now: Double,
        len: Int,
        labelAt: (Int) -> String,
        isDisabled: (Int) -> Bool
    ) -> Int? {
        if len <= 0 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        let prefix = typeAheadBuffer.step(text, now: now)
        guard let first = prefix.first else { return nil }
        let cycle = prefix.allSatisfy { $0 == first }
        let needle: Substring = cycle ? prefix[..<prefix.index(after: prefix.startIndex)] : prefix[...]
        let start: Int = switch activeIndex {
        case .some(let r) where cycle: (r + 1) % len
        case .some(let r): r % len
        case .none: 0
        }
        let found = (0..<len).lazy.map { (start + $0) % len }.first { r in
            if isDisabled(r) { return false }
            return KitListNav.labelHasPrefix(labelAt(r), needle)
        }
        if let idx = found {
            activeIndex = idx
        }
        return found
    }

    /// Processes a `KeyEvent` using the configured axis, text direction, wrapping, and type-ahead
    /// settings, skipping disabled items (`RovingFocus::handle_key`).
    public mutating func handleKey(
        _ ev: KeyEvent,
        dir: Direction,
        now: Double,
        len: Int,
        labelAt: (Int) -> String,
        isDisabled: (Int) -> Bool
    ) -> RovingOutcome {
        if ev.key == .escape && ev.mods == Mods() {
            typeAheadBuffer.reset()
            return .escape
        }
        if !KitListNav.allowsListMods(ev.mods) || ev.mods.cmd {
            return .ignored
        }

        // Shift+text can still type-select uppercase letters; Shift+arrows are ignored.
        if ev.mods.shift {
            if typeAheadEnabledValue,
               case .text(let t) = ev.key,
               !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let idx = typeAhead(t, now: now, len: len, labelAt: labelAt, isDisabled: isDisabled) {
                return .moved(idx)
            }
            return .ignored
        }

        let (backH, fwdH): (Key, Key) = dir == .rtl ? (.arrowRight, .arrowLeft) : (.arrowLeft, .arrowRight)
        let vertical = axisValue == .vertical || axisValue == .both
        let horizontal = axisValue == .horizontal || axisValue == .both
        let navStep: NavStep? = switch ev.key {
        case .arrowUp where vertical: .up
        case .arrowDown where vertical: .down
        case let k where horizontal && k == backH: .up
        case let k where horizontal && k == fwdH: .down
        case .home: .home
        case .end: .end
        case .pageUp: .pageUp(pageSizeValue)
        case .pageDown: .pageDown(pageSizeValue)
        default: nil
        }
        if let navStep {
            if let idx = step(navStep, len: len, isDisabled: isDisabled) {
                return .moved(idx)
            }
            return .ignored
        }

        let isSpace: Bool = switch ev.key {
        case .text(let t): t == " "
        case .space: true
        default: false
        }
        if ev.key == .enter || (spaceActivatesValue && isSpace) {
            typeAheadBuffer.reset()
            let target = activeIndex.flatMap { ($0 >= 0 && $0 < len && !isDisabled($0)) ? $0 : nil }
                ?? Self.firstEnabled(len, isDisabled: isDisabled)
            guard let idx = target else { return .ignored }
            activeIndex = idx
            return .activate(idx)
        }

        if typeAheadEnabledValue,
           case .text(let t) = ev.key,
           !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let idx = typeAhead(t, now: now, len: len, labelAt: labelAt, isDisabled: isDisabled) {
            return .moved(idx)
        }

        return .ignored
    }
}

/// Convenience alias for `RovingFocus` in list-oriented call sites (`headless::ListNav`).
public typealias ListNav = RovingFocus

private func rovingResolveStep(
    _ at: Int?,
    _ step: NavStep,
    len: Int,
    wrap: Bool,
    isDisabled: (Int) -> Bool
) -> Int? {
    guard len > 0 else { return nil }
    func firstIn(_ r: Range<Int>) -> Int? { r.first { !isDisabled($0) } }
    func lastIn(_ r: Range<Int>) -> Int? { r.reversed().first { !isDisabled($0) } }
    let validAt = at.flatMap { $0 >= 0 && $0 < len ? $0 : nil }
    switch step {
    case .home:
        return firstIn(0..<len)
    case .end:
        return lastIn(0..<len)
    case .down:
        guard let cur = validAt else { return firstIn(0..<len) }
        if let next = firstIn((cur + 1)..<len) { return next }
        if wrap { return firstIn(0..<(cur + 1)) }
        return !isDisabled(cur) ? cur : lastIn(0..<cur)
    case .up:
        guard let cur = validAt else { return lastIn(0..<len) }
        if let prev = lastIn(0..<cur) { return prev }
        if wrap { return lastIn(cur..<len) }
        return !isDisabled(cur) ? cur : firstIn((cur + 1)..<len)
    case .pageDown(let page):
        let page = max(page, 1)
        let target = validAt.map { min($0 &+ page, len - 1) } ?? 0
        return firstIn(target..<len) ?? lastIn(0..<target)
    case .pageUp(let page):
        let page = max(page, 1)
        let target = validAt.map { max($0 - page, 0) } ?? 0
        return lastIn(0..<(target + 1)) ?? firstIn((target + 1)..<len)
    }
}
