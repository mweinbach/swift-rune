import Foundation
import Rune

public struct HoverPressDemo: Sendable {
    public var popupOpen: Bool = false
    public var passThrough: Bool = false
    public var hoverHits: Int = 0
    public var presses: Int = 0

    public init(popupOpen: Bool = false, passThrough: Bool = false, hoverHits: Int = 0, presses: Int = 0) {
        self.popupOpen = popupOpen
        self.passThrough = passThrough
        self.hoverHits = hoverHits
        self.presses = presses
    }
}

public func hoverPressStory() -> Story<HoverPressDemo> {
    Story(path: "Controls/Buttons/Hover & press", { HoverPressDemo() }, hoverPressView)
        .trigger("p", "Toggle popup cover") { s, _ in s.popupOpen.toggle() }
        .trigger("t", "Toggle hover_passes_below") { s, _ in s.passThrough.toggle() }
        .variant("Closed") { _, _ in }
        .variant("Popup blocking") { s, _ in
            s.popupOpen = true
            s.passThrough = false
        }
        .variant("Pass-through cover") { s, _ in
            s.popupOpen = true
            s.passThrough = true
        }
}

public func hoverPressView(_ s: HoverPressDemo, _ cx: inout Cx<HoverPressDemo>) -> El<HoverPressDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let accentHover = Color.hex("#274DEA") ?? accent
    let accentPress = Color.hex("#1A34A8") ?? accent
    let gradTop = Color.hex("#4F46E5") ?? accent
    let gradBot = Color.hex("#0EA5E9") ?? accent
    let pressDown = Anim<Float>.tween(duration: 0.08, easing: .easeOut)
    let pressUp = Anim<Float>.tween(duration: 0.16, easing: .easeOut)

    let solidBtn: El<HoverPressDemo> = row()
        .key("solid-btn")
        .h(34)
        .px(14)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(accent)
        .hoverFill(accentHover)
        .pressFill(accentPress)
        .border(1.5, accentHover)
        .hoverBorder(accentPress)
        .pressBorder(.white)
        .pressMotion(pressDown, pressUp)
        .role(.button)
        .label("Accent replacement")
        .focusable(true)
        .onClick { state in state.presses += 1 }
        .child(text("Accent").font(Tok.Typography.label).color(.white))

    let quietBtn: El<HoverPressDemo> = row()
        .key("quiet-btn")
        .h(34)
        .px(14)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(.transparent)
        .hoverFill(t.controlTrack)
        .pressFill(t.hover)
        .border(1.0, .transparent)
        .hoverBorder(t.cardBorder)
        .pressBorder(accent)
        .pressMotion(pressDown, pressUp)
        .role(.button)
        .label("Quiet replacement")
        .focusable(true)
        .onClick { state in state.presses += 1 }
        .child(text("Quiet").font(Tok.Typography.label).color(t.text))

    let gradBtn: El<HoverPressDemo> = row()
        .key("grad-btn")
        .h(34)
        .px(14)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(gradTop)
        .gradient(gradTop, gradBot)
        .hoverFill(accentHover)
        .pressFill(.transparent)
        .border(1.0, t.cardBorder)
        .hoverBorder(.white)
        .pressBorder(accent)
        .pressMotion(pressDown, pressUp)
        .role(.button)
        .label("Gradient to flat")
        .focusable(true)
        .onClick { state in state.presses += 1 }
        .child(text("Gradient → flat").font(Tok.Typography.label).color(.white))

    func underRow(_ key: String, _ label: String) -> El<HoverPressDemo> {
        row()
            .key(key)
            .wFull()
            .h(34)
            .px(12)
            .centerY()
            .justifyBetween()
            .rounded(Tok.Radius.sm)
            .bg(t.card)
            .hoverFill(t.controlTrack)
            .pressFill(t.hover)
            .border(1.0, t.cardBorder)
            .hoverBorder(accent)
            .focusHighlight(accent.alpha(0.18))
            .role(.button)
            .label(label)
            .focusable(true)
            .onHover { state, entered, _ in
                if entered { state.hoverHits += 1 }
            }
            .onClick { state in state.presses += 1 }
            .child(text(label).font(Tok.Typography.body).color(t.text))
            .child(text("hover + focus_highlight").font(Tok.Typography.label).color(t.textSecondary))
    }

    var list: El<HoverPressDemo> = col()
        .key("under-list")
        .wFull()
        .gap(6)
        .child(underRow("under-row-0", "Row beneath popup"))
        .child(underRow("under-row-1", "Uncovered row below"))

    if s.popupOpen {
        var cover: El<HoverPressDemo> = col()
            .key("popup-cover")
            .absolute(x: 8, y: -4)
            .w(220)
            .h(44)
            .px(12)
            .centerY()
            .rounded(Tok.Radius.md)
            .bg(t.card.alpha(0.95))
            .border(1.0, accent)
            .shadow(y: 4, blur: 12, color: t.shadowSoft)
            .transition(.opacity)
            .hit()
            .child(
                text(s.passThrough ? "Pass-through cover" : "Popup cover (.hit() blocks hover)")
                    .font(Tok.Typography.label)
                    .color(t.text)
            )
        if s.passThrough {
            cover = cover.hoverPassesBelow()
        }
        list = list.child(cover)
    }

    let toggleBtn: El<HoverPressDemo> = row()
        .key("toggle-popup")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.popupOpen ? accent : t.controlTrack)
        .hoverFill(s.popupOpen ? accentHover : t.hover)
        .role(.button)
        .label("Toggle popup cover")
        .focusable(true)
        .onClick { state in state.popupOpen.toggle() }
        .child(text("Popup cover").font(Tok.Typography.label).color(s.popupOpen ? .white : t.text))

    let passBtn: El<HoverPressDemo> = row()
        .key("toggle-pass")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.passThrough ? accent : t.controlTrack)
        .hoverFill(s.passThrough ? accentHover : t.hover)
        .role(.button)
        .label("Toggle hover_passes_below")
        .focusable(true)
        .onClick { state in state.passThrough.toggle() }
        .child(text("Pass-through").font(Tok.Typography.label).color(s.passThrough ? .white : t.text))

    return col()
        .wFull()
        .hFull()
        .center()
        .p(16)
        .child(
            col()
                .wFull()
                .maxW(380)
                .gap(12)
                .child(
                    text("Declarative hover_fill / press_fill / hover_border / press_border")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                )
                .child(row().gap(8).child(solidBtn).child(quietBtn).child(gradBtn))
                .child(
                    row()
                        .gap(8)
                        .centerY()
                        .child(toggleBtn)
                        .child(passBtn)
                        .child(
                            text("hovers \(s.hoverHits) · presses \(s.presses)")
                                .w(140)
                                .font(Tok.Typography.label)
                                .color(t.textSecondary)
                                .instantChanges()
                        )
                )
                .child(list)
        )
}
