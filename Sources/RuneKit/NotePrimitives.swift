import Foundation
import Rune
import RuneMotion

/// Build a note with the same piece keys as the Markdown projection.
public func renderNote<State>(_ keyPrefix: String, _ source: String, _ kit: Kit) -> El<State> {
    kit.renderNote(source, key: keyPrefix)
}

extension Kit {
    /// Renders a structured note with animated facts, accessible lists,
    /// comparison panels, a change-size legend and diff-aware code blocks.
    public func renderNote<State>(_ source: String, key: String = "note", gap: Float = 12) -> El<State> {
        var root: El<State> = col().key(key).wFull().gap(gap).animateLayout(Spring(duration: 0.34, bounce: 0))
        for (index, piece) in NoteParser.parse(source).enumerated() {
            let pieceKey = "\(key)/p\(index)"
            let node: El<State> = switch piece {
            case .markdown(let words):
                markdown(words, key: pieceKey)
            case .facts(let rows):
                noteFacts(pieceKey, rows)
            case .compare(let panes):
                noteComparison(pieceKey, panes)
            case .steps(let steps):
                noteSteps(pieceKey, steps)
            case .size(let size):
                noteSize(pieceKey, size)
            case let .codeFence(title, marks, lines):
                noteCode(pieceKey, title: title, marks: marks, lines: lines)
            case let .callout(label, body):
                noteCallout(pieceKey, label: label, body: body)
            }
            root = root.child(node.animateLayout(Spring(duration: 0.32, bounce: 0)).transition(.opacity))
        }
        return root
    }

    private var noteCaps: TextStyle {
        text(TextStyle(size: 11, weight: 560).lh(18).tracking(0.5).features("'tnum' 1"))
    }

    private var noteCell: TextStyle {
        text(TextStyle(size: 13.5, weight: 430).lh(20).tracking(-0.1).features("'tnum' 1"))
    }

    /// A changed value replaces just the value view while the label and row keep their keys.
    private func noteValueKey(_ value: String) -> String {
        let hash = value.utf8.reduce(UInt32(0x811c_9dc5)) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
        return String(format: "v-%08x", hash)
    }

    private func noteFacts<State>(_ key: String, _ rows: [(label: String, value: String)]) -> El<State> {
        var list: El<State> = col().key(key).role(.list).wFull().rounded(8)
            .bg(c.layer02).border(1, c.borderWeak).px(14).py(6)
        let caps = noteCaps, cell = noteCell, badge = text(TextStyle(size: 12.5, weight: 580))
        for (i, item) in rows.enumerated() {
            if i > 0 { list = list.child(el().wFull().h(1).bg(c.borderWeak)) }
            let (status, detail) = splitLeadingStatus(item.value)
            var right: El<State> = row().key(noteValueKey(item.value)).gap(6).centerY()
                .rideTrailing().animateLayout(Spring(duration: 0.28, bounce: 0)).transition(.blurReplace())
            if let status {
                let tone = noteStatusColor(status)
                right = right
                    .child(el().size(textSize(7)).rounded(textSize(3.5)).bg(tone))
                    .child(Rune.text(status).font(badge).color(tone))
            }
            if !detail.isEmpty { right = right.child(Rune.text(detail).font(cell).color(c.textBase)) }
            let value = item.value.filter { $0 != "{" && $0 != "}" }
            list = list.child(row().key("fact-\(i)").role(.listItem).label("\(item.label): \(value)")
                .positionInSet(i + 1, size: rows.count).wFull().py(7).centerY().gap(16)
                .child(Rune.text(item.label.uppercased()).font(caps).color(c.textMuted).a11yHidden())
                .child(spacer()).child(right.a11yHidden()))
        }
        return list
    }

    private func noteComparison<State>(_ key: String, _ panes: [(label: String, value: String)]) -> El<State> {
        var grid: El<State> = row().key(key).wFull().gap(10)
        let caps = noteCaps, cell = noteCell
        for (i, pane) in panes.enumerated() {
            let accent = i == 0 ? c.danger.fg : c.success.fg
            let header: El<State> = row().gap(6).centerY()
                .child(el().size(6).rounded(3).bg(accent))
                .child(Rune.text(pane.label.uppercased()).font(caps).color(accent))
            grid = grid.child(col().key("side-\(i)").role(.group).label(pane.label)
                .grow(1).shrink(1).minW(0).p(12).gap(6).rounded(8)
                .bg(c.layer02).border(1, c.borderWeak)
                .child(header.a11yHidden())
                .child(Rune.text(pane.value).wrapText().font(cell).color(c.textBase)))
        }
        return grid
    }

    private func noteSteps<State>(_ key: String, _ steps: [NoteStepRow]) -> El<State> {
        func complete(_ status: String) -> Bool {
            ["built", "done", "shipped", "merged"].contains { kitASCIIEqual(status, $0) }
        }
        let built = steps.reduce(0) { $0 + (complete($1.status) ? 1 : 0) }
        let summary = "\(built) of \(steps.count) built"
        var list: El<State> = col().key(key).role(.list).label(summary).wFull().p(12).gap(8)
            .rounded(8).bg(c.layer02).border(1, c.borderWeak)
            .child(Rune.text(summary).font(noteCaps).color(c.textMuted).a11yHidden())
        let title = text(TextStyle(size: 13.5, weight: 540))
        for (i, step) in steps.enumerated() {
            let tone = noteStatusColor(step.status)
            let dot: El<State> = el().size(textSize(9)).rounded(textSize(4.5))
            let label = [step.title, step.status, step.note].compactMap { $0 }.joined(separator: ", ")
            var line: El<State> = row().key("step-\(i)").role(.listItem).label(label)
                .positionInSet(i + 1, size: steps.count).wFull().gap(9).centerY()
                .child(complete(step.status) ? dot.bg(tone) : dot.border(1.5, tone))
                .child(Rune.text(step.title).font(title).color(c.textBase).a11yHidden())
            if let note = step.note {
                line = line.child(spacer()).child(Rune.text(note).font(ty.ui).color(c.textMuted).a11yHidden())
            }
            list = list.child(line)
        }
        return list
    }

    private func noteSize<State>(_ key: String, _ size: NoteSizeBar) -> El<State> {
        func tone(_ name: String) -> Color {
            if ["app", "core", "render"].contains(where: { kitASCIIEqual(name, $0) }) { return c.info.fg }
            if kitASCIIEqual(name, "tests") || kitASCIIEqual(name, "test") { return c.success.fg }
            if kitASCIIEqual(name, "docs") || kitASCIIEqual(name, "doc") { return c.warning.fg }
            return c.textMuted
        }
        // Compute proportions in Double so very large counts cannot overflow Int.
        let totals = size.parts.map { max(1, Double($0.additions) + Double($0.deletions)) }
        let grand = max(1, totals.reduce(0, +))
        var allocated = 0
        var blocks: El<State> = row().key("blocks").wFull().gap(3)
        var legend: El<State> = row().key("legend").wFull().gap(12).centerY()
        let label = text(TextStyle(size: 12, weight: 480))
        for (i, part) in size.parts.enumerated() {
            let share = i == size.parts.count - 1 ? 10 - allocated : Int((totals[i] / grand * 10).rounded())
            let count = min(10, max(1, share))
            let fill = tone(part.name)
            allocated += count
            for b in 0..<count {
                blocks = blocks.child(el().key("b-\(i)-\(b)").grow(1).h(8).rounded(2.5).bg(fill))
            }
            let words = "\(part.name) +\(part.additions) −\(part.deletions)"
            legend = legend.child(row().gap(5).centerY()
                .child(el().size(textSize(7)).rounded(2).bg(fill))
                .child(Rune.text(words).font(label).color(c.textBase)))
        }
        if let files = size.files { legend = legend.child(spacer()).child(Rune.text(files).font(noteCaps).color(c.textMuted)) }
        return col().key(key).role(.group).label("Change size").wFull().p(12).gap(8)
            .rounded(8).bg(c.layer02).border(1, c.borderWeak).child(blocks.a11yHidden()).child(legend)
    }

    private func noteCode<State>(
        _ key: String, title: String?, marks: [ClosedRange<Int>], lines: [String]
    ) -> El<State> {
        var card: El<State> = col().key(key).role(.code).wFull().rounded(8).bg(c.bgDeep).border(1, c.borderWeak)
        if let title {
            card = card.label(title)
                .child(row().wFull().px(12).py(7).bg(c.layer02)
                    .child(Rune.text(title).font(ty.ui).color(c.textMuted)))
                .child(el().wFull().h(1).bg(c.borderWeak))
        }
        let code = text(TextStyle(size: 12.2, weight: 430).family(.monospace).lh(19).features("'tnum' 1"))
        let ranges = LineSelection(ranges: marks).ranges
        var nextRange = 0
        var body: El<State> = col().wFull().py(6)
        for (index, line) in lines.enumerated() {
            let number = index + 1
            while nextRange < ranges.count && ranges[nextRange].upperBound < number { nextRange += 1 }
            let marked = nextRange < ranges.count && ranges[nextRange].contains(number)
            let color: Color?
            if line.hasPrefix("+") { color = c.success.fg }
            else if line.hasPrefix("-") { color = c.danger.fg }
            else { color = nil }
            let accent = color ?? (marked ? c.info.fg : nil)
            let gutter = number < 10 ? " \(number)" : String(number)
            body = body.child(row().key("line-\(number)").wFull().px(10).py(1.5).gap(8).centerY()
                .bg(accent?.alpha(0.12) ?? .transparent)
                .child(el().w(2.5).h(textSize(15)).rounded(1).bg(accent ?? .transparent))
                .child(Rune.text(gutter).font(code).color(c.textMuted).a11yHidden())
                .child(Rune.text(line).font(code).color(color ?? c.textBase)))
        }
        return card.child(body)
    }

    private func noteCallout<State>(_ key: String, label: String?, body: String) -> El<State> {
        var inner: El<State> = col().grow(1).shrink(1).gap(4)
        if let label {
            inner = inner.child(Rune.text(label.uppercased()).font(noteCaps).color(c.info.fg).a11yHidden())
        }
        inner = inner.child(markdown(body, key: "\(key)-md"))
        return row().key(key).role(.note).label(label ?? "Note").wFull().p(10).gap(10).rounded(6)
            .bg(c.info.fg.alpha(0.08))
            .child(el().w(3).hFull().rounded(1.5).bg(c.info.fg))
            .child(inner)
    }
}
