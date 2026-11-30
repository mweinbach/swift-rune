import Foundation
import Rune

public struct AnchorDemo: Sendable {
    public var older: Int
    public var showDetail: Bool
    public var listNoAnchor: Bool

    public init(older: Int = 0, showDetail: Bool = true, listNoAnchor: Bool = false) {
        self.older = older
        self.showDetail = showDetail
        self.listNoAnchor = listNoAnchor
    }
}

private func anchorRowKey(_ s: AnchorDemo, _ i: Int) -> String {
    if i == 0 {
        return "loading"
    } else if i <= s.older {
        return "older-\(s.older - i + 1)"
    } else if i == s.older + 1 {
        return "tall"
    } else {
        return "msg-\(i - s.older - 1)"
    }
}

private func anchorRowCount(_ s: AnchorDemo) -> Int {
    1 + s.older + 1 + 14
}

public func scrollAnchorStory() -> Story<AnchorDemo> {
    Story(path: "Lists/Scroll anchoring", { AnchorDemo() }, anchorDemoView)
        .trigger("p", "Prepend 5 rows") { s, _ in s.older += 5 }
        .trigger("d", "Toggle detail above passage") { s, _ in s.showDetail.toggle() }
        .trigger("a", "Toggle list no_scroll_anchor") { s, _ in s.listNoAnchor.toggle() }
        .variant("Placeholder opt-out") { _, _ in }
        .variant("Detail collapsed") { s, _ in s.showDetail = false }
        .variant("List no_scroll_anchor") { s, _ in s.listNoAnchor = true }
}

public func anchorDemoView(_ s: AnchorDemo, _ cx: inout Cx<AnchorDemo>) -> El<AnchorDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let accentOk = Tok.accent(4, dark: cx.systemDark)

    func btn(
        _ key: String,
        _ label: String,
        active: Bool,
        _ f: @escaping (inout AnchorDemo, inout Tx) -> Void
    ) -> El<AnchorDemo> {
        row()
            .key(key)
            .h(26)
            .px(10)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(active ? accent : t.controlTrack)
            .hover(active ? accent : t.hover)
            .child(text(label).font(Tok.Typography.label).color(active ? .white : t.text))
            .focusable(true)
            .role(.button)
            .label(label)
            .onClick(f)
    }

    let listLabel = s.listNoAnchor ? "List anchor: off" : "List anchor: on"
    let detailLabel = s.showDetail ? "Hide detail" : "Show detail"

    var rows: El<AnchorDemo> = col()
        .key("rows")
        .wFull()
        .gap(6)
        .p(8)
        .growth(GrowthSpec())
        .virtualRows(
            count: anchorRowCount(s),
            estimatedRowHeight: 44.0,
            key: { state, i in anchorRowKey(state, i) },
            build: { state, i in
                if i == 0 {
                    return row()
                        .wFull()
                        .h(34)
                        .px(10)
                        .centerY()
                        .justifyBetween()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .noScrollAnchor()
                        .child(text("Loading older messages…").font(Tok.Typography.label).color(t.textSecondary))
                        .child(text("no_scroll_anchor").font(Tok.Typography.label).color(t.textSecondary))
                } else if i <= state.older {
                    let n = state.older - i + 1
                    return row()
                        .wFull()
                        .h(36)
                        .px(10)
                        .centerY()
                        .rounded(Tok.Radius.sm)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(text("Earlier message #\(n)").font(Tok.Typography.body).color(t.text))
                } else if i == state.older + 1 {
                    var tall: El<AnchorDemo> = col()
                        .wFull()
                        .p(10)
                        .gap(8)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(
                            col()
                                .key("intro")
                                .wFull()
                                .h(180)
                                .p(8)
                                .rounded(Tok.Radius.sm)
                                .bg(t.controlTrack)
                                .child(text("Tall message (row 1) — top section").font(Tok.Typography.label).color(t.textSecondary))
                        )
                    if state.showDetail {
                        tall = tall.child(
                            col()
                                .key("detail")
                                .wFull()
                                .h(110)
                                .p(8)
                                .rounded(Tok.Radius.sm)
                                .bg(t.hover)
                                .outline(width: 1, offset: 0, color: t.cardBorder)
                                .child(text("Collapsible tool output (+110 pt)").font(Tok.Typography.label).color(t.text))
                        )
                    }
                    return tall
                        .child(
                            row()
                                .key("passage")
                                .wFull()
                                .h(40)
                                .px(10)
                                .centerY()
                                .rounded(Tok.Radius.sm)
                                .bg(accentOk)
                                .child(text("Current passage — stays anchored").font(Tok.Typography.body).color(.white))
                        )
                        .child(
                            col()
                                .key("tail")
                                .wFull()
                                .h(300)
                                .p(8)
                                .rounded(Tok.Radius.sm)
                                .bg(t.controlTrack)
                                .child(text("Trailing prose below current passage").font(Tok.Typography.label).color(t.textSecondary))
                        )
                } else {
                    let n = i - state.older - 1
                    return row()
                        .wFull()
                        .h(36)
                        .px(10)
                        .centerY()
                        .rounded(Tok.Radius.sm)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(text("Follow-up message #\(n)").font(Tok.Typography.body).color(t.text))
                }
            }
        )

    if s.listNoAnchor {
        rows = rows.noScrollAnchor()
    }

    let viewport: El<AnchorDemo> = col()
        .key("feed")
        .w(440)
        .h(260)
        .rounded(Tok.Radius.md)
        .bg(t.bg)
        .outline(width: 1, offset: 0, color: t.cardBorder)
        .scroll()
        .scrollAnchor()
        .child(rows)

    return col()
        .wFull()
        .hFull()
        .center()
        .gap(10)
        .p(16)
        .child(
            row()
                .gap(6)
                .centerY()
                .child(btn("prepend", "Prepend 5 rows", active: false) { state, _ in state.older += 5 })
                .child(btn("jump-passage", "Jump to passage", active: false) { _, tx in tx.scrollKeyTo("tall/passage", at: 24.0) })
                .child(btn("toggle-detail", detailLabel, active: s.showDetail) { state, _ in state.showDetail.toggle() })
                .child(btn("toggle-list-anchor", listLabel, active: s.listNoAnchor) { state, _ in state.listNoAnchor.toggle() })
        )
        .child(viewport)
        .child(
            el()
                .w(440)
                .child(
                    text("Prepended: \(s.older) · detail: \(s.showDetail ? "shown" : "hidden") · list anchor: \(s.listNoAnchor ? "off" : "on")")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                )
        )
}
