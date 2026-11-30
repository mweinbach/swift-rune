import Foundation
import Rune

private let timelineTicks: [String] = ["00:00", "00:15", "00:30", "00:45"]

/// Component-owned state held behind a thread-safe reference, completely independent of any host app state type.
public final class StripModel: @unchecked Sendable {
    public let bounds: LiveText
    public let visibility: LiveText
    public let selection: LiveText
    public let visOpacity: Live<Float>

    private let lock = NSLock()
    private var _activeIndex: Int = 0
    private var _width: Float = 0.0
    private var _visible: Bool = false

    public init() {
        self.bounds = LiveText("Waiting for layout...")
        self.visibility = LiveText("Offscreen")
        self.selection = LiveText("Tick 1 / 4 (00:00)")
        self.visOpacity = Live<Float>(0.45)
    }

    public var activeIndex: Int {
        get { lock.withLock { _activeIndex } }
        set { lock.withLock { _activeIndex = newValue } }
    }

    public var width: Float {
        get { lock.withLock { _width } }
        set { lock.withLock { _width = newValue } }
    }

    public var visible: Bool {
        get { lock.withLock { _visible } }
        set { lock.withLock { _visible = newValue } }
    }
}

/// Reusable, state-independent timeline strip component (generic only over host `State` for `El<State>`).
///
/// Uses `El.onLayoutAny` to record its bounds and display scale, `El.onVisibleAny` to track
/// viewport visibility, and `El.onKeyAny` to step Left/Right while letting other keys bubble to
/// the host.
public func timelineStrip<State>(
    model: StripModel,
    width: Float,
    theme t: ThemeTokens,
    accent: Color
) -> El<State> {
    var tickRow: El<State> = row().wFull().gap(6)
    for (idx, tick) in timelineTicks.enumerated() {
        tickRow = tickRow.child(
            row()
                .key("any-tick-\(idx)")
                .grow(1)
                .h(26)
                .center()
                .rounded(Tok.Radius.sm)
                .bg(t.controlTrack)
                .child(text(tick).font(Tok.Typography.label).color(t.textSecondary))
        )
    }

    return col()
        .key("any-timeline")
        .w(width)
        .p(12)
        .gap(8)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1.5, t.cardBorder)
        .focusBorder(accent)
        .focusable(true)
        .role(.group)
        .label("State-independent timeline strip")
        .onLayoutAny { rect, tx in
            let w = rect.count >= 3 ? rect[2] : 0
            let h = rect.count >= 4 ? rect[3] : 0
            model.width = w
            let scalePct = String(format: "%.0f", tx.scale() * 100.0)
            model.bounds.set("\(String(format: "%.0f", w))×\(String(format: "%.0f", h)) @ \(scalePct)%")
            tx.liveOnly()
        }
        .onVisibleAny { on, tx in
            model.visible = on
            model.visibility.set(on ? "Visible in viewport" : "Scrolled offscreen")
            model.visOpacity.set(on ? 1.0 : 0.45)
            tx.liveOnly()
        }
        .onKeyAny { ev, tx in
            let cur = model.activeIndex
            let next: Int
            switch ev.key {
            case .arrowLeft:
                next = max(0, cur - 1)
            case .arrowRight:
                next = min(timelineTicks.count - 1, cur + 1)
            default:
                return false
            }
            model.activeIndex = next
            model.selection.set("Tick \(next + 1) / \(timelineTicks.count) (\(timelineTicks[next]))")
            tx.liveOnly()
            return true
        }
        .child(
            row()
                .wFull()
                .centerY()
                .justifyBetween()
                .child(text("Reusable timeline (click or Tab, then ← / →)").font(Tok.Typography.label).color(t.text))
                .child(
                    el()
                        .key("any-vis-dot")
                        .size(10, 10)
                        .rounded(5)
                        .bg(accent)
                        .liveOpacity(model.visOpacity.binding)
                )
        )
        .child(tickRow)
}

public struct AnyHandlersDemo: Sendable {
    public var model: StripModel
    public var wide: Bool
    public var topSpacer: Bool
    public var outerKey: String

    public init(
        model: StripModel = StripModel(),
        wide: Bool = false,
        topSpacer: Bool = false,
        outerKey: String = "None (← / → consumed by component; ↑ / ↓ bubble here)"
    ) {
        self.model = model
        self.wide = wide
        self.topSpacer = topSpacer
        self.outerKey = outerKey
    }
}

public func anyHandlersStory() -> Story<AnyHandlersDemo> {
    Story(path: "Controls/State-independent handlers", { AnyHandlersDemo() }, anyHandlersView)
        .trigger("w", "Toggle strip width") { s, _ in s.wide.toggle() }
        .trigger("s", "Toggle offscreen spacer") { s, _ in s.topSpacer.toggle() }
        .variant("Visible & compact") { _, _ in }
        .variant("Wide strip") { s, _ in s.wide = true }
        .variant("Offscreen") { s, _ in s.topSpacer = true }
}

public func anyHandlersView(_ s: AnyHandlersDemo, _ cx: inout Cx<AnyHandlersDemo>) -> El<AnyHandlersDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let stripW: Float = s.wide ? 396.0 : 296.0

    func btn(_ key: String, _ label: String, _ onPress: @escaping (inout AnyHandlersDemo) -> Void) -> El<AnyHandlersDemo> {
        row()
            .key(key)
            .h(28)
            .px(10)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(t.controlTrack)
            .hover(t.hover)
            .role(.button)
            .label(label)
            .focusable(true)
            .child(text(label).font(Tok.Typography.label).color(t.text))
            .onClick(onPress)
    }

    var scroller: El<AnyHandlersDemo> = col()
        .key("any-scroller")
        .size(420, 120)
        .p(10)
        .gap(10)
        .rounded(Tok.Radius.md)
        .bg(t.bg)
        .border(1, t.cardBorder)
        .scroll()

    if s.topSpacer {
        scroller = scroller.child(
            col()
                .wFull()
                .h(640)
                .center()
                .child(text("Scroll down to reveal the strip below").font(Tok.Typography.label).color(t.textSecondary))
        )
    }

    scroller = scroller
        .child(timelineStrip(model: s.model, width: stripW, theme: t, accent: accent))
        .child(el().wFull().h(640))

    return col()
        .wFull()
        .hFull()
        .center()
        .p(18)
        .gap(10)
        .onKey { state, ev, _ in
            switch ev.key {
            case .arrowUp:
                state.outerKey = "Outer host caught Up"
                return true
            case .arrowDown:
                state.outerKey = "Outer host caught Down"
                return true
            case .enter:
                state.outerKey = "Outer host caught Enter"
                return true
            default:
                return false
            }
        }
        .child(
            row()
                .gap(8)
                .child(btn("any-toggle-width", s.wide ? "Compact 296pt" : "Wide 396pt") { $0.wide.toggle() })
                .child(btn("any-toggle-spacer", s.topSpacer ? "Bring on screen" : "Push offscreen") { $0.topSpacer.toggle() })
        )
        .child(
            col()
                .key("any-readout")
                .w(420)
                .p(10)
                .gap(4)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .border(1, t.cardBorder)
                .child(
                    row()
                        .gap(6)
                        .child(text("on_layout_any:").font(Tok.Typography.label).color(t.textSecondary))
                        .child(
                            liveText(s.model.bounds)
                                .key("any-bounds-text")
                                .w(220)
                                .h(16)
                                .font(Tok.Typography.label)
                                .color(t.text)
                        )
                )
                .child(
                    row()
                        .gap(6)
                        .child(text("on_visible_any:").font(Tok.Typography.label).color(t.textSecondary))
                        .child(
                            liveText(s.model.visibility)
                                .key("any-vis-text")
                                .w(220)
                                .h(16)
                                .font(Tok.Typography.label)
                                .color(t.text)
                        )
                )
                .child(
                    row()
                        .gap(6)
                        .child(text("on_key_any:").font(Tok.Typography.label).color(t.textSecondary))
                        .child(
                            liveText(s.model.selection)
                                .key("any-sel-text")
                                .w(220)
                                .h(16)
                                .font(Tok.Typography.label)
                                .color(accent)
                        )
                )
                .child(
                    text(s.outerKey)
                        .key("any-outer-key")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                )
        )
        .child(scroller)
}
