import Foundation
import RuneMotion

// =============================================================================
// Upstream Sync 45e237552..1f3a96306 — El / Cx Builders & Geometry Types
// =============================================================================

/// A line of a text field's text as the app lays it out and draws it (`El::text_geometry`, `#3004`).
public struct TextGeometryLine: Sendable, Equatable, Hashable {
    /// Its UTF-8 byte range in the field's shown text (value with IME composition at the caret).
    /// Lines cover the text in order, each keeping the space or line break it ends at.
    public var range: Range<Int>
    /// Bounding box `[x, y, w, h]`, in points from the field's top-left.
    public var rect: [Float]
    /// Caret X coordinates before each Unicode scalar and after the last, in points from the
    /// field's left (one more entry than the line's Unicode scalar count).
    public var carets: [Float]

    public init(range: Range<Int>, rect: [Float], carets: [Float]) {
        self.range = range
        self.rect = rect
        self.carets = carets
    }

    /// Caret `[x, y, h]` in the field's points before UTF-8 byte `at` of `content`.
    /// A byte where one line ends and the next begins lands at the next line's start; the end of
    /// the text lands on the last line.
    internal static func caret(lines: [TextGeometryLine], content: String, at byteOffset: Int) -> SIMD3<Float>? {
        let clamped = max(0, min(byteOffset, content.utf8.count))
        let line = lines.first(where: { clamped >= $0.range.lowerBound && clamped < $0.range.upperBound })
            ?? lines.last(where: { clamped >= $0.range.lowerBound && clamped <= $0.range.upperBound })
        guard let line, line.rect.count >= 4, !line.carets.isEmpty else { return nil }
        let startByte = max(0, min(line.range.lowerBound, content.utf8.count))
        guard startByte <= clamped else { return nil }
        let utf8 = content.utf8
        let sIdx = utf8.index(utf8.startIndex, offsetBy: startByte)
        let eIdx = utf8.index(utf8.startIndex, offsetBy: clamped)
        let k = content[sIdx..<eIdx].unicodeScalars.count
        let x = k < line.carets.count ? line.carets[k] : line.carets[line.carets.count - 1]
        return SIMD3<Float>(x, line.rect[1], line.rect[3])
    }

    /// Caret `[x, y, h]` after a run ending at UTF-8 byte `at`: where a line ends and the next
    /// begins, returns the end of the line the run is on rather than the next line's start.
    internal static func caretEnd(lines: [TextGeometryLine], content: String, at byteOffset: Int) -> SIMD3<Float>? {
        let clamped = max(0, min(byteOffset, content.utf8.count))
        guard let line = lines.first(where: { clamped > $0.range.lowerBound && clamped <= $0.range.upperBound }),
              line.rect.count >= 4, !line.carets.isEmpty else {
            return caret(lines: lines, content: content, at: clamped)
        }
        let startByte = max(0, min(line.range.lowerBound, content.utf8.count))
        guard startByte <= clamped else { return nil }
        let utf8 = content.utf8
        let sIdx = utf8.index(utf8.startIndex, offsetBy: startByte)
        let eIdx = utf8.index(utf8.startIndex, offsetBy: clamped)
        let k = content[sIdx..<eIdx].unicodeScalars.count
        let x = k < line.carets.count ? line.carets[k] : line.carets[line.carets.count - 1]
        return SIMD3<Float>(x, line.rect[1], line.rect[3])
    }
}

/// Stored metadata for `El.trailingOnLastLine` (`el/text_spec.rs::TrailingLastLine`, `#3011`).
internal struct TrailingLastLineSpec: Sendable, Equatable {
    var gap: Float
    var childIndex: Int
}

// MARK: - Opt-in `Cx` Navigation Modes (`f4853698b`, `6e24c0447`)

public extension Cx {
    /// Tab into a scrolled view from outside it starts at its first stop in view (Shift+Tab: its
    /// last), instead of jumping to an offscreen stop above/below the viewport (`Cx::tab_into_view`,
    /// opt-in `false` by default per `f4853698b`). Set on every view run when desired.
    mutating func tabIntoView(_ enabled: Bool = true) {
        tabIntoViewEnabled = enabled
    }

    /// A non-modal dialog with `El.focusReturn` (a popover) that mounts while the keyboard holds
    /// focus on its trigger moves focus inside (`El.autofocus` else first focusable descendant)
    /// (`Cx::focus_into_popovers`, opt-in `false` by default per `f4853698b`). Set on every view
    /// run when desired.
    mutating func focusIntoPopovers(_ enabled: Bool = true) {
        focusIntoPopoversEnabled = enabled
    }

    /// On macOS, enables Option+Tab / Option+Shift+Tab focus navigation (`Cx::option_tab`, opt-in
    /// `false` by default per `6e24c0447`). Set on every view run when desired.
    mutating func optionTab(_ enabled: Bool = true) {
        optionTabEnabled = enabled
    }
}

// MARK: - New `El` Builders (`45e237552..1f3a96306`)

public extension El {
    /// Sets the insertion caret color for a text field or `El.caretBrowsing` selectable text
    /// without altering the selection highlight color (matching CSS `caret-color`, `El::caret_color`,
    /// `#2997`).
    func caretColor(_ color: Color) -> Self {
        var copy = self
        copy.caretColor = color
        return copy
    }

    /// Controls whether the insertion caret blinks while this text field (or `El.caretBrowsing`
    /// selectable text) is focused in an active window (`El::caret_blink`, `#3043`).
    ///
    /// On (`true`) by default, following the system blink rate (or 0.5 s on / 0.5 s off), staying
    /// solid while typing, under reduced motion, or after 60 s idle. Pass `false` for a steady caret.
    func caretBlink(_ on: Bool) -> Self {
        var copy = self
        copy.ensureCold().caretBlinkEnabled = on
        return copy
    }

    /// Registers a light-dismiss Escape handler on an open surface such as a popover
    /// (`El::on_escape`, `#2984`).
    ///
    /// Runs once per press (not auto-repeats) for an unmodified Escape passed on by the focused
    /// element's own key handlers, before a focused field's blur or a modal's dismissal, unless
    /// an input method is composing. The topmost allowed, mounted, non-exiting surface wins.
    func onEscape(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onEscape = handler
        return copy
    }

    /// Enforces a maximum Unicode scalar count on this text field (`El::max_len`, `#2985`),
    /// matching HTML `maxlength`: typing past the limit does nothing, pastes and IME commits trim
    /// to fit, and pre-existing longer text stays without growing.
    func maxLen(_ n: Int?) -> Self {
        var copy = self
        let clamped = n.map { max(0, $0) }
        copy.ensureCold().fieldMaxLen = clamped
        copy.handlers.fieldMaxLen = clamped
        return copy
    }

    /// Mounts newly added elements in this element's subtree whole (as on frame 0) without running
    /// entrance transitions, while keeping exit transitions, layout animations, matched flights,
    /// and color springs active (`El::instant_entrances`, `#2986`).
    func instantEntrances(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().hasInstantEntrances = enabled
        return copy
    }

    /// Number of rows this merged table cell (`cell`, `gridCell`, `columnHeader`, `rowHeader`)
    /// spans (`El::row_span`, `#2988`; ARIA `aria-rowspan`, clamped to at least 1).
    func rowSpan(_ rows: Int) -> Self {
        a11yRowSpan(rows)
    }

    /// Number of columns this merged table cell (`cell`, `gridCell`, `columnHeader`, `rowHeader`)
    /// spans (`El::column_span`, `#2988`; ARIA `aria-colspan`, clamped to at least 1).
    func columnSpan(_ columns: Int) -> Self {
        a11yColumnSpan(columns)
    }

    /// Supplies custom app-laid-out line/caret geometry for a text field whose text the app draws
    /// itself (`El::text_geometry`, `#3004`). IME candidate windows, reported carets, and a11y
    /// text runs follow these lines instead of the field's internal text layout.
    func textGeometry(_ lines: [TextGeometryLine]) -> Self {
        guard hasEditAccess || role == .textInput else { return self }
        var copy = self
        copy.ensureCold().textGeometryLines = lines
        return copy
    }

    /// Places `child` (such as a chat timestamp or read receipt) at the trailing edge of this text
    /// element's last visible line when it fits with at least `gap` points of separation, or on a
    /// new trailing-aligned line directly below otherwise (`El::trailing_on_last_line`, `#3011`).
    ///
    /// No-op on `textInput` or non-text elements. Calling again replaces the previous trailing child.
    func trailingOnLastLine(_ gap: Float, _ child: El<State>) -> Self {
        guard !hasEditAccess, plainText != nil || richSpans != nil || liveText != nil else {
            return self
        }
        let safeGap: Float = gap.isFinite ? max(0, gap) : 0
        var copy = self
        if let prev = copy._cold?.trailingLastLine, prev.childIndex < copy.children.count {
            copy.children[prev.childIndex] = child
            copy.ensureCold().trailingLastLine = TrailingLastLineSpec(gap: safeGap, childIndex: prev.childIndex)
        } else {
            let ord = copy.children.count
            copy.children.append(child)
            copy.ensureCold().trailingLastLine = TrailingLastLineSpec(gap: safeGap, childIndex: ord)
        }
        return copy
    }

    /// Labeled convenience overload for `trailingOnLastLine(_:_:)`.
    func trailingOnLastLine(gap: Float, _ child: El<State>) -> Self {
        trailingOnLastLine(gap, child)
    }

    /// Places this element's `El.help` tooltip against the element keyed `key` (a plain key or
    /// key path such as `"row-3/face"`), preferring a live match inside this element's subtree
    /// before searching window-wide (`El::help_anchor`, `#3037`). Falls back to this element's
    /// own drawn box when `key` is empty, missing, exiting, unmounted, or empty-sized.
    func helpAnchor(_ key: String) -> Self {
        var copy = self
        if !key.isEmpty || copy._cold != nil {
            copy.ensureCold().helpAnchorKey = key.isEmpty ? nil : key
        }
        return copy
    }

    /// Keeps UTF-8 byte range `range` of this text element on a single line (CSS `white-space: nowrap`
    /// semantics without replacing spaces with U+00A0; `El::no_wrap_range`, `#3048`).
    ///
    /// Ignored on `textInput` or non-text elements, or when `range` is empty.
    func noWrapRange(_ range: Range<Int>) -> Self {
        guard !hasEditAccess, plainText != nil || richSpans != nil || liveText != nil else {
            return self
        }
        guard range.lowerBound < range.upperBound else { return self }
        var copy = self
        let content = copy.authoredTextForNoWrap
        var next = copy.textStyle.noWrapRanges
        next.append(range)
        copy.textStyle.noWrapRanges = TextNoWrap.sanitize(next, in: content)
        return copy
    }

    /// Keeps each UTF-8 byte range in `ranges` on a single line (`El::no_wrap_ranges`, `#3048`).
    ///
    /// Ignored on `textInput` or non-text elements.
    func noWrapRanges(_ ranges: [Range<Int>]) -> Self {
        guard !hasEditAccess, !ranges.isEmpty,
              plainText != nil || richSpans != nil || liveText != nil else {
            return self
        }
        var copy = self
        let content = copy.authoredTextForNoWrap
        var next = copy.textStyle.noWrapRanges
        next.append(contentsOf: ranges)
        copy.textStyle.noWrapRanges = TextNoWrap.sanitize(next, in: content)
        return copy
    }
}

internal extension El {
    /// True when this element binds a `Live<Rect>` (`9dd607051`), whose scene frame comes from its
    /// live binding rather than layout so growth-row measurement and sliding skip it.
    var hasLiveRectBinding: Bool {
        liveBindings.contains { $0.target == .rect }
    }

    var caretBlinkEnabled: Bool {
        _cold?.caretBlinkEnabled ?? true
    }

    var hasInstantEntrances: Bool {
        _cold?.hasInstantEntrances ?? false
    }

    var helpAnchorKey: String? {
        _cold?.helpAnchorKey
    }

    var fieldMaxLen: Int? {
        _cold?.fieldMaxLen
    }

    var textGeometryLines: [TextGeometryLine]? {
        _cold?.textGeometryLines
    }

    var trailingLastLineSpec: TrailingLastLineSpec? {
        _cold?.trailingLastLine
    }

    var authoredTextForNoWrap: String {
        if let spans = richSpans, !spans.isEmpty {
            return spans.map(\.text).joined()
        }
        if let live = liveText {
            return live.get()
        }
        return plainText ?? ""
    }
}
