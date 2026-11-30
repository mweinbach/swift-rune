import Foundation
import Rune

private let streamStops: [(fraction: Float, opacity: Float)] = [
    (0.0, 0.2),
    (0.5, 1.0),
    (1.0, 0.2),
]

private let ambientLines: [String] = [
    "Opt-in App::ambient_fps(60.0) caps unsteered macOS DisplayLink motion once 600 ms pass after the last key, pointer, wheel, touch, gesture, or file drop.",
    " Any new user input lifts the cap on the very next refresh, and an unbroken run started within 100 ms of input stays at full rate for up to 2 s.",
    " Pointer drags, wheel scrolls, typing, and springs following a finger keep refreshing input and never cap.",
]

public struct AmbientFpsDemo: Sendable {
    public var streaming: Bool = false
    public var expanded: Bool = false
    public var lines: Int = 0

    public init(streaming: Bool = false, expanded: Bool = false, lines: Int = 0) {
        self.streaming = streaming
        self.expanded = expanded
        self.lines = lines
    }

    public func body() -> String {
        ambientLines.prefix(min(lines, ambientLines.count)).joined()
    }
}

public func ambientFpsStory() -> Story<AmbientFpsDemo> {
    Story(path: "Controls/Motion/Ambient pacing", { AmbientFpsDemo() }, ambientFpsView)
        .trigger("s", "Toggle ambient stream") { s, _ in
            s.streaming.toggle()
            if s.streaming && s.lines == 0 {
                s.lines = 1
            }
        }
        .trigger("m", "Slide steered spring card") { s, _ in
            s.expanded.toggle()
        }
        .trigger("r", "Reset") { s, _ in
            s = AmbientFpsDemo()
        }
        .variant("Idle") { _, _ in }
        .variant("Ambient stream") { s, _ in
            s.streaming = true
            s.lines = 2
        }
        .variant("Steered spring") { s, _ in
            s.streaming = true
            s.expanded = true
            s.lines = ambientLines.count
        }
}

public func ambientFpsView(_ s: AmbientFpsDemo, _ cx: inout Cx<AmbientFpsDemo>) -> El<AmbientFpsDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let status = "\(s.streaming ? "ambient stream active (caps after 600 ms idle)" : "idle (stops after ~150 ms coast)") · \(s.expanded ? "steered card expanded" : "steered card compact")"

    let streamBtn: El<AmbientFpsDemo> = row()
        .key("ambient-stream-toggle")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.streaming ? accent : t.controlTrack)
        .hover(s.streaming ? accent : t.hover)
        .focusable(true)
        .role(.button)
        .label("Ambient stream")
        .checked(s.streaming)
        .onClick { state in
            state.streaming.toggle()
            if state.streaming {
                state.lines = (state.lines % ambientLines.count) + 1
            }
        }
        .child(
            text("Ambient stream")
                .font(Tok.Typography.label)
                .color(s.streaming ? .white : t.text)
                .a11yHidden()
        )

    let slideBtn: El<AmbientFpsDemo> = row()
        .key("ambient-slide-card")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .focusable(true)
        .role(.button)
        .label("Slide steered card")
        .onClick { state in state.expanded.toggle() }
        .child(text("Slide card").font(Tok.Typography.label).color(t.text).a11yHidden())

    let resetBtn: El<AmbientFpsDemo> = row()
        .key("ambient-reset")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .focusable(true)
        .role(.button)
        .label("Reset ambient demo")
        .onClick { state in state = AmbientFpsDemo() }
        .child(text("Reset").font(Tok.Typography.label).color(t.text).a11yHidden())

    var controls: El<AmbientFpsDemo> = row()
        .gap(8)
        .centerY()
        .child(streamBtn)
        .child(slideBtn)
        .child(resetBtn)

    if s.streaming {
        controls = controls.child(
            el()
                .key("ambient-pulse-dot")
                .size(10, 10)
                .rounded(5)
                .bg(accent)
                .a11yHidden()
                .cycle(
                    Cycle(
                        period: 1.0,
                        phase: 0.0,
                        stops: streamStops,
                        still: 0.5,
                        fps: Cycle.DISPLAY_RATE
                    )
                )
        )
    }

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(460)
                .gap(12)
                .child(controls)
                .child(
                    text(status)
                        .key("ambient-status")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                        .wFull()
                        .wrap(.wrap)
                )
                .child(
                    col()
                        .key("ambient-steered-card")
                        .w(s.expanded ? 460 : 320)
                        .h(140)
                        .p(14)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .animateLayout(Tok.Motion.DEFAULT)
                        .child(
                            text(s.body())
                                .key("ambient-body")
                                .font(TextStyle(size: 14, weight: 400))
                                .color(t.text)
                                .wFull()
                                .wrap(.wrap)
                                .animate(Tok.Motion.INSTANT)
                                .reveal(0.2)
                        )
                )
        )
}
