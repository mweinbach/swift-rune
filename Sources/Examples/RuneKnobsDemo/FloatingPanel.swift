import Rune
import RuneKnobs

// The floating panel has its own tuning state. Switching stories or resetting a
// variant must not change the side panel or the running app's card.
struct FloatingDemo {
    var knobs = Knobs()

    static func openTables() -> Self {
        var demo = Self()
        demo.knobs.show()
        demo.knobs.pick("Tables")
        return demo
    }
}

private let motionSpeed = Knob("Motion speed", min: 0.25, max: 4, default: 1).step(0.05)
private let slowMotion = Knob.choice("Slow motion", labels: ["Off", "On"], default: 0)
private let capsuleRadius = Knob("Capsule radius", min: 0, max: 24, default: 14).step(1)
private let chromeBorder = Knob.choice("Chrome border", labels: ["Hairline", "Ring", "None"], default: 0)
private let maxHeight = Knob("Max height", min: 160, max: 520, default: 320).step(8)
private let streamPace = Knob("Stream pace", min: 0.5, max: 2, default: 1)
private let turnGap = Knob("Turn gap", min: 4, max: 32, default: 14).step(1)
private let headingWeight = Knob("Heading weight", min: 400, max: 700, default: 560).step(10)
let tableSurface = Knob.choice(
    "Table surface", labels: ["Flat", "Console v2", "Tonal tray", "Hairline", "Minimal", "Card"], default: 1
)
private let tableDensity = Knob.choice("Density", labels: ["Compact", "Balanced", "Roomy"], default: 1)
private let cellPadding = Knob("Cell padding", min: 4, max: 20, default: 10).step(1)
private let cornerRadius = Knob("Corner radius", min: 0, max: 16, default: 8).step(1)
private let stripeTint = Knob("Stripe tint", min: 0, max: 0.16, default: 0.04).step(0.01)

let floatingGroups: [KnobGroup] = [
    KnobGroup("Global", region: "canvas", knobs: [motionSpeed, slowMotion]),
    KnobGroup("Composer", region: "composer", knobs: [capsuleRadius]),
    KnobGroup("Composer chrome", region: "composer", knobs: [chromeBorder]).under("Composer"),
    KnobGroup("Question dock", region: "composer", knobs: [maxHeight]).under("Composer"),
    KnobGroup("Timeline", region: "timeline", knobs: [streamPace]),
    KnobGroup("Timeline spacing", region: "timeline", knobs: [turnGap]).under("Timeline"),
    KnobGroup("Timeline headers", region: "timeline", knobs: [headingWeight]).under("Timeline"),
    KnobGroup("Tables", region: "table", knobs: [tableSurface, tableDensity, cellPadding, cornerRadius, stripeTint])
        .presets([
            KnobPreset("Console", values: ["Table surface": 1, "Cell padding": 10]),
            KnobPreset("Tight", values: ["Density": 0, "Cell padding": 6]),
        ]),
    KnobGroup("Scroll bar", region: "timeline", knobs: [cornerRadius]),
    KnobGroup("Tool groups", region: "timeline", knobs: [turnGap]),
    KnobGroup("Working", region: "timeline", knobs: [motionSpeed]),
    KnobGroup("Terminal", region: "canvas", knobs: [cellPadding]),
    KnobGroup("Header", region: "header", knobs: [headingWeight]),
    KnobGroup("Dividers", region: "canvas", knobs: [stripeTint]),
    KnobGroup("Copy", region: "timeline", knobs: [cornerRadius]),
    KnobGroup("Popover", region: "canvas", knobs: [cornerRadius]),
]

private func floatingStage(_ s: FloatingDemo, _ cx: inout Cx<FloatingDemo>) -> El<FloatingDemo> {
    let dark = cx.systemDark
    let theme = Tok.theme(dark: dark)
    let pad = s.knobs.get(cellPadding)
    let radius = s.knobs.get(cornerRadius)
    let index = Int(s.knobs.get(tableSurface).rounded())
    let name = tableSurface.labels.indices.contains(index) ? tableSurface.labels[index] : "Console v2"
    let fill = Color.hex(dark ? "#18181a" : "#ffffff") ?? .black
    let border = Color.hex(dark ? "#2a2a2d" : "#e1e1e6") ?? .black
    let muted = Color.hex(dark ? "#8e8e93" : "#6e6e73") ?? .black
    let stripe = (dark ? Color.white : Color.black).alpha(s.knobs.get(stripeTint))
    let rows = [
        ("Shortcut", "⌃⌥⌘K", "Global toggle"),
        ("Groups", "\(floatingGroups.count) regions", "Type to filter"),
        ("Surface", name, "Anchored menu"),
    ]
    var table: El<FloatingDemo> = col().key("table").w(372).rounded(radius).bg(fill)
        .border(0.5, border).clipRounded(radius)
    for (i, cells) in rows.enumerated() {
        table = table.child(
            row().wFull().px(pad + 2).py((pad * 0.75).rounded()).gap(12).itemsCenter()
                .bg(i % 2 == 1 ? stripe : .transparent)
                .child(text(cells.0).color(muted))
                .child(spacer())
                .child(text(cells.1).color(theme.text))
                .child(text(cells.2).color(muted))
        )
    }

    let preview: El<FloatingDemo> = col().key("timeline").wFull().hFull().p(28).gap(16)
        .child(
            row().key("header").w(372).itemsCenter()
                .child(text("Session preview").font(Tok.Typography.title).color(theme.text))
                .child(spacer())
                .child(text(RuneKnobs.keybind().label()).color(muted))
        )
        .child(table)
        .child(
            row().key("composer").w(372).h(40).px(14).itemsCenter()
                .rounded(s.knobs.get(capsuleRadius)).bg(fill).border(0.5, border)
                .child(text("Ask anything…").color(muted))
        )
    return el().key("canvas").wFull().hFull().bg(theme.bg)
        .child(preview)
        .child(RuneKnobs.layer(knobs: s.knobs, groups: floatingGroups,
            style: dark ? .dark() : .light(), keyPath: \.knobs))
}

func floatingPanelStory() -> Story<FloatingDemo> {
    Story(path: "Floating/Panel", FloatingDemo.openTables, floatingStage)
        .stage(.fill)
        .variant("Tables") { $0 = .openTables() }
        .variant("Group picker") {
            $0 = .openTables()
            $0.knobs.openGroups(floatingGroups)
        }
        .variant("Search knobs") {
            $0 = .openTables()
            $0.knobs.filterGroups(floatingGroups, query: "cell")
        }
        .variant("Choice dropdown") {
            $0 = .openTables()
            $0.knobs.openChoice(floatingGroups, knob: tableSurface.name)
        }
        .triggerTx("g", "Toggle group picker") { state, tx in
            tx.instant()
            state.knobs.openGroups(floatingGroups)
        }
        .triggerTx("d", "Open choice dropdown") { state, tx in
            tx.instant()
            state.knobs.openChoice(floatingGroups, knob: tableSurface.name)
        }
}
