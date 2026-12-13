import Foundation
import Rune

private let anyPressPopupW: Float = 220.0
private let anyPressPopupH: Float = 96.0

public struct AnyPressDemo: Sendable {
    public var popupOpen: Bool
    public var clicks: UInt32
    public var preservedClicks: UInt32
    public var lastObserved: (PointerButton, PointerEvent)?
    public var pressingNow: Bool
    public var field: TextEdit

    public init(
        popupOpen: Bool = true,
        clicks: UInt32 = 0,
        preservedClicks: UInt32 = 0,
        lastObserved: (PointerButton, PointerEvent)? = nil,
        pressingNow: Bool = false,
        field: TextEdit = TextEdit("Focus stays here")
    ) {
        self.popupOpen = popupOpen
        self.clicks = clicks
        self.preservedClicks = preservedClicks
        self.lastObserved = lastObserved
        self.pressingNow = pressingNow
        self.field = field
    }
}

private func pointerButtonName(_ button: PointerButton) -> String {
    switch button {
    case .primary: return "Primary"
    case .secondary: return "Secondary"
    case .middle: return "Middle"
    case .back: return "Back"
    case .forward: return "Forward"
    case .other(let number): return "Button \(number)"
    }
}

public func anyPressStory() -> Story<AnyPressDemo> {
    Story(path: "Controls/Popups/Passive press observer", { AnyPressDemo() }, anyPressView)
        .trigger("o", "Toggle popup") { s, _ in s.popupOpen.toggle() }
        .variant("Open") { _, _ in }
        .variant("Closed") { s, _ in s.popupOpen = false }
}

public func anyPressView(_ s: AnyPressDemo, _ cx: inout Cx<AnyPressDemo>) -> El<AnyPressDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)

    let observedLabel: String
    if let (btn, p) = s.lastObserved {
        observedLabel = String(
            format: "Last observed: %@ at local (%.0f, %.0f) · window (%.0f, %.0f)",
            pointerButtonName(btn), p.x, p.y, p.windowX, p.windowY
        )
    } else {
        observedLabel = "Press any mouse button anywhere to observe it"
    }

    let trigger: El<AnyPressDemo> = row()
        .key("toggle-popup")
        .h(30)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.popupOpen ? accent : t.controlTrack)
        .hover(s.popupOpen ? accent : t.hover)
        .role(.button)
        .label("Toggle popup")
        .focusable(true)
        .onClick { state in state.popupOpen.toggle() }
        .child(
            text(s.popupOpen ? "Popup open" : "Open popup")
                .font(Tok.Typography.label)
                .color(s.popupOpen ? .white : t.text)
        )

    let actionBtn: El<AnyPressDemo> = row()
        .key("count-clicks")
        .h(30)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .role(.button)
        .label("Count clicks")
        .focusable(true)
        .onClick { state in state.clicks += 1 }
        .child(text("Clicks: \(s.clicks)").font(Tok.Typography.label).color(t.text))

    let keepFocusBtn: El<AnyPressDemo> = row()
        .key("keep-focus")
        .h(30)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .role(.button)
        .label("Keep focus")
        .preserveFocusOnPress(true)
        .onClick { state in state.preservedClicks += 1 }
        .child(text("Keep focus: \(s.preservedClicks)").font(Tok.Typography.label).color(t.text))

    let field: El<AnyPressDemo> = row()
        .wFull()
        .h(32)
        .px(10)
        .centerY()
        .rounded(Tok.Radius.sm)
        .bg(t.card)
        .border(1, t.cardBorder)
        .child(
            textInput(key: "focus-field", \AnyPressDemo.field)
                .wFull()
                .font(Tok.Typography.body)
                .color(t.text)
                .label("Sample input")
        )

    let pressingPill: El<AnyPressDemo> = row()
        .key("pressing-state")
        .h(24)
        .px(10)
        .centerY()
        .gap(6)
        .rounded(12)
        .bg(t.controlTrack)
        .child(el().size(8, 8).rounded(4).bg(s.pressingNow ? accent : t.textSecondary))
        .child(
            text(s.pressingNow ? "PointerEvent::pressing = true" : "PointerEvent::pressing = false")
                .font(Tok.Typography.label)
                .color(t.text)
        )

    let triggerRect = cx.windowLayout("toggle-popup")
    var root: El<AnyPressDemo> = col()
        .key("any-press-stage")
        .wFull()
        .hFull()
        .center()
        .p(20)
        .onPointerMoveLocal { (state: inout AnyPressDemo, p: PointerEvent, _) in
            state.pressingNow = p.pressing
        }
        .child(
            col()
                .w(420)
                .gap(12)
                .p(16)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
                .child(row().gap(8).centerY().child(trigger).child(actionBtn).child(keepFocusBtn))
                .child(field)
                .child(row().wFull().justifyBetween().centerY().child(pressingPill))
                .child(text(observedLabel).key("observed-status").font(Tok.Typography.label).color(t.textSecondary))
        )

    if s.popupOpen {
        let popup: El<AnyPressDemo> = col()
            .key("passive-popup")
            .absolute(x: 20, y: 12)
            .size(anyPressPopupW, anyPressPopupH)
            .p(12)
            .gap(6)
            .rounded(Tok.Radius.md)
            .bg(t.card)
            .outline(width: 1, offset: 0, color: accent)
            .shadow(y: 4, blur: 16, color: t.shadowSoft)
            .onAnyPress { state, btn, p, _ in
                state.lastObserved = (btn, p)
                let inPopup = p.x >= 0 && p.y >= 0 && p.x <= anyPressPopupW && p.y <= anyPressPopupH
                let inTrigger: Bool = {
                    guard let r = triggerRect, r.count >= 4 else { return false }
                    return p.windowX >= r[0] && p.windowY >= r[1]
                        && p.windowX <= r[0] + r[2] && p.windowY <= r[1] + r[3]
                }()
                if !inPopup && !inTrigger {
                    state.popupOpen = false
                }
            }
            .child(text("Non-focus-taking popup").font(Tok.Typography.body).color(t.text))
            .child(
                text("Press outside with any button: closes without swallowing the click.")
                    .font(Tok.Typography.label)
                    .color(t.textSecondary)
            )
        root = root.child(popup)
    }

    return root
}
