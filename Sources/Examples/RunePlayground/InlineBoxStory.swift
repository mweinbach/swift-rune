import Foundation
import Rune

public struct InlineBoxDemo: Sendable {
    public var align: InlineAlign
    public var narrow: Bool
    public var rtl: Bool
    public var opens: Int
    public var edits: Int

    public init(
        align: InlineAlign = .textCenter,
        narrow: Bool = false,
        rtl: Bool = false,
        opens: Int = 0,
        edits: Int = 0
    ) {
        self.align = align
        self.narrow = narrow
        self.rtl = rtl
        self.opens = opens
        self.edits = edits
    }
}

public func inlineBoxStory() -> Story<InlineBoxDemo> {
    Story(path: "Text/Inline boxes", { InlineBoxDemo() }, inlineBoxView)
        .trigger("a", "Cycle alignment") { s, _ in
            switch s.align {
            case .textCenter: s.align = .baseline
            case .baseline: s.align = .middle
            case .middle: s.align = .textTop
            case .textTop: s.align = .textBottom
            case .textBottom: s.align = .textCenter
            }
        }
        .trigger("w", "Toggle narrow wrap") { s, _ in s.narrow.toggle() }
        .trigger("d", "Toggle LTR / RTL") { s, _ in s.rtl.toggle() }
        .variant("Default") { _, _ in }
        .variant("Narrow wrap") { s, _ in s.narrow = true }
        .variant("Baseline") { s, _ in s.align = .baseline }
        .variant("RTL") { s, _ in s.rtl = true }
}

private func inlineAlignName(_ a: InlineAlign) -> String {
    switch a {
    case .baseline: return "Baseline"
    case .textCenter: return "TextCenter"
    case .middle: return "Middle"
    case .textTop: return "TextTop"
    case .textBottom: return "TextBottom"
    }
}

public func inlineBoxView(_ s: InlineBoxDemo, _ cx: inout Cx<InlineBoxDemo>) -> El<InlineBoxDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let accent2 = Tok.accent(4, dark: cx.systemDark)
    let dir: Direction = s.rtl ? .rtl : .ltr
    let cardW: Float = s.narrow ? 220.0 : 420.0

    let codeSlot = InlineBox.new(width: 84.0, height: 20.0).align(s.align)
    let actionSlot = InlineBox.new(width: 56.0, height: 20.0).align(s.align)
    let badgeSlot = InlineBox.new(width: 28.0, height: 28.0).align(s.align)

    var monoLabel = Tok.Typography.label
    monoLabel.family = .monospace

    let codeChip: El<InlineBoxDemo> = row()
        .key("inline-code-chip")
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .outline(width: 1, offset: 0, color: t.cardBorder)
        .role(.button)
        .label("Open config.toml")
        .focusable(true)
        .onClick { state in state.opens += 1 }
        .child(text("config.toml").font(monoLabel).color(t.text))

    let actionChip: El<InlineBoxDemo> = row()
        .key("inline-edit-chip")
        .center()
        .rounded(Tok.Radius.sm)
        .bg(accent)
        .role(.button)
        .label("Edit file")
        .focusable(true)
        .onClick { state in state.edits += 1 }
        .child(text("Edit ->").font(Tok.Typography.label).color(.white))

    let tallBadge: El<InlineBoxDemo> = row()
        .key("inline-tall-badge")
        .center()
        .rounded(14)
        .bg(accent2)
        .child(text("2x").font(Tok.Typography.label).color(.white))

    let proseEl: El<InlineBoxDemo>
    if s.rtl {
        let rtlBody = "افتح ملف  ثم اضغط  للتعديل داخل السطر."
        let at0 = "افتح ملف ".utf8.count
        let at1 = "افتح ملف  ثم اضغط ".utf8.count
        proseEl = text(rtlBody)
            .key("inline-prose")
            .wFull()
            .dir(dir)
            .font(Tok.Typography.body)
            .color(t.text)
            .wrap(.wrap)
            .selectable(true)
            .inline(at: at0, slot: codeSlot, child: codeChip)
            .inline(at: at1, slot: actionSlot, child: actionChip)
    } else {
        let body = "Open  to inspect settings, click  to apply changes, and check  for taller-box line growth."
        let at0 = "Open ".utf8.count
        let at1 = "Open  to inspect settings, click ".utf8.count
        let at2 = "Open  to inspect settings, click  to apply changes, and check ".utf8.count
        proseEl = text(body)
            .key("inline-prose")
            .wFull()
            .dir(dir)
            .font(Tok.Typography.body)
            .color(t.text)
            .wrap(.wrap)
            .selectable(true)
            .inline(at: at0, slot: codeSlot, child: codeChip)
            .inline(at: at1, slot: actionSlot, child: actionChip)
            .inline(at: at2, slot: badgeSlot, child: tallBadge)
    }

    func pill(_ key: String, _ label: String, on: Bool, _ f: @escaping (inout InlineBoxDemo) -> Void) -> El<InlineBoxDemo> {
        row()
            .key(key)
            .h(26)
            .px(10)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(on ? accent : t.controlTrack)
            .hover(on ? accent : t.hover)
            .child(text(label).font(Tok.Typography.label).color(on ? .white : t.text))
            .focusable(true)
            .role(.button)
            .label(label)
            .onClick(f)
    }

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(440)
                .gap(12)
                .child(
                    row()
                        .gap(6)
                        .centerY()
                        .child(pill("align-tc", "TextCenter", on: s.align == .textCenter) { $0.align = .textCenter })
                        .child(pill("align-base", "Baseline", on: s.align == .baseline) { $0.align = .baseline })
                        .child(pill("align-mid", "Middle", on: s.align == .middle) { $0.align = .middle })
                        .child(pill("wrap-toggle", s.narrow ? "Narrow" : "Wide", on: s.narrow) { $0.narrow.toggle() })
                        .child(pill("dir-toggle", s.rtl ? "RTL" : "LTR", on: s.rtl) { $0.rtl.toggle() })
                )
                .child(
                    col()
                        .w(cardW)
                        .p(14)
                        .gap(8)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(
                            text("InlineAlign::\(inlineAlignName(s.align)) · opens \(s.opens) · edits \(s.edits)")
                                .key("inline-status")
                                .font(Tok.Typography.label)
                                .color(t.textSecondary)
                        )
                        .child(proseEl)
                )
        )
}
