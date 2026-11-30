import Foundation
import Rune

private let barHeight: Float = 60.0
private let tabTitles = ["Inbox", "Today", "Later", "Done"]

enum BarLook: Sendable, Equatable {
    case soft
    case strong
    case plain
}

struct FrostedBarState: Sendable {
    var tab: Int = 0
    var look: BarLook = .soft
    var sourceLabel: LiveText = LiveText("Idle")
    var sourceFill: Live<Color> = Live(scrollSourceColor(.none, dark: true))

    init(tab: Int = 0, look: BarLook = .soft) {
        self.tab = tab
        self.look = look
        self.sourceLabel = LiveText("Idle")
        self.sourceFill = Live(scrollSourceColor(.none, dark: true))
    }
}

func scrollSourceLabel(_ source: ScrollSource) -> String {
    switch source {
    case .none: return "Idle"
    case .direct: return "Direct"
    case .momentum: return "Momentum"
    case .edgeReturn: return "Edge return"
    case .programmatic: return "Programmatic"
    }
}

func scrollSourceColor(_ source: ScrollSource, dark: Bool) -> Color {
    switch source {
    case .none:
        return dark ? oklcha(0.24, 0.006, 260.0, 0.9) : oklcha(0.94, 0.004, 260.0, 0.92)
    case .direct:
        return oklch(dark ? 0.56 : 0.58, 0.16, 250.0)
    case .momentum:
        return oklch(dark ? 0.58 : 0.6, 0.15, 165.0)
    case .edgeReturn:
        return oklch(dark ? 0.64 : 0.66, 0.17, 65.0)
    case .programmatic:
        return oklch(dark ? 0.56 : 0.58, 0.16, 300.0)
    }
}

private func listRow(_ i: Int, dark: Bool) -> El<FrostedBarState> {
    let t = Tok.theme(dark: dark)
    let hue = Float((i * 47) % 360)
    let swatch: El<FrostedBarState> = el()
        .size(40, 40)
        .rounded(12)
        .bg(oklch(dark ? 0.62 : 0.70, 0.16, hue))

    let lines: El<FrostedBarState> = col()
        .grow(1)
        .gap(3)
        .child(text("Item \(i + 1)").font(Tok.Typography.title).color(t.text))
        .child(text("A row that scrolls under the bar, hue \(Int(hue))").font(Tok.Typography.body).color(t.textSecondary))

    return row()
        .wFull()
        .px(16)
        .py(10)
        .gap(12)
        .itemsCenter()
        .child(swatch)
        .child(lines)
}

private func tabItem(_ i: Int, state: FrostedBarState, dark: Bool) -> El<FrostedBarState> {
    let t = Tok.theme(dark: dark)
    let on = state.tab == i
    let title = tabTitles[i]
    return col()
        .key(title)
        .role(.button)
        .label(title)
        .grow(1)
        .hFull()
        .center()
        .gap(4)
        .onClick { state, tx in
            state.tab = i
            tx.scrollTo("list", x: 0.0, y: Float(i) * 520.0)
        }
        .child(
            el()
                .size(22, 4)
                .rounded(2)
                .bg(on ? Tok.accent(0, dark: dark) : t.controlOff)
        )
        .child(
            text(title)
                .font(TextStyle(size: 11, weight: on ? 650 : 500))
                .color(on ? t.text : t.textSecondary)
        )
}

func frostedBarView(_ s: FrostedBarState, _ cx: inout Cx<FrostedBarState>) -> El<FrostedBarState> {
    let dark = cx.systemDark
    let t = Tok.theme(dark: dark)

    let rows: El<FrostedBarState> = col()
        .wFull()
        .pb(barHeight)
        .children((0..<60).map { listRow($0, dark: dark) })

    let labelLive = s.sourceLabel
    let fillLive = s.sourceFill
    let list: El<FrostedBarState> = col()
        .key("list")
        .wFull()
        .hFull()
        .scroll(stickBottom: false)
        .onScrollOffset { pos in
            labelLive.set("\(scrollSourceLabel(pos.source)) · \(Int(pos.offset.y.rounded()))")
            fillLive.set(scrollSourceColor(pos.source, dark: dark))
        }
        .child(rows)

    let badge: El<FrostedBarState> = row()
        .key("source-badge")
        .pin(top: 10.0, right: 12.0)
        .px(10.0)
        .py(5.0)
        .rounded(12.0)
        .border(1.0, t.separator)
        .liveFill(s.sourceFill.binding)
        .child(
            liveText(s.sourceLabel)
                .key("source-badge-text")
                .w(118.0)
                .truncate()
                .font(TextStyle(size: 11.0, weight: 600.0).features("'tnum' 1"))
                .color(dark ? .white : t.text)
        )

    let (sigma, alpha): (Float, Float) = switch s.look {
    case .soft: (8.0, dark ? 0.40 : 0.45)
    case .strong: (20.0, dark ? 0.55 : 0.60)
    case .plain: (0.0, dark ? 0.40 : 0.45)
    }

    let tint = dark
        ? oklcha(0.20, 0.005, 265.0, alpha)
        : oklcha(0.98, 0.003, 265.0, alpha)

    let hairline: El<FrostedBarState> = el().wFull().h(0.5).bg(t.separator)
    let bar: El<FrostedBarState> = col()
        .key("bar")
        .pin(right: 0, bottom: 0, left: 0)
        .h(barHeight)
        .backdropBlur(sigma)
        .bg(tint)
        .child(hairline)
        .child(
            row()
                .wFull()
                .grow(1)
                .children((0..<tabTitles.count).map { tabItem($0, state: s, dark: dark) })
        )

    return el()
        .wFull()
        .hFull()
        .bg(t.bg)
        .child(list)
        .child(badge)
        .child(bar)
}

func frostedBarOnKey(_ s: inout FrostedBarState, _ ev: KeyEvent, _ tx: inout Tx) -> Bool {
    if case .text(let t) = ev.key, t.lowercased() == "b" {
        switch s.look {
        case .plain: s.look = .soft
        case .soft: s.look = .strong
        case .strong: s.look = .plain
        }
        return true
    }
    return false
}

@main
enum RuneFrostedBarApp {
    static func makeSpec() -> AppSpec<FrostedBarState> {
        AppSpec(
            title: "Frosted bar",
            size: Vec2(390, 640),
            state: FrostedBarState(),
            onKey: frostedBarOnKey,
            view: frostedBarView
        )
        .scene("strong") { $0.look = .strong }
        .scene("plain") { $0.look = .plain }
    }

    static func makeApp() -> App<FrostedBarState> {
        App<FrostedBarState>(
            title: "Frosted bar",
            size: Vec2(390, 640),
            state: FrostedBarState(),
            view: frostedBarView
        )
        .onKey(frostedBarOnKey)
        .scene("strong") { s, _ in s.look = .strong }
        .scene("plain") { s, _ in s.look = .plain }
        .prewarmEffects(.all)
    }

    static func main() throws {
        try makeApp().run()
    }
}
