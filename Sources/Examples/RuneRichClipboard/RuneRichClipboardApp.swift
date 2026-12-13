import Foundation
import Rune

public let sampleHitTestText: String = "Click here or right-click the field to hit-test a UTF-8 byte offset."

public let colorSwatches: [(key: String, label: String, code: String)] = [
    ("color-red", "Red text colour", "#e05252"),
    ("color-amber", "Amber text colour", "#e09f3e"),
    ("color-green", "Green text colour", "#3fb950"),
    ("color-blue", "Blue text colour", "#3b82f6"),
]

public let markdownSampleText: String =
    "Plain Markdown notes (display-only LineFill):\n"
    + "```rust\n"
    + "let pills = PillStyle::new().ring(border, 1.0).radius(999.0);\n"
    + "let fill = LineFill::new(start, end).bg(code_bg);\n"
    + "```\n"
    + "> Quotes draw a left vertical bar across wrapped lines without changing TextEdit."

public func badgePixels(bg: [UInt8], fg: [UInt8], stripe: [UInt8]) -> Pixels {
    let w = 16
    let h = 16
    var data = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let dx = Float(x) - 7.5
            let dy = Float(y) - 7.5
            let r2 = dx * dx + dy * dy
            let px: [UInt8]
            if r2 > 58.0 {
                px = [0, 0, 0, 0]
            } else if (x == 4 || x == 11) && (4...11).contains(y) {
                px = fg
            } else if y == 5 && (5...10).contains(x) {
                px = stripe
            } else if y == 7 && (6...9).contains(x) {
                px = fg
            } else {
                px = bg
            }
            let i = (y * w + x) * 4
            data[i] = px[0]
            data[i + 1] = px[1]
            data[i + 2] = px[2]
            data[i + 3] = px[3]
        }
    }
    let pixels = Pixels()
    pixels.set(width: UInt32(w), height: UInt32(h), rgba: data)
    return pixels
}

public struct RichClipboardState: Sendable {
    public var field: TextEdit
    public var notes: TextEdit
    public var gmailLogo: Pixels
    public var githubLogo: Pixels
    /// Whether the field marks misspelled words and shows suggestions in its menu.
    public var spellcheck: Bool
    /// How the last paste or read arrived, and what it held.
    public var last: (String, ClipboardContent)?
    /// Last observed OS clipboard revision counter (`nil` where unsupported).
    public var revision: UInt64?
    /// Last hit-tested target and UTF-8 byte offset from `Tx.textOffsetAt`.
    public var hit: (String, Int)?
    /// Last Copy/Cut observed by `El.onInputCopy`: `(cut, plainPayload)`.
    public var lastCopy: (Bool, String)?
    /// Last mention pill inspected via `El.onPillPress`: `(id, [x, y])`.
    public var inspectedPill: (String, [Float])?
    /// Live `(anchor, focus)` and event count updated in the same frame by `El.onInputSelection`.
    public var selectionReadout: (Int, Int)
    public var selectionEvents: Int
    /// macOS Option-as-Alt mode applied to the custom `El.imeCursor` caret when active.
    public var optionAsAlt: OptionAsAlt
    /// Whether the custom `El.imeCursor` caret is active instead of the text fields.
    public var customCaret: Bool
    /// Optional injected clipboard preserved for direct headless parity tests.
    public var clipboard: Clipboard

    public init(clipboard: Clipboard = Clipboard.shared) {
        self.field = TextEdit("").rich(true).allowColor(true)
        self.notes = TextEdit(markdownSampleText)
        self.gmailLogo = badgePixels(bg: [234, 67, 53, 255], fg: [255, 255, 255, 255], stripe: [251, 188, 5, 255])
        self.githubLogo = badgePixels(bg: [36, 41, 47, 255], fg: [255, 255, 255, 255], stripe: [139, 148, 158, 255])
        self.spellcheck = true
        self.last = nil
        self.revision = clipboard.kind == .memory ? clipboard.revision() : Clipboard.revision()
        self.hit = nil
        self.lastCopy = nil
        self.inspectedPill = nil
        self.selectionReadout = (0, 0)
        self.selectionEvents = 0
        self.optionAsAlt = .none
        self.customCaret = false
        self.clipboard = clipboard
    }

    public func currentRevision() -> UInt64? {
        clipboard.kind == .memory ? clipboard.revision() : Clipboard.revision()
    }

    public mutating func decorationsScene() {
        var edit = TextEdit("Draft with ").rich(true).allowColor(true)
        edit.insertPill(id: "app:gmail", label: "@Gmail")
        edit.insert(" and ")
        edit.insertPill(id: "app:github", label: "@GitHub")
        edit.insert(" capsule chips.")
        self.field = edit
    }

    public mutating func pillCopyScene() {
        var edit = TextEdit("Open ").rich(true).allowColor(true)
        edit.insertPill(id: "app:gmail", label: "@Gmail")
        edit.insert(" or ")
        edit.insertPill(id: "app:github", label: "@GitHub")
        edit.insert(" now.")
        edit.setSelection(anchor: 0, focus: edit.text.utf8.count)
        self.field = edit
    }

    public mutating func imeOptionAsAltScene() {
        self.customCaret = true
        self.optionAsAlt = .left
    }
}

public func servicePillPayload(_ id: String) -> String? {
    switch id {
    case "app:gmail": return "https://mail.google.com"
    case "app:github": return "https://github.com"
    default: return nil
    }
}

/// Find fenced code-block and `>`-quote byte ranges in plain Markdown text for `El.lineFills`.
public func markdownLineFills(_ src: String, codeBg: Color, quoteBar: Color) -> [LineFill] {
    var fills: [LineFill] = []
    var offset = 0
    var fenceStart: Int? = nil
    var quoteRun: (Int, Int)? = nil

    var idx = src.startIndex
    while idx < src.endIndex {
        let nextIdx: String.Index
        if let nl = src[idx...].firstIndex(of: "\n") {
            nextIdx = src.index(after: nl)
        } else {
            nextIdx = src.endIndex
        }
        let raw = src[idx..<nextIdx]
        let lineStart = offset
        let lineEnd = offset + raw.utf8.count
        offset = lineEnd
        idx = nextIdx

        let trimmed = raw.drop(while: { $0 == " " || $0 == "\t" })
        if trimmed.hasPrefix("```") {
            if let (qs, qe) = quoteRun {
                quoteRun = nil
                fills.append(LineFill.new(start: qs, end: qe).leftBar(width: 2.5, color: quoteBar))
            }
            if let start = fenceStart {
                fenceStart = nil
                fills.append(LineFill.new(start: start, end: lineEnd).bg(codeBg).radius(6.0))
            } else {
                fenceStart = lineStart
            }
        } else if fenceStart == nil && trimmed.hasPrefix(">") {
            if let (qs, _) = quoteRun {
                quoteRun = (qs, lineEnd)
            } else {
                quoteRun = (lineStart, lineEnd)
            }
        } else if fenceStart == nil, let (qs, qe) = quoteRun {
            quoteRun = nil
            fills.append(LineFill.new(start: qs, end: qe).leftBar(width: 2.5, color: quoteBar))
        }
    }

    if let start = fenceStart {
        fills.append(LineFill.new(start: start, end: src.utf8.count).bg(codeBg).radius(6.0))
    }
    if let (qs, qe) = quoteRun {
        fills.append(LineFill.new(start: qs, end: qe).leftBar(width: 2.5, color: quoteBar))
    }
    return fills
}

public func servicePillStyle(_ id: String) -> PillStyle {
    switch id {
    case "app:gmail":
        return PillStyle()
            .bg(Color(r: 0.92, g: 0.26, b: 0.21, a: 0.16))
            .fg(Color(r: 1.0, g: 0.72, b: 0.69, a: 1.0))
            .ring(Color(r: 0.92, g: 0.26, b: 0.21, a: 0.65), width: 1.0)
            .radius(999.0)
    case "app:github":
        return PillStyle()
            .bg(Color(r: 0.55, g: 0.62, b: 0.72, a: 0.16))
            .fg(Color(r: 0.88, g: 0.92, b: 0.98, a: 1.0))
            .ring(Color(r: 0.55, g: 0.62, b: 0.72, a: 0.65), width: 1.0)
            .radius(999.0)
    default:
        return PillStyle().radius(6.0)
    }
}

public func sampleRichPayload() -> RichClipboardPayload {
    RichClipboardPayload(
        text: "Rune copies bold, italic and coloured text.",
        html: #"Rune copies <b>bold</b>, <i>italic</i> and <span style="color:#e05252">coloured</span> text."#,
        rtf: #"{\rtf1\ansi{\fonttbl\f0\fswiss Helvetica;}\f0 Rune copies {\b bold}, {\i italic} and coloured text.}"#
    )
}

public func recordSeen(_ s: inout RichClipboardState, how: String, content: ClipboardContent) {
    let htmlLen = content.html.map { "\($0.utf8.count)" } ?? "nil"
    let rtfLen = content.rtf.map { "\($0.utf8.count)" } ?? "nil"
    print("\(how): text \(content.text.utf8.count) bytes, html \(htmlLen) bytes, rtf \(rtfLen) bytes")
    if let html = content.html {
        print(html)
    }
    s.last = (how, content)
    s.revision = s.currentRevision()
}

public func revisionStatus(_ revision: UInt64?) -> String {
    if let n = revision {
        return "Clipboard revision: \(n)"
    }
    return "Clipboard revision: unavailable"
}

public func hitStatus(_ s: RichClipboardState) -> String {
    guard let (target, offset) = s.hit else {
        return "Hit offset: none (click sample text or right-click the field)"
    }
    let src = target == "field" ? s.field.text : sampleHitTestText
    let utf8 = src.utf8
    let clamped = min(max(0, offset), utf8.count)
    let startIdx = utf8.index(utf8.startIndex, offsetBy: clamped)
    let tail = String(src[startIdx...])
    let next = tail.first.map { "'\($0)'" } ?? "<end>"
    return "Hit offset (\(target)): byte \(offset) / \(utf8.count) (next \(next))"
}

public func richSummary(_ last: (String, ClipboardContent)?) -> (String, String) {
    guard let (how, content) = last else {
        return ("Paste formatted text into the field", "")
    }
    func form(_ name: String, _ str: String?) -> String {
        if let str { return "\(name) \(str.utf8.count) B" }
        return "no \(name)"
    }
    let own = content.hasOwnPills ? ", own pills" : ""
    let head = "\(how): text \(content.text.utf8.count) B, \(form("HTML", content.html)), \(form("RTF", content.rtf))\(own)"
    let preview = String((content.html ?? "").prefix(400))
    return (head, preview)
}

public func copyStatus(_ lastCopy: (Bool, String)?) -> String {
    guard let (cut, plain) = lastCopy else {
        return "Copy a @Gmail or @GitHub pill to export its URL payload while keeping the pill on paste."
    }
    return "Last \(cut ? "cut" : "copy"): \(plain)"
}

public func pillStatus(_ inspected: (String, [Float])?) -> String {
    guard let (id, pt) = inspected, pt.count >= 2 else {
        return "Click a @Gmail or @GitHub pill to inspect it via on_pill_press (Shift+click extends selection)."
    }
    let x = String(format: "%.0f", pt[0])
    let y = String(format: "%.0f", pt[1])
    if let url = servicePillPayload(id) {
        return "Inspected pill \(id) (\(url)) at (\(x), \(y))"
    }
    return "Inspected pill \(id) at (\(x), \(y))"
}

public func selectionStatus(_ readout: (Int, Int), moves: Int) -> String {
    let (anchor, focus) = readout
    if anchor == focus {
        return "Selection: caret at byte \(focus) (\(moves) moves)"
    }
    let a = min(anchor, focus)
    let b = max(anchor, focus)
    return "Selection: bytes \(a)..\(b) (anchor \(anchor), focus \(focus), \(moves) moves)"
}

public func optionAsAltLabel(_ mode: OptionAsAlt) -> String {
    switch mode {
    case .none: return "Off"
    case .left: return "Left"
    case .right: return "Right"
    case .both: return "Both"
    }
}

private func optionRadio(key: String, mode: OptionAsAlt, active: Bool) -> El<RichClipboardState> {
    let t = Tok.theme(dark: true)
    return row()
        .key(key)
        .role(.radio)
        .label("Option as Alt: \(optionAsAltLabel(mode))")
        .checked(active)
        .focusable(true)
        .pressOnReturn()
        .p(Tok.Space.S2)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(active ? 2.0 : 1.0, active ? t.text : t.cardBorder)
        .child(text(optionAsAltLabel(mode)).font(Tok.Typography.label).color(t.text))
        .onClick { state, tx in
            tx.blur()
            state.customCaret = true
            state.optionAsAlt = mode
        }
}

func richButton(
    key: String,
    label: String,
    action: @escaping (inout RichClipboardState, inout Tx) -> Void
) -> El<RichClipboardState> {
    let t = Tok.theme(dark: true)
    return row()
        .key(key)
        .role(.button)
        .p(Tok.Space.S2)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1.0, t.cardBorder)
        .child(text(label).font(Tok.Typography.label).color(t.text))
        .onClick(action)
}

private func swatchButton(key: String, label: String, code: String, active: Bool) -> El<RichClipboardState> {
    let t = Tok.theme(dark: true)
    let fill = Color.hex(code) ?? t.text
    return row()
        .key(key)
        .role(.button)
        .label(label)
        .center()
        .size(26.0, 26.0)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(active ? 2.0 : 1.0, active ? t.text : t.cardBorder)
        .child(el().size(14.0, 14.0).rounded(3.0).bg(fill))
        .onClick { state in
            let next: String? = (state.field.activeColor == code) ? nil : code
            state.field.setColor(next)
        }
}

private func selectionBar(selRects: [[Float]], activeColor: String?) -> El<RichClipboardState>? {
    guard !selRects.isEmpty else { return nil }
    var x0 = Float.infinity
    var y0 = Float.infinity
    var x1 = -Float.infinity
    var y1 = -Float.infinity
    for rect in selRects where rect.count >= 4 {
        x0 = min(x0, rect[0])
        y0 = min(y0, rect[1])
        x1 = max(x1, rect[0] + rect[2])
        y1 = max(y1, rect[1] + rect[3])
    }
    guard x0.isFinite, y0.isFinite else { return nil }
    let barW: Float = 128.0
    let barH: Float = 34.0
    let barX = max(8.0, (x0 + x1) * 0.5 - barW * 0.5)
    let barY = y0 >= barH + 64.0 ? (y0 - barH - 6.0) : (y1 + 6.0)
    let t = Tok.theme(dark: true)
    return row()
        .key("selection-bar")
        .role(.toolbar)
        .label("Selection formatting")
        .keepsTextSelection()
        .raise()
        .absolute(x: barX, y: barY)
        .gap(Tok.Space.S1)
        .p(Tok.Space.S1)
        .centerY()
        .rounded(Tok.Radius.md)
        .bg(t.bg)
        .border(1.0, t.cardBorder)
        .child(richButton(key: "float-bold", label: "B") { s, _ in s.field.toggleMark(.bold) })
        .child(richButton(key: "float-italic", label: "I") { s, _ in s.field.toggleMark(.italic) })
        .child(swatchButton(key: "float-color-red", label: "Highlight red", code: "#e05252", active: activeColor == "#e05252"))
}

private func utf8Range(of needle: String, in haystack: String) -> Range<Int>? {
    guard let r = haystack.range(of: needle) else { return nil }
    let start = haystack.utf8.distance(from: haystack.startIndex, to: r.lowerBound)
    let end = start + needle.utf8.count
    return start..<end
}

public func richClipboardView(_ s: RichClipboardState, _ cx: inout Cx<RichClipboardState>) -> El<RichClipboardState> {
    let t = Tok.theme(dark: true)
    let (head, preview) = richSummary(s.last)
    let activeColor = s.field.activeColor
    let selRects = cx.fieldSelectionRects("field")

    var toolbar: El<RichClipboardState> = row()
        .key("toolbar")
        .gap(Tok.Space.S2)
        .centerY()
        .child(richButton(key: "bold", label: "B") { state, _ in
            state.field.toggleMark(.bold)
        })
    for swatch in colorSwatches {
        toolbar = toolbar.child(
            swatchButton(key: swatch.key, label: swatch.label, code: swatch.code, active: activeColor == swatch.code)
        )
    }
    toolbar = toolbar
        .child(richButton(key: "color-clear", label: "Reset colour") { state, _ in
            state.field.setColor(nil)
        })
        .child(richButton(key: "mention-gmail", label: "@Gmail") { state, _ in
            state.field.undoGroup { e in
                e.insertPill(id: "app:gmail", label: "@Gmail")
                e.insert(" ")
            }
        })
        .child(richButton(key: "mention-github", label: "@GitHub") { state, _ in
            state.field.undoGroup { e in
                e.insertPill(id: "app:github", label: "@GitHub")
                e.insert(" ")
            }
        })

    let gmail = s.gmailLogo
    let github = s.githubLogo
    let field: El<RichClipboardState> = textInput(key: "field", \RichClipboardState.field)
        .label("Rich text editor")
        .wFull()
        .minH(68)
        .p(Tok.Space.S2)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, t.cardBorder)
        .font(Tok.Typography.body)
        .color(t.text)
        .spellcheck(s.spellcheck)
        .pillStyle(servicePillStyle)
        .pillImage { id in
            switch id {
            case "app:gmail": return gmail
            case "app:github": return github
            default: return nil
            }
        }
        .pillCopyText(servicePillPayload)
        .onPillPress { state, id, press, _ in
            state.inspectedPill = (id, [press.local.x, press.local.y])
            return true
        }
        .onInputSelection { state, _ in
            state.selectionReadout = (state.field.anchor, state.field.cursor)
            state.selectionEvents += 1
        }
        .onInputCopy { state, cut, _ in
            let plain = state.field.selectedWithPills(servicePillPayload)
            state.lastCopy = (cut, plain)
            return nil
        }
        .onInputPaste { state, content, _ in
            recordSeen(&state, how: "Pasted", content: content)
            return false
        }
        .onSecondaryPressLocal { (_: inout RichClipboardState, p: PointerPress, tx: inout Tx) in
            tx.textOffsetAt("field", x: p.window.x, y: p.window.y) { (st: inout RichClipboardState, at: Int?, _) in
                st.hit = at.map { ("field", $0) }
            }
        }

    let sampleLine: El<RichClipboardState> = text(sampleHitTestText)
        .key("sample")
        .font(Tok.Typography.body)
        .color(t.textSecondary)
        .wFull()
        .wrap(.wrap)
        .onDrag { _, drag, tx in
            if drag.phase == .down {
                tx.textOffsetAt("sample", x: drag.window.x, y: drag.window.y) { (st: inout RichClipboardState, at: Int?, _) in
                    st.hit = at.map { ("sample", $0) }
                }
            }
        }
        .onSecondaryPressLocal { (_: inout RichClipboardState, p: PointerPress, tx: inout Tx) in
            tx.textOffsetAt("sample", x: p.window.x, y: p.window.y) { (st: inout RichClipboardState, at: Int?, _) in
                st.hit = at.map { ("sample", $0) }
            }
        }

    let codeBg = Color(r: 0.25, g: 0.45, b: 0.85, a: 0.14)
    let quoteBar = Color(r: 0.88, g: 0.62, b: 0.24, a: 0.85)
    let noteFills = markdownLineFills(s.notes.text, codeBg: codeBg, quoteBar: quoteBar)
    let notesField: El<RichClipboardState> = textInput(key: "markdown-field", \RichClipboardState.notes)
        .wFull()
        .minH(116)
        .p(Tok.Space.S2)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, t.cardBorder)
        .font(Tok.Typography.body)
        .color(t.text)
        .lineFills(noteFills)

    let staticCaption = "Static chips: @Gmail and @GitHub"
    var staticPills: El<RichClipboardState> = text(staticCaption)
        .key("static-pills")
        .font(Tok.Typography.label)
        .color(t.textSecondary)
    if let r = utf8Range(of: "@Gmail", in: staticCaption) {
        staticPills = staticPills.pillWithImage(r, servicePillStyle("app:gmail"), s.gmailLogo)
    }
    if let r = utf8Range(of: "@GitHub", in: staticCaption) {
        staticPills = staticPills.pillWithImage(r, servicePillStyle("app:github"), s.githubLogo)
    }

    // Adjacent padded SpanBox search-filter chips: squared inner corners, rounded outer corners.
    let filterSrc = "Filters: from:ada  in:#general"
    let fkRange = utf8Range(of: "from:", in: filterSrc) ?? 0..<0
    let fvRange = fkRange.upperBound..<(fkRange.upperBound + "ada".utf8.count)
    let ikRange = utf8Range(of: "in:", in: filterSrc) ?? 0..<0
    let ivRange = ikRange.upperBound..<(ikRange.upperBound + "#general".utf8.count)
    let keyBox = SpanBox.new()
        .bg(Color(r: 0.24, g: 0.28, b: 0.36, a: 0.9))
        .pad(6.0, 4.0)
        .corners(4.0, 0.0, 0.0, 4.0)
    let valBox = SpanBox.new()
        .bg(Color(r: 0.16, g: 0.42, b: 0.78, a: 0.45))
        .pad(4.0, 6.0)
        .corners(0.0, 4.0, 4.0, 0.0)
        .border(Color(r: 0.38, g: 0.66, b: 1.0, a: 0.7), width: 1.0)
    let filterChips: El<RichClipboardState> = rich(filterSrc, [
        RichSpan(fkRange).color(t.textSecondary),
        RichSpan(fvRange).bold().color(t.text),
        RichSpan(ikRange).color(t.textSecondary),
        RichSpan(ivRange).bold().color(t.text),
    ])
        .key("filter-chips")
        .font(Tok.Typography.label)
        .color(t.textSecondary)
        .selectable(true)
        .spanBoxes([(fkRange, keyBox), (fvRange, valBox), (ikRange, keyBox), (ivRange, valBox)])

    // Overline coexisting with underline and strikethrough, plus a wrapped overline run.
    let overlineSrc = "OVER + BOTH (over/strike/under) and a wrapped overline segment across narrow widths"
    let overRange = 0..<"OVER".utf8.count
    let bothRange = utf8Range(of: "BOTH", in: overlineSrc) ?? 0..<0
    let wrapStart = utf8Range(of: "wrapped", in: overlineSrc)?.lowerBound ?? 0
    let wrapRange = wrapStart..<overlineSrc.utf8.count
    let overColor = Color(r: 0.94, g: 0.56, b: 0.24, a: 1.0)
    let overlineSample: El<RichClipboardState> = rich(overlineSrc, [
        RichSpan(overRange).bold().color(overColor),
        RichSpan(bothRange).underline(color: Color(r: 0.35, g: 0.68, b: 1, a: 1)),
    ])
        .key("overline-sample")
        .font(Tok.Typography.label)
        .color(t.textSecondary)
        .wFull()
        .wrap(.wrap)
        .strike(bothRange, Color(r: 0.4, g: 0.85, b: 0.5, a: 1.0))
        .overline(overRange, nil)
        .overlines([(bothRange, overColor), (wrapRange, overColor)])

    let htmlOut = s.field.toHTML()
    var optionRow: El<RichClipboardState> = row()
        .key("option-as-alt-row")
        .gap(Tok.Space.S2)
        .centerY()
        .child(text("macOS Option-as-Alt:").font(Tok.Typography.label).color(t.textSecondary))
        .child(
            row()
                .key("option-as-alt-group")
                .role(.radiogroup)
                .label("macOS Option-as-Alt")
                .gap(Tok.Space.S1)
                .child(optionRadio(key: "opt-none", mode: .none, active: s.optionAsAlt == .none))
                .child(optionRadio(key: "opt-left", mode: .left, active: s.optionAsAlt == .left))
                .child(optionRadio(key: "opt-right", mode: .right, active: s.optionAsAlt == .right))
                .child(optionRadio(key: "opt-both", mode: .both, active: s.optionAsAlt == .both))
        )
    if s.customCaret {
        optionRow = optionRow.child(
            el()
                .key("custom-ime-caret")
                .size(2.0, 16.0)
                .bg(t.text)
                .imeCursor()
                .imeOptionAsAltMode(s.optionAsAlt)
        )
    }

    var root: El<RichClipboardState> = col()
        .sizeFull()
        .p(Tok.Space.S6)
        .gap(Tok.Space.S3)
        .bg(t.bg)
        .onSpellcheck(s.spellcheck) { state, on, _ in
            state.spellcheck = on
        }
        .onSpellcheckLanguages { _, _, _ in }
        .child(toolbar)
        .child(field)
        .child(staticPills)
        .child(filterChips)
        .child(overlineSample)
        .child(notesField)
        .child(sampleLine)
        .child(text(hitStatus(s)).key("hit-offset").font(Tok.Typography.label).color(t.textSecondary))
        .child(
            row()
                .gap(Tok.Space.S2)
                .child(richButton(key: "copy", label: "Copy formatted") { _, tx in
                    tx.copyRich(sampleRichPayload())
                })
                .child(richButton(key: "read", label: "Read clipboard") { state, tx in
                    if state.clipboard !== Clipboard.shared {
                        let payload = state.clipboard.readRich()
                        recordSeen(&state, how: "Read", content: payload.content)
                    } else {
                        tx.readClipboard { (st: inout RichClipboardState, content: ClipboardContent, _) in
                            recordSeen(&st, how: "Read", content: content)
                        }
                    }
                })
                .child(richButton(key: "check-revision", label: "Check revision") { state, _ in
                    state.revision = state.currentRevision()
                })
        )
        .child(optionRow)
        .child(text(revisionStatus(s.revision)).key("revision").font(Tok.Typography.label).color(t.textSecondary))
        .child(text(pillStatus(s.inspectedPill)).key("pill-status").font(Tok.Typography.label).color(t.textSecondary).wFull())
        .child(text(selectionStatus(s.selectionReadout, moves: s.selectionEvents)).key("selection-status").font(Tok.Typography.label).color(t.textSecondary).wFull())
        .child(text(copyStatus(s.lastCopy)).key("copy-status").font(Tok.Typography.label).color(t.textSecondary).wFull())
        .child(text(head).key("summary").font(Tok.Typography.body).color(t.textSecondary))
        .child(text(preview).key("preview").font(Tok.Typography.label).color(t.textSecondary).wFull())
        .child(text(htmlOut).key("html-out").font(Tok.Typography.label).color(t.textSecondary).wFull())

    if let bar = selectionBar(selRects: selRects, activeColor: activeColor) {
        root = root.child(bar)
    }
    return root
}

@main
public enum RuneRichClipboardApp {
    public static func makeSpec() -> AppSpec<RichClipboardState> {
        AppSpec<RichClipboardState>(
            title: "Rich Clipboard",
            size: Vec2(560, 620),
            state: RichClipboardState(),
            view: richClipboardView
        )
        .scene("selected") { state, tx in
            var edit = TextEdit("Rune copies bold, italic and coloured text.").rich(true)
            edit.setSelection(anchor: 12, focus: 24)
            state.field = edit
            tx.focus("field")
        }
        .scene("decorations") { state, _ in
            state.decorationsScene()
        }
        .scene("pill-copy") { state, tx in
            state.pillCopyScene()
            tx.focus("field")
        }
        .scene("ime-option-as-alt") { state, tx in
            state.imeOptionAsAltScene()
            tx.blur()
        }
    }

    @MainActor
    public static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
