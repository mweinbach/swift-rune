import Foundation
import Rune

public struct TextIndentDemo: Sendable {
    public var proseIndent: Float
    public var rtl: Bool

    public init(proseIndent: Float = 24.0, rtl: Bool = false) {
        self.proseIndent = proseIndent
        self.rtl = rtl
    }
}

public func textIndentStory() -> Story<TextIndentDemo> {
    Story(path: "Text/Indent & hanging", { TextIndentDemo() }, textIndentView)
        .trigger("i", "Cycle indent") { s, _ in
            s.proseIndent = s.proseIndent < 20.0 ? 24.0 : (s.proseIndent < 36.0 ? 40.0 : 0.0)
        }
        .trigger("d", "Toggle LTR / RTL") { s, _ in s.rtl.toggle() }
        .variant("Default") { _, _ in }
        .variant("Wide indent") { s, _ in s.proseIndent = 40.0 }
        .variant("RTL") { s, _ in s.rtl = true }
}

public func textIndentView(_ s: TextIndentDemo, _ cx: inout Cx<TextIndentDemo>) -> El<TextIndentDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let dir: Direction = s.rtl ? .rtl : .ltr

    let prose = s.rtl
        ? "هذه فقرة نصية تبدأ بمسافة بادئة في السطر الأول فقط، بينما تعود الأسطر الملتفة اللاحقة إلى الحافة اليمنى للحاوية كما في معيار CSS."
        : "First-line indentation shifts only the opening line inward from the inline-start edge, while subsequent wrapped lines align cleanly along the column margin."

    let bib = s.rtl
        ? "المرجع الأول: يمتد السطر الأول إلى داخل الحاشية اليمنى باستخدام قيمة سالبة، وتصطف بقية الأسطر تحت عمود النص."
        : "Knuth, D. E., & Plass, M. F. (1981). Breaking paragraphs into lines. Software: Practice and Experience, 11(11), 1119–1184."

    let chatMsg = "10:42 Ada: Shipped hanging text_indent so compact chat rows put timestamp + author on line 0 while wrapped lines align cleanly under the message column."
    let chatSpans: [RichSpan] = [
        RichSpan(0..<5).color(t.textSecondary).mono(),
        RichSpan(6..<10).bold().color(accent),
    ]

    var proseEl: El<TextIndentDemo> = text(prose)
        .key("indent-prose")
        .wFull()
        .dir(dir)
        .font(Tok.Typography.body)
        .color(t.text)
        .wrap(.wrap)
        .selectable(true)
        .textIndent(s.proseIndent)
    if s.proseIndent == 0.0 {
        proseEl.setTextIndent(0.0)
    }

    let bibEl: El<TextIndentDemo> = text(bib)
        .pl(28)
        .key("indent-bib")
        .wFull()
        .dir(dir)
        .font(Tok.Typography.body)
        .color(t.text)
        .wrap(.wrap)
        .selectable(true)
        .textIndent(-28.0)

    let chatEl: El<TextIndentDemo> = rich(chatMsg, chatSpans)
        .key("indent-chat")
        .wFull()
        .pl(76)
        .font(Tok.Typography.body)
        .color(t.text)
        .wrap(.wrap)
        .selectable(true)
        .textIndent(-76.0)

    func pill(_ key: String, _ label: String, on: Bool, _ f: @escaping (inout TextIndentDemo) -> Void) -> El<TextIndentDemo> {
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
                        .child(pill("indent-0", "0 pt", on: s.proseIndent == 0.0) { $0.proseIndent = 0.0 })
                        .child(pill("indent-24", "24 pt", on: abs(s.proseIndent - 24.0) < 0.1) { $0.proseIndent = 24.0 })
                        .child(pill("indent-40", "40 pt", on: abs(s.proseIndent - 40.0) < 0.1) { $0.proseIndent = 40.0 })
                        .child(pill("indent-dir", s.rtl ? "RTL" : "LTR", on: s.rtl) { $0.rtl.toggle() })
                )
                .child(
                    col()
                        .wFull()
                        .p(12)
                        .gap(4)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(
                            text(String(format: "First-line indent · text_indent(%.0f)", s.proseIndent))
                                .font(Tok.Typography.label)
                                .color(t.textSecondary)
                        )
                        .child(proseEl)
                )
                .child(
                    col()
                        .wFull()
                        .p(12)
                        .gap(4)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(text("Bibliography · pl(28).text_indent(-28)").font(Tok.Typography.label).color(t.textSecondary))
                        .child(bibEl)
                )
                .child(
                    col()
                        .wFull()
                        .p(12)
                        .gap(4)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(text("Compact chat · pl(76).text_indent(-76)").font(Tok.Typography.label).color(t.textSecondary))
                        .child(chatEl)
                )
        )
}
