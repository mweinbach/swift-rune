import Foundation
import Rune

public struct PressPointerDemo: Sendable {
    public var pointerDefault: Bool
    public var lastPoint: PointerEvent?
    public var presses: Int
    public var cardInside: Bool
    public var pillInside: Bool
    public var field: TextEdit

    public init(
        pointerDefault: Bool = true,
        lastPoint: PointerEvent? = nil,
        presses: Int = 0,
        cardInside: Bool = false,
        pillInside: Bool = false,
        field: TextEdit = TextEdit("Keeps I-beam")
    ) {
        self.pointerDefault = pointerDefault
        self.lastPoint = lastPoint
        self.presses = presses
        self.cardInside = cardInside
        self.pillInside = pillInside
        self.field = field
    }

    public mutating func record(_ point: PointerEvent?, count: Bool) {
        self.lastPoint = point
        if count {
            self.presses += 1
        }
    }
}

public func pressPointerStory() -> Story<PressPointerDemo> {
    Story(path: "Controls/Buttons/Press cursor & bounds", { PressPointerDemo() }, pressPointerView)
        .trigger("c", "Toggle press_cursor") { s, _ in s.pointerDefault.toggle() }
        .variant("Pointer cursor on") { _, _ in }
        .variant("Default cursor (off)") { s, _ in s.pointerDefault = false }
}

public func pressPointerView(_ s: PressPointerDemo, _ cx: inout Cx<PressPointerDemo>) -> El<PressPointerDemo> {
    if s.pointerDefault {
        cx.pressCursor(.pointer)
    }
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let accentHover = Color.hex("#274DEA") ?? accent
    let accentPress = Color.hex("#1A34A8") ?? accent

    let toggleCursor: El<PressPointerDemo> = row()
        .key("toggle-cursor")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.pointerDefault ? accent : t.controlTrack)
        .hoverFill(s.pointerDefault ? accentHover : t.hover)
        .role(.switchControl)
        .label("App-wide press_cursor(Pointer)")
        .checked(s.pointerDefault)
        .focusable(true)
        .onClick { state in state.pointerDefault.toggle() }
        .child(text("press_cursor").font(Tok.Typography.label).color(s.pointerDefault ? .white : t.text))

    let grabHeader: El<PressPointerDemo> = row()
        .key("grab-header")
        .wFull()
        .h(40)
        .px(12)
        .gap(8)
        .centerY()
        .justifyBetween()
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, t.cardBorder)
        .cursor(.grab)
        .hit()
        .child(text("Grab header").font(Tok.Typography.label).color(t.textSecondary))
        .child(
            row()
                .gap(6)
                .centerY()
                .child(
                    row()
                        .key("header-action")
                        .h(26)
                        .px(10)
                        .center()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .hoverFill(t.hover)
                        .role(.button)
                        .label("Header action")
                        .focusable(true)
                        .onPress { state, tx in
                            state.record(tx.pressPoint(), count: true)
                        }
                        .child(text("Action").font(Tok.Typography.label).color(t.text))
                )
                .child(
                    row()
                        .key("explicit-cursor")
                        .h(26)
                        .px(10)
                        .center()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .hoverFill(t.hover)
                        .cursor(.crosshair)
                        .role(.button)
                        .label("Explicit crosshair")
                        .focusable(true)
                        .onPress { state, tx in
                            state.record(tx.pressPoint(), count: true)
                        }
                        .child(text("Crosshair").font(Tok.Typography.label).color(t.text))
                )
                .child(
                    row()
                        .key("disabled-action")
                        .h(26)
                        .px(10)
                        .center()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .opacity(0.5)
                        .role(.button)
                        .label("Disabled button")
                        .disabled(true)
                        .hit()
                        .child(text("Disabled").font(Tok.Typography.label).color(t.textSecondary))
                )
        )

    func indicator(_ key: String, on: Bool, onColor: Color, offColor: Color) -> El<PressPointerDemo> {
        el().key(key).size(8, 8).rounded(4).bg(on ? onColor : offColor)
    }

    let boundsCard: El<PressPointerDemo> = col()
        .key("bounds-pill")
        .wFull()
        .p(12)
        .gap(10)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, s.pillInside ? accent : t.cardBorder)
        .onHover { state, inside, _ in state.pillInside = inside }
        .child(
            row()
                .wFull()
                .justifyBetween()
                .centerY()
                .child(text("Default container (holds hover through press)").font(Tok.Typography.label).color(t.textSecondary))
                .child(indicator("pill-state", on: s.pillInside, onColor: accent, offColor: t.controlTrack))
        )
        .child(
            row()
                .key("bounds-btn")
                .wFull()
                .h(52)
                .px(14)
                .centerY()
                .justifyBetween()
                .rounded(Tok.Radius.sm)
                .bg(accent)
                .hoverFill(accentHover)
                .pressFill(accentPress)
                .pressScale(0.97)
                .hoverTracksBounds()
                .role(.button)
                .label("Press & drag outside bounds")
                .focusable(true)
                .pressOnReturn()
                .onHover { state, inside, _ in state.cardInside = inside }
                .onPress { state, tx in
                    state.record(tx.pressPoint(), count: true)
                }
                .onDoublePress { state, tx in
                    state.record(tx.pressPoint(), count: false)
                }
                .onMiddlePress { state, tx in
                    state.record(tx.pressPoint(), count: true)
                }
                .child(text("Press, hold, and drag outside").font(Tok.Typography.body).color(.white))
                .child(indicator("card-state", on: s.cardInside, onColor: .white, offColor: Color.white.alpha(0.25)))
        )

    let p = s.lastPoint ?? PointerEvent()
    let readoutText = String(
        format: "presses %d · local %.0f,%.0f · win %.0f,%.0f",
        s.presses, p.x, p.y, p.windowX, p.windowY
    )

    return col()
        .wFull()
        .hFull()
        .center()
        .p(16)
        .child(
            col()
                .wFull()
                .maxW(420)
                .gap(10)
                .child(
                    row()
                        .wFull()
                        .justifyBetween()
                        .centerY()
                        .child(text("Cx::press_cursor · Tx::press_point · El::hover_tracks_bounds").font(Tok.Typography.label).color(t.textSecondary))
                        .child(toggleCursor)
                )
                .child(grabHeader)
                .child(boundsCard)
                .child(
                    row()
                        .wFull()
                        .gap(8)
                        .centerY()
                        .child(
                            text(readoutText)
                                .key("press-readout")
                                .w(292)
                                .font(Tok.Typography.label)
                                .color(t.text)
                                .instantChanges()
                        )
                        .child(
                            row()
                                .w(120)
                                .h(28)
                                .px(8)
                                .centerY()
                                .rounded(Tok.Radius.sm)
                                .bg(t.card)
                                .border(1, t.cardBorder)
                                .child(
                                    textInput(key: "cursor-field", \PressPointerDemo.field)
                                        .label("I-beam cursor sample")
                                        .wFull()
                                        .font(Tok.Typography.label)
                                        .color(t.text)
                                )
                        )
                )
        )
}
