import Rune
import RuneMotion

/// The immutable result of laying out a single top-level GFM table.
///
/// Keep the plan with the document and recreate it when text, width, fonts,
/// appearance or handlers change. Use one scroll viewport around the stack
/// of virtual rows. A separate scroll view per row would break column alignment.
public final class TablePlan<State>: Sendable {
    private let config: Markdown
    private let style: MarkdownStyle
    private let rows: MarkdownTableRows
    private let key: String
    private let geometry: MarkdownTableGeometry
    private let direction: MarkdownDirection?
    private let estimate: [Float]?
    private let render: @Sendable (Int?) -> El<State>

    /// Body rows only. The header occupies virtual index zero.
    public var bodyRowCount: Int { rows.table.rows.count }

    /// Widths include cell padding. Flex tables report their natural sizes
    /// before the enclosing column distributes its available space.
    public let columnWidths: [Float]
    /// Width including both sides of the frame.
    public let contentWidth: Float
    /// Original table Markdown, for a document-level copy handler.
    public let source: String

    init(
        config: Markdown, style: MarkdownStyle, rows: MarkdownTableRows, key: String,
        geometry: MarkdownTableGeometry, direction: MarkdownDirection?,
        blockIndex: Int, starts: [Int], render: @escaping @Sendable (Int?) -> El<State>
    ) {
        self.config = config
        self.style = style
        self.rows = rows
        self.key = key
        self.geometry = geometry
        self.direction = direction
        self.render = render
        let widths = geometry.fixed?.widths ?? geometry.cols.natural
        columnWidths = widths
        contentWidth = widths.reduce(0, +) + 2 * geometry.inset
        if !config.isScrollWide, let width = style.textWidth {
            estimate = geometry.widths(at: width, style: style, scrollWide: false)
        } else {
            estimate = nil
        }
        if starts.count > 1, starts.indices.contains(blockIndex) {
            let bytes = config.source.utf8
            let start = starts[blockIndex]
            let end = starts.indices.contains(blockIndex + 1) ? starts[blockIndex + 1] : bytes.count
            let range = bytes.dropFirst(start).prefix(max(0, end - start))
            let slice = String(decoding: range, as: UTF8.self).unicodeScalars
            source = String(slice.prefix(upTo: slice.lastIndex(where: { !$0.properties.isWhitespace })
                .map { slice.index(after: $0) } ?? slice.startIndex))
        } else {
            source = config.source
        }
    }

    /// Stable virtual-row key, including the header at index zero.
    public func rowKey(_ index: Int) -> String {
        index == 0 ? "\(key)/th" : "\(key)/r\(index - 1)"
    }

    /// The top frame and header. An empty body also closes the bottom edge here.
    public func renderHeader() -> El<State> { piece(nil) }

    /// Build a single body row by zero-based index.
    public func renderBodyRow(_ index: Int) -> El<State> {
        precondition(rows.table.rows.indices.contains(index), "Markdown table row out of bounds")
        return piece(index)
    }

    private func piece(_ index: Int?) -> El<State> {
        let g = geometry
        let top = index == nil
        let ordinal = index.map { $0 + 1 } ?? 0
        let last = ordinal == bodyRowCount
        let live = config.hasStreamingMotion
        var frame: El<State> = col().key(rowKey(ordinal)).wFull().px(g.inset)
        if top { frame = frame.pt(g.inset) }
        if last { frame = frame.pb(g.inset) }
        if let fill = g.fill { frame = frame.bg(fill) }
        if let ring = g.ring {
            let t: Float = top ? 6 : 0, b: Float = last ? 6 : 0
            frame = frame.corners(t, t, b, b)
            if style.tableFrame != nil {
                // Extend the inset shadow past open ends. The clip removes
                // the two artificial horizontal edges at the seams.
                let outline: El<State> = el().pin(top: top ? 0 : -2, right: 0, bottom: last ? 0 : -2, left: 0)
                    .corners(t, t, b, b).shadow(Shadow(y: 0, blur: 0, spread: 0.5, color: ring, inset: true))
                    .a11yHidden()
                frame = frame.clipCorners(tl: t, tr: t, br: b, bl: b).child(outline)
            } else {
                frame = frame.borderSides(top: top ? 0.5 : 0, right: 0.5, bottom: last ? 0.5 : 0, left: 0.5, color: ring)
                if !config.isScrollWide { frame = frame.clipCorners(tl: t, tr: t, br: b, bl: b) }
            }
        } else if !config.isScrollWide {
            frame = frame.clipSoft(0)
        }
        var row = render(index).rowIndex(ordinal + 1)
        if let i = index {
            if let card = style.tableBody {
                let t = i == 0 ? card.radius : 0, b = last ? card.radius : 0
                let body: El<State> = col().key("tb").wFull().corners(t, t, b, b).bg(card.fill)
                    .clipCorners(tl: t, tr: t, br: b, bl: b).child(row)
                if card.shadows.isEmpty {
                    row = body
                } else {
                    let reach = card.shadows.reduce(Float(0)) { result, shadow in
                        max(result, 2 * shadow.blur + abs(shadow.spread) + abs(shadow.y))
                    }
                    let shadow: El<State> = el().pin(top: i == 0 ? 0 : -reach, right: 0, bottom: last ? 0 : -reach, left: 0)
                        .corners(t, t, b, b).a11yHidden().shadows(card.shadows)
                    row = col().wFull().clipY().child(shadow).child(body)
                }
            } else {
                frame = frame.child(MarkdownTableRows.rule(before: i, empty: false, style: style, live: live))
            }
        }
        frame = frame.child(row)
        if last && g.ring == nil && style.tableBody == nil {
            frame = frame.child(MarkdownTableRows.rule(before: nil, empty: top, style: style, live: live))
        }
        if config.isScrollWide { frame = frame.w(contentWidth) }
        else if !style.tableFullWidth { frame = frame.maxW(contentWidth) }
        else if g.center, let width = style.proseWidth { frame = frame.maxW(max(width, contentWidth)) }
        if g.center { frame = frame.selfCenter() }
        return MarkdownTableRows.motion(frame.markdownDirection(direction), live: live, root: true)
    }

    /// Group a table-only row stack for selection, accessibility and copy.
    /// In a flattened document use the common document ancestor instead.
    public func wrapRows(_ stack: El<State>) -> El<State> {
        var root: El<State> = col().role(.table).rowCount(bodyRowCount + 1).columnCount(columnWidths.count)
            .key(key).selectionGroup(config.isSelectable).wFull()
        if config.isScrollWide { root = root.w(contentWidth) }
        else if !style.tableFullWidth { root = root.maxW(contentWidth) }
        if geometry.center { root = root.selfCenter() }
        root = root.child(stack.wFull())
        if config.isSelectable && config.copySourceMode {
            root = root.selectionCopy { [self] selection in coversTable(selection) ? source : nil }
        }
        return root.markdownDirection(direction)
    }

    /// Empty cells contribute no selection piece. Validate every other cell
    /// in order so whole interior cells alone never imply a whole-table copy.
    private func coversTable(_ selection: TextSelection) -> Bool {
        guard !selection.isTruncated else { return false }
        var actual = selection.texts.lazy.filter { !$0.text.isEmpty }.makeIterator()
        var any = false
        for ordinal in 0...bodyRowCount {
            let cells = ordinal == 0 ? rows.table.head : rows.table.rows[ordinal - 1]
            let rowKey = ordinal == 0 ? "th" : "r\(ordinal - 1)"
            for (column, cell) in cells.prefix(columnWidths.count).enumerated() where !cell.text.isEmpty {
                guard let item = actual.next(), item.whole else { return false }
                // Ignore stack, virtual row and optional card wrappers.
                let path = item.path.split(separator: "/").dropLast().suffix(2)
                guard path.count == 2, let row = path.first, let key = path.last else { return false }
                guard row == rowKey || row == "@\(rowKey)",
                      key == "c\(column)" || key == "@c\(column)" else { return false }
                any = true
            }
        }
        return any && actual.next() == nil
    }

    /// Estimate an unmounted body row without constructing elements or shaping
    /// text. Once a row is mounted its measured height takes precedence.
    public func estimateRowHeight(_ index: Int, width: Float) -> Float {
        guard rows.table.rows.indices.contains(index) else { return 0 }
        let g = geometry
        let font = style.tableFont ?? style.body
        let widths: [Float]
        if style.textWidth == width { widths = estimate ?? columnWidths }
        else if config.isScrollWide && style.textWidth == nil { widths = columnWidths }
        else { widths = g.widths(at: width, style: style, scrollWide: config.isScrollWide) }

        let x = style.tablePad[0], y = style.tablePad[1]
        var lines: Float = 1
        for (column, cell) in rows.table.rows[index].prefix(widths.count).enumerated() {
            let w = widths[column]
            let inner = max(1, w - (column == 0 && style.tableFlushLeft ? x : 2 * x))
            var count: Float = 0
            // A decoded CR followed by LF is one Swift Character, but the LF
            // still starts a new display line. Estimate advances per scalar.
            for line in cell.text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
                if w >= g.cols.natural[column] || (!config.wrapAnywhere && line.allSatisfy {
                    $0.isASCII && !$0.properties.isWhitespace
                }) {
                    count += 1
                } else {
                    count += max(1, (Float(line.count) * font.size * 0.52 / inner).rounded(.up))
                }
            }
            lines = max(lines, count)
        }
        let last = index + 1 == bodyRowCount
        let rule: Float = style.tableBody == nil ? 0.5 : (last ? 0 : 1)
        let bottom: Float = last ? (style.tableBody == nil && g.ring == nil ? 0.5 : g.inset) : 0
        return lines * font.linePx() + 2 * y + rule + bottom
    }
}

extension Markdown {
    /// Create a table snapshot for a view without state handlers.
    public func tablePlan(_ index: Int, style: MarkdownStyle) -> TablePlan<Void>? {
        view(for: Void.self).tablePlan(index, style: style)
    }

    /// Create a table snapshot whose elements belong to the specified state.
    public func tablePlan<State>(_ index: Int, style: MarkdownStyle, for state: State.Type) -> TablePlan<State>? {
        view(for: state).tablePlan(index, style: style)
    }
}

struct MarkdownTableRows: Sendable {
    let table: MarkdownTableAST
    let preBlock: MarkdownPreBlock?
    var pre: MarkdownPreTable? { preBlock?.table }

    /// Keep the first 24 rows and the eight longest UTF-8 values in each
    /// column. Visit candidates in order so the earlier row wins a tie.
    static func sampleIndices(_ rows: ArraySlice<[MarkdownInline]>, columns: Int) -> [Int] {
        let head = min(24, rows.count)
        var chosen = Set(rows.indices.prefix(head))
        guard rows.count > head, columns > 0 else { return chosen.sorted() }
        var widest: [(length: Int, row: Int)] = []
        widest.reserveCapacity(8)
        for column in 0..<columns {
            widest.removeAll(keepingCapacity: true)
            for i in rows.indices.dropFirst(head) where rows[i].indices.contains(column) {
                let bytes = rows[i][column].text.utf8.count
                guard bytes > 0, widest.count < 8 || bytes > widest[7].length else { continue }
                if widest.count == 8 { widest.removeLast() }
                let position = widest.firstIndex { $0.length < bytes } ?? widest.count
                widest.insert((bytes, i), at: position)
            }
            for sample in widest { chosen.insert(sample.row) }
        }
        return chosen.sorted()
    }

    let headMaps: [MarkdownSpanMap]
    let rowMaps: [[MarkdownSpanMap]]

    static func motion<State>(_ element: El<State>, live: Bool, root: Bool = false) -> El<State> {
        guard live else { return element.animateLayout(LayoutAnim.instant) }
        let spring = Spring(duration: 0.20, bounce: 0)
        let animated = element.animateLayout(spring).animatedChanges().frameMotion(spring)
        return root ? animated.instantEntrances() : animated
    }

    static func rule<State>(before: Int?, empty: Bool, style: MarkdownStyle, live: Bool) -> El<State> {
        let color = (before == 0 || empty ? style.tableHeadRule : nil) ?? style.tableRule
        let key = before.map { "s\($0)" } ?? "s-end"
        let line: El<State> = el().key(key).wFull().h(0.5).bg(color).a11yHidden()
        return motion(line, live: live)
    }
}

struct MarkdownTableGeometry: Sendable {
    let cols: MarkdownTableColumns
    let fixed: (widths: [Float], over: Bool)?
    let center: Bool
    let ring: Color?
    let fill: Color?
    let inset: Float
    let dir: MarkdownDirection?

    func widths(at width: Float, style: MarkdownStyle, scrollWide: Bool) -> [Float] {
        let available = max(0, (width.isFinite ? width : 0) - 2 * inset)
        return Self.autoLayoutColumns(
            natural: cols.natural, fit: scrollWide ? cols.fit : cols.min, avail: available,
            fullWidth: style.tableFullWidth, shrink: style.tableShrink
        )
    }

    private static func widestFirstWidths(natural: [Float], fit: [Float], avail: Float) -> [Float] {
        let n = natural.count
        var out = Array(repeating: Float(0), count: n)
        var frozen = Array(repeating: false, count: n)
        var remAvail = avail
        var remCount = n
        while remCount > 0 {
            let share = remAvail / Float(remCount)
            var minExcess: Float = 0
            var maxExcess: Float = 0
            for j in 0..<n where !frozen[j] {
                let lo = min(fit[j], natural[j])
                let hi = natural[j]
                if share < lo { minExcess += lo - share }
                else if share > hi { maxExcess += share - hi }
            }
            let net = minExcess - maxExcess
            var changed = false
            for j in 0..<n where !frozen[j] {
                let lo = min(fit[j], natural[j])
                let hi = natural[j]
                let freeze: Float?
                if net > 0 {
                    freeze = share < lo ? lo : nil
                } else if net < 0 {
                    freeze = share > hi ? hi : nil
                } else {
                    freeze = (share <= lo || share >= hi) ? min(max(share, lo), hi) : nil
                }
                if let w = freeze {
                    out[j] = w
                    frozen[j] = true
                    remAvail -= w
                    remCount -= 1
                    changed = true
                }
            }
            if !changed {
                for j in 0..<n where !frozen[j] {
                    let lo = min(fit[j], natural[j])
                    let hi = natural[j]
                    out[j] = min(max(share, lo), hi)
                }
                break
            }
        }
        return out
    }

    static func autoLayoutColumns(natural: [Float], fit: [Float], avail: Float, fullWidth: Bool, shrink: TableShrink) -> [Float] {
        let sumNat = natural.reduce(0, +)
        if sumNat <= avail {
            guard fullWidth && sumNat > 0 else { return natural }
            let scale = avail / sumNat
            return natural.map { $0 * scale }
        }
        let sumFit = fit.reduce(0, +)
        if sumFit >= avail || sumNat <= sumFit {
            return fit
        }
        switch shrink {
        case .proportional:
            // The guards above ensure a positive denominator. Use the same
            // fraction for every cell so fractional widths wrap consistently.
            let fraction = (avail - sumFit) / (sumNat - sumFit)
            return zip(fit, natural).map { f, n in
                f + max(0, n - f) * fraction
            }
        case .widestFirst:
            return widestFirstWidths(natural: natural, fit: fit, avail: avail)
        }
    }

}
