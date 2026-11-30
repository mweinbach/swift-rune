import Foundation
import Rune

public struct PointerLockDemo: Sendable {
    public var enabled: Bool
    public var yaw: Float
    public var pitch: Float
    public var samples: Int
    public var resets: Int
    public var clicks: Int

    public init(
        enabled: Bool = true,
        yaw: Float = 0.0,
        pitch: Float = 0.0,
        samples: Int = 0,
        resets: Int = 0,
        clicks: Int = 0
    ) {
        self.enabled = enabled
        self.yaw = yaw
        self.pitch = pitch
        self.samples = samples
        self.resets = resets
        self.clicks = clicks
    }
}

public func pointerLockStory() -> Story<PointerLockDemo> {
    Story(path: "Controls/Pointer/Pointer lock", { PointerLockDemo() }, pointerLockView)
        .trigger("e", "Toggle pointer lock") { s, _ in s.enabled.toggle() }
        .variant("Enabled") { _, _ in }
        .variant("Disabled") { s, _ in s.enabled = false }
}

public func pointerLockView(_ s: PointerLockDemo, _ cx: inout Cx<PointerLockDemo>) -> El<PointerLockDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let locked = cx.pointerLocked()

    let statusText: String
    if locked {
        statusText = "Pointer locked · Move mouse to look · Press Esc to release"
    } else if s.enabled {
        statusText = "Click viewport to capture pointer · Press Esc to release"
    } else {
        statusText = "Pointer lock disabled · Re-enable to capture"
    }

    // Map yaw/pitch into a clamped reticle position inside the 420×200 viewport.
    let rx = min(404.0, max(16.0, 210.0 + min(180.0, max(-180.0, s.yaw))))
    let ry = min(184.0, max(16.0, 100.0 + min(80.0, max(-80.0, s.pitch))))

    let hudReset: El<PointerLockDemo> = row()
        .key("hud-reset")
        .absolute(x: 12, y: 12)
        .h(26)
        .px(10)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .role(.button)
        .label("Reset camera")
        .focusable(true)
        .onClick { state in
            state.yaw = 0.0
            state.pitch = 0.0
            state.samples = 0
            state.resets += 1
        }
        .child(text("Reset HUD").font(Tok.Typography.label).color(t.text))

    let reticle: El<PointerLockDemo> = el()
        .key("reticle")
        .absolute(x: rx - 8.0, y: ry - 8.0)
        .size(16, 16)
        .rounded(8)
        .bg(locked ? accent : t.textSecondary)

    var viewport: El<PointerLockDemo> = col()
        .key("look-viewport")
        .size(420, 200)
        .center()
        .gap(6)
        .rounded(Tok.Radius.md)
        .bg(t.bg)
        .outline(width: locked ? 1.5 : 1.0, offset: 0, color: locked ? accent : t.cardBorder)
        .onClick { state in state.clicks += 1 }
        .child(
            text(String(format: "yaw %.1f · pitch %.1f", s.yaw, s.pitch))
                .key("look-readout")
                .font(Tok.Typography.title)
                .color(t.text)
        )
        .child(
            text(statusText)
                .key("look-hint")
                .font(Tok.Typography.label)
                .color(locked ? accent : t.textSecondary)
        )
        .child(reticle)
        .child(hudReset)

    if s.enabled {
        viewport = viewport.pointerLock { state, delta, _ in
            state.yaw += delta.x
            state.pitch = min(80.0, max(-80.0, state.pitch + delta.y))
            state.samples += 1
        }
    }

    let toggleBtn: El<PointerLockDemo> = row()
        .key("toggle-lock")
        .h(28)
        .px(12)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(s.enabled ? accent : t.controlTrack)
        .hover(s.enabled ? accent : t.hover)
        .role(.button)
        .label("Toggle pointer lock")
        .focusable(true)
        .onClick { state in state.enabled.toggle() }
        .child(text(s.enabled ? "Enabled" : "Disabled").font(Tok.Typography.label).color(s.enabled ? .white : t.text))

    let summary = "locked: \(locked) · deltas: \(s.samples) · viewport presses: \(s.clicks) · HUD resets: \(s.resets)"

    return col()
        .key("pointer-lock-stage")
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(452)
                .gap(12)
                .p(16)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
                .child(viewport)
                .child(
                    row()
                        .wFull()
                        .justifyBetween()
                        .centerY()
                        .child(toggleBtn)
                        .child(text(summary).key("lock-summary").font(Tok.Typography.label).color(t.textSecondary))
                )
        )
}
