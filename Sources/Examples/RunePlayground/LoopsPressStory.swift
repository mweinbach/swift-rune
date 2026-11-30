import Foundation
import Rune

private let pulseBeats: [Beat] = [
    Beat(at: 0.0).opacity(0.35).scale(0.78),
    Beat(at: 0.45).opacity(1.0).scale(1.04).easing(.easeInOut),
    Beat(at: 0.9).opacity(0.35).scale(0.78).easing(.easeInOut),
]

/// A row rising into place while it fades in.
private let riseBeats: [Beat] = [
    Beat(at: 0.0).opacity(0.0).translate(0.0, 6.0),
    Beat(at: 0.24).easing(.easeOut),
]

/// Its star turning upright as it grows in.
private let starBeats: [Beat] = [
    Beat(at: 0.0).opacity(0.0).scale(0.6).rotate(-0.42),
    Beat(at: 0.32).easing(.easeOut),
]

/// Rows the rise list holds before it stops adding.
public let loopsPressMaxRows: Int = 3

public struct LoopsPressDemo: Sendable {
    public var pulsing: Bool
    public var shimmerGen: UInt32
    public var rows: Int
    public var presses: Int

    public init(pulsing: Bool = true, shimmerGen: UInt32 = 0, rows: Int = 0, presses: Int = 0) {
        self.pulsing = pulsing
        self.shimmerGen = shimmerGen
        self.rows = rows
        self.presses = presses
    }
}

public func loopsPressStory() -> Story<LoopsPressDemo> {
    Story(path: "Controls/Motion/Loops & press offset", { LoopsPressDemo() }, loopsPressView)
        .trigger("r", "Replay 2× shimmer") { s, _ in s.shimmerGen &+= 1 }
        .trigger("p", "Toggle repeating pulse") { s, _ in s.pulsing.toggle() }
        .variant("Active") { _, _ in }
        .variant("Pulse paused") { s, _ in s.pulsing = false }
}

public func loopsPressView(_ s: LoopsPressDemo, _ cx: inout Cx<LoopsPressDemo>) -> El<LoopsPressDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let accentHover = Color.hex("#274DEA") ?? accent
    let accentPress = Color.hex("#1A34A8") ?? accent

    let keycapBtn: El<LoopsPressDemo> = row()
        .key("keycap-btn")
        .h(34)
        .px(14)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(accent)
        .hoverFill(accentHover)
        .pressFill(accentPress)
        .border(1.0, accentHover)
        .pressOffset(0.0, 2.0)
        .role(.button)
        .label("Keycap press offset")
        .focusable(true)
        .onClick { state in state.presses += 1 }
        .child(text("Keycap (0, 2)").font(Tok.Typography.label).color(.white))

    let tactileBtn: El<LoopsPressDemo> = row()
        .key("tactile-btn")
        .h(34)
        .px(14)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hoverFill(t.hover)
        .pressFill(accent)
        .border(1.0, t.cardBorder)
        .pressBorder(accent)
        .pressOffset(0.0, 1.5)
        .pressScale(0.97)
        .pressMotion(
            Anim<Float>.tween(duration: 0.08, easing: .easeOut),
            Anim<Float>.tween(duration: 0.16, easing: .easeOut)
        )
        .role(.button)
        .label("Offset and scale button")
        .focusable(true)
        .onClick { state in state.presses += 1 }
        .child(text("Offset + scale").font(Tok.Typography.label).color(t.text))

    var dots: El<LoopsPressDemo> = row().key("pulse-dots").gap(8).centerY()
    for i in 0..<3 {
        var dot: El<LoopsPressDemo> = el()
            .key("pulse-dot-\(i)")
            .size(10, 10)
            .rounded(5)
            .bg(accent)
        if s.pulsing {
            dot = dot.sequence(MotionSequence(frames: pulseBeats).delay(Double(i) * 0.16).repeating())
        }
        dots = dots.child(dot)
    }

    let pulseToggle: El<LoopsPressDemo> = row()
        .key("toggle-pulse")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.pulsing ? accent : t.controlTrack)
        .hoverFill(s.pulsing ? accentHover : t.hover)
        .role(.button)
        .label("Toggle repeating pulse")
        .focusable(true)
        .onClick { state in state.pulsing.toggle() }
        .child(text("Pulse").font(Tok.Typography.label).color(s.pulsing ? .white : t.text))

    // Finite 2× shimmer sweep: starts and finishes wholly outside the 220 pt clipped pill.
    let bandW: Float = 56.0
    let shimmerSpec = LoopSpec.slide(period: 0.55, from: Vec2(-1.0, 0.0), to: Vec2(3.95, 0.0)).easing(.linear)
    let shimmerPill: El<LoopsPressDemo> = row()
        .key("shimmer-pill")
        .w(220)
        .h(32)
        .px(12)
        .centerY()
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1.0, t.cardBorder)
        .clipSoft(0.0)
        .child(
            el()
                .key("shimmer-band-\(s.shimmerGen)")
                .absolute(x: 0, y: 0)
                .w(bandW)
                .h(32)
                .bg(accent.alpha(0.24))
                .looping(shimmerSpec)
                .loopTimes(2)
        )
        .child(text("Finite 2× shimmer badge").font(Tok.Typography.label).color(t.text))

    let replayBtn: El<LoopsPressDemo> = row()
        .key("replay-shimmer")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hoverFill(t.hover)
        .pressOffset(0.0, 1.0)
        .role(.button)
        .label("Replay 2x shimmer")
        .focusable(true)
        .onClick { state in state.shimmerGen &+= 1 }
        .child(text("Replay 2×").font(Tok.Typography.label).color(t.text))

    // Rows append into a fixed-height list, so nothing beside them moves.
    var riseRows: El<LoopsPressDemo> = col()
        .key("rise-rows")
        .w(220)
        .h(Float(loopsPressMaxRows) * 28.0 + 8.0)
        .gap(4)
    for i in 0..<s.rows {
        riseRows = riseRows.child(
            row()
                .key("rise-row-\(i)")
                .h(28)
                .px(10)
                .gap(8)
                .centerY()
                .rounded(Tok.Radius.sm)
                .bg(t.card)
                .border(1.0, t.cardBorder)
                .sequence(MotionSequence(frames: riseBeats))
                .child(
                    el()
                        .key("rise-star-\(i)")
                        .size(12, 12)
                        .rounded(2)
                        .bg(accent)
                        .sequence(MotionSequence(frames: starBeats).delay(0.06))
                )
                .child(text("Risen row \(i + 1)").font(Tok.Typography.label).color(t.text))
        )
    }

    let addBtn: El<LoopsPressDemo> = row()
        .key("add-row")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hoverFill(t.hover)
        .role(.button)
        .label("Add rising row")
        .focusable(true)
        .onClick { state in state.rows = min(loopsPressMaxRows, state.rows + 1) }
        .child(text("Add row").font(Tok.Typography.label).color(t.text))

    return col()
        .wFull()
        .hFull()
        .center()
        .p(16)
        .child(
            col()
                .wFull()
                .maxW(380)
                .gap(14)
                .child(
                    text("El::press_offset · Sequence::repeating() · El::loop_times(2)")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                )
                .child(
                    row()
                        .gap(10)
                        .centerY()
                        .child(keycapBtn)
                        .child(tactileBtn)
                        .child(
                            text("presses \(s.presses)")
                                .w(90)
                                .font(Tok.Typography.label)
                                .color(t.textSecondary)
                                .instantChanges()
                        )
                )
                .child(
                    row()
                        .wFull()
                        .h(40)
                        .px(12)
                        .centerY()
                        .justifyBetween()
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .border(1.0, t.cardBorder)
                        .child(
                            row()
                                .gap(10)
                                .centerY()
                                .child(dots)
                                .child(text("Sequence::repeating()").font(Tok.Typography.label).color(t.text))
                        )
                        .child(pulseToggle)
                )
                .child(row().wFull().gap(10).centerY().child(shimmerPill).child(replayBtn))
                .child(row().wFull().gap(10).child(riseRows).child(addBtn))
        )
}
