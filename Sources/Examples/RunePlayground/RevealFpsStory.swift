import Foundation
import Rune

private let revealChunks: [String] = [
    "Opt-in App::reveal_fps(30.0) lets a streaming chat tail wake on a 30 Hz timer instead of holding the 120 Hz display link.",
    " 30 Hz divides both 60 Hz and 120 Hz displays cleanly without beat judder (Apple WWDC21 Session 10147).",
    " Whenever another animation runs alongside the fade, words automatically ride at that animation's full rate.",
    " Once the final word reaches full opacity, the runtime clears its wake deadline and draws nothing at rest.",
]

private let revealSpinnerStops: [(fraction: Float, opacity: Float)] = [
    (0.0, 0.25),
    (0.5, 1.0),
    (1.0, 0.25),
]

public struct RevealFpsDemo: Sendable {
    public var chunks: Int = 0
    public var spinner: Bool = false

    public init(chunks: Int = 0, spinner: Bool = false) {
        self.chunks = chunks
        self.spinner = spinner
    }

    public func content() -> String {
        revealChunks.prefix(min(chunks, revealChunks.count)).joined()
    }
}

public func revealFpsStory() -> Story<RevealFpsDemo> {
    Story(path: "Controls/Motion/Reveal pacing", { RevealFpsDemo() }, revealFpsView)
        .trigger("s", "Stream next chunk") { s, _ in
            if s.chunks < revealChunks.count {
                s.chunks += 1
            }
        }
        .trigger("r", "Reset stream") { s, _ in s.chunks = 0 }
        .trigger("l", "Toggle concurrent spinner") { s, _ in s.spinner.toggle() }
        .variant("Empty") { _, _ in }
        .variant("Streaming chunk") { s, _ in s.chunks = 2 }
        .variant("With spinner") { s, _ in
            s.chunks = 2
            s.spinner = true
        }
}

public func revealFpsView(_ s: RevealFpsDemo, _ cx: inout Cx<RevealFpsDemo>) -> El<RevealFpsDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let content = s.content()
    let status = "Chunks: \(s.chunks)/\(revealChunks.count) · \(s.spinner ? "concurrent spinner active (full display rate)" : "reveal-only tail (uses App::reveal_fps cap when set)")"

    let streamBtn: El<RevealFpsDemo> = row()
        .key("reveal-stream")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(accent)
        .hover(accent)
        .focusable(true)
        .role(.button)
        .label("Stream chunk")
        .onClick { state in
            if state.chunks < revealChunks.count {
                state.chunks += 1
            }
        }
        .child(text("Stream chunk").font(Tok.Typography.label).color(.white).a11yHidden())

    let resetBtn: El<RevealFpsDemo> = row()
        .key("reveal-reset")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .focusable(true)
        .role(.button)
        .label("Reset stream")
        .onClick { state in state.chunks = 0 }
        .child(text("Reset").font(Tok.Typography.label).color(t.text).a11yHidden())

    let spinnerBtn: El<RevealFpsDemo> = row()
        .key("reveal-spinner-toggle")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.spinner ? accent : t.controlTrack)
        .hover(s.spinner ? accent : t.hover)
        .focusable(true)
        .role(.button)
        .label("Concurrent spinner")
        .checked(s.spinner)
        .onClick { state in state.spinner.toggle() }
        .child(
            text("Spinner")
                .font(Tok.Typography.label)
                .color(s.spinner ? .white : t.text)
                .a11yHidden()
        )

    var controls: El<RevealFpsDemo> = row()
        .gap(8)
        .centerY()
        .child(streamBtn)
        .child(resetBtn)
        .child(spinnerBtn)

    if s.spinner {
        controls = controls.child(
            el()
                .key("reveal-spinner-dot")
                .size(10, 10)
                .rounded(5)
                .bg(accent)
                .a11yHidden()
                .cycle(
                    Cycle(
                        period: 0.9,
                        phase: 0.0,
                        stops: revealSpinnerStops,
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
                        .key("reveal-status")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                        .wFull()
                        .wrap(.wrap)
                )
                .child(
                    col()
                        .key("reveal-card")
                        .wFull()
                        .h(150)
                        .p(14)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .animate(Tok.Motion.INSTANT)
                        .child(
                            text(content)
                                .key("reveal-body")
                                .font(TextStyle(size: 14, weight: 400))
                                .color(t.text)
                                .wFull()
                                .wrap(.wrap)
                                .animate(Tok.Motion.INSTANT)
                                .reveal(0.22)
                        )
                )
        )
}
