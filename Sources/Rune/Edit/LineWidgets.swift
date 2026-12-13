// Text/edit-side pieces of `El::line_widget` full-width block widgets (upstream 8f48c9eb7):
// the widget slot types (`rune_text::{LineWidgetRun, PlacedLineWidget}`), the vertical-gap
// placement `ParagraphLayout` performs below visual lines (`paragraphs/layout.rs`,
// `line_break::rebreak_at_y_with_gaps`), nearest-line hit-testing across gaps
// (`layout/cursor.rs::line_for_offset`), the shape-key mix (`layout/hash.rs::mix_line_widgets`),
// and mapping widget anchors through `TextEdit.displayMap()` (`el/text/pills.rs`). The `El`
// modifier, child placement, and pointer routing are runtime (S1) work built on these.

/// Height of a block attached to a line in a multiline text field.
public enum LineWidgetHeight: Sendable, Hashable {
    /// Reserve this many logical points and force the child to that height.
    case fixed(Float)
    /// Measure the child at the field's content width with unconstrained height.
    case auto

    public init(_ height: Float) { self = .fixed(height) }
}

/// A full-width block widget reserved below the visual line holding UTF-8 byte offset `at` of a
/// text field, bound to direct child ordinal `child` (`rune_text::LineWidgetRun`).
public struct LineWidgetRun: Sendable, Hashable {
    /// UTF-8 byte offset (model bytes on `El`, display bytes once mapped for layout).
    public var at: Int
    /// Gap height in logical points.
    public var height: Float
    /// Recompute the gap from the child's laid-out height on each layout pass.
    public var auto: Bool
    /// Direct child ordinal on the text element.
    public var child: Int

    public init(at: Int, height: Float, child: Int, auto: Bool = false) {
        self.at = at
        self.height = height
        self.auto = auto
        self.child = child
    }
}

/// A full-width block widget reserved after a visual line, in device px relative to the text
/// origin (`rune_text::PlacedLineWidget`).
public struct PlacedLineWidget: Sendable, Hashable {
    /// Direct child ordinal on the text element.
    public var child: Int
    /// Top of the reserved gap in device px.
    public var y: Float
    /// Height of the reserved gap in device px.
    public var height: Float

    public init(child: Int, y: Float, height: Float) {
        self.child = child
        self.y = y
        self.height = height
    }
}

/// One visual line of a laid-out field, as line-widget placement reads it: the display byte range
/// it holds and its block extent in device px before any widget gaps.
public struct LineWidgetLine: Sendable, Hashable {
    public var bytes: Range<Int>
    public var top: Float
    public var bottom: Float

    public init(bytes: Range<Int>, top: Float, bottom: Float) {
        self.bytes = bytes
        self.top = top
        self.bottom = bottom
    }
}

/// Where `El::line_widget` gaps go in a field's layout (`ParagraphLayout::line_widgets`).
public struct LineWidgetPlacement: Sendable, Equatable {
    /// Device px each visual line moves down by (the sum of the gaps above it).
    public var lineShift: [Float]
    /// The placed widgets, in line order and, on one line, in call order.
    public var widgets: [PlacedLineWidget]
    /// Total device px the gaps add to the layout's height.
    public var extraHeight: Float

    public static let empty = LineWidgetPlacement(lineShift: [], widgets: [], extraHeight: 0)

    /// Shifted top/bottom of visual line `i`.
    public func shifted(_ line: LineWidgetLine, at i: Int) -> LineWidgetLine {
        let dy = i < lineShift.count ? lineShift[i] : (lineShift.last ?? 0)
        return LineWidgetLine(bytes: line.bytes, top: line.top + dy, bottom: line.bottom + dy)
    }
}

public enum LineWidgetLayout {
    /// The visual line a widget at display byte `at` sits below: the first line whose byte range
    /// ends after `at`, else the last line (`paragraphs/layout.rs` widget line search).
    public static func lineIndex(for at: Int, in lines: [LineWidgetLine]) -> Int {
        guard !lines.isEmpty else { return 0 }
        for (i, l) in lines.enumerated() where l.bytes.lowerBound <= l.bytes.upperBound && at < l.bytes.upperBound {
            return i
        }
        return lines.count - 1
    }

    /// Reserve each widget's `height * scale` px gap immediately below its visual line, shifting
    /// the lines after it down (`rebreak_at_y_with_gaps` + `PlacedLineWidget` placement). Widgets
    /// are taken in `at` order (stable, so one line's widgets stack in call order). Zero cost when
    /// `widgets` is empty.
    public static func place(lines: [LineWidgetLine], widgets: [LineWidgetRun], scale: Float) -> LineWidgetPlacement {
        guard !lines.isEmpty else { return .empty }
        let valid = widgets.enumerated()
            .filter { $0.element.auto || ($0.element.height.isFinite && $0.element.height > 0) }
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element)
        guard !valid.isEmpty else {
            return LineWidgetPlacement(lineShift: Array(repeating: 0, count: lines.count), widgets: [], extraHeight: 0)
        }
        var gapsBelow = Array(repeating: [LineWidgetRun](), count: lines.count)
        for w in valid {
            gapsBelow[lineIndex(for: w.at, in: lines)].append(w)
        }
        var shift: [Float] = []
        shift.reserveCapacity(lines.count)
        var placed: [PlacedLineWidget] = []
        placed.reserveCapacity(valid.count)
        var acc: Float = 0
        for (i, line) in lines.enumerated() {
            shift.append(acc)
            var wy = line.bottom + acc
            for w in gapsBelow[i] {
                let gh = w.height.isFinite && w.height > 0 ? w.height * scale : 0
                placed.append(PlacedLineWidget(child: w.child, y: wy, height: gh))
                wy += gh
                acc += gh
            }
        }
        return LineWidgetPlacement(lineShift: shift, widgets: placed, extraHeight: acc)
    }

    /// The visual line at block offset `y` (`cursor.rs::line_for_offset`): inside a line's extent
    /// that line; in a gap between lines (a widget's), the nearer line, ties going up; below the
    /// last line `nil`; above the first line the first line.
    public static func lineForOffset(_ y: Float, tops: [Float], bottoms: [Float]) -> Int? {
        let n = min(tops.count, bottoms.count)
        guard n > 0 else { return nil }
        if y < 0 { return 0 }
        var prev: (Int, Float)? = nil
        for i in 0..<n {
            if y < tops[i] {
                if let (pi, pmax) = prev, y - pmax <= tops[i] - y { return pi }
                return i
            }
            if y < bottoms[i] { return i }
            prev = (i, bottoms[i])
        }
        return nil
    }

    /// Mixes line-widget slots into a shape key; returns `key` unchanged when `widgets` is empty so
    /// plain text keys stay identical (`hash.rs::mix_line_widgets`).
    public static func mixShapeKey(_ key: UInt64, _ widgets: [LineWidgetRun]) -> UInt64 {
        guard !widgets.isEmpty else { return key }
        var h = key ^ 0x6c69_6e65_7769_6467
        func mix(_ v: UInt64) {
            h ^= v &+ 0x9e37_79b9_7f4a_7c15 &+ (h << 6) &+ (h >> 2)
            h = h &* 0x100_0000_01b3
        }
        for w in widgets {
            mix(UInt64(truncatingIfNeeded: w.at))
            // A fixed gap snaps to the device grid. An automatic one
            // preserves the child's exact height. Keep fixed hashes stable.
            let height = UInt64(w.height.bitPattern)
            mix(w.auto ? height | (1 << 32) : height)
        }
        return h
    }
}

extension TextEdit {
    /// Map `El::line_widget` anchors from model bytes of `text` to display bytes of the drawn
    /// text, across concealed ranges, replacements, and any active IME preedit, flooring onto a
    /// scalar boundary of `displayText` (`el/text/pills.rs` line-widget mapping, 8f48c9eb7).
    /// Secure fields draw no widgets.
    public func displayLineWidgets(_ runs: [LineWidgetRun], displayText: String? = nil) -> [LineWidgetRun] {
        guard !runs.isEmpty, !isSecure, multiline else { return [] }
        let content = displayText ?? display().text
        let contentLen = content.utf8.count
        let map: DisplayMap? = (hasDisplayTransforms || preedit != nil) ? displayMap() : nil
        return runs.map { w in
            let modelAt = min(max(0, w.at), text.utf8.count)
            let disp = map?.modelToDisplay(modelAt) ?? modelAt
            let at = DisplayTransforms.floorCharBoundary(content, min(disp, contentLen))
            return LineWidgetRun(at: at, height: w.height, child: w.child, auto: w.auto)
        }
    }
}
