import Foundation
import Rune

public enum PickMode: String, Sendable, Equatable {
    case all
    case interactive
    case dropTargets
    case both

    public func pick() -> Pick {
        switch self {
        case .all: return .default
        case .interactive: return Pick().interactive(true)
        case .dropTargets: return Pick().dropTargets(true)
        case .both: return Pick().interactive(true).dropTargets(true)
        }
    }

    public func next() -> PickMode {
        switch self {
        case .all: return .interactive
        case .interactive: return .dropTargets
        case .dropTargets: return .both
        case .both: return .all
        }
    }
}

private let pickModes: [(mode: PickMode, key: String, label: String)] = [
    (.all, "mode-all", "All"),
    (.interactive, "mode-interactive", "Interactive"),
    (.dropTargets, "mode-drops", "Drop targets"),
    (.both, "mode-both", "Both"),
]

public struct PointerPick: Sendable {
    public var mode: PickMode
    public var cursor: [Float]?
    public var hit: Picked?
    public var clicks: UInt32
    public var pendingProbe: String?

    public init(
        mode: PickMode = .interactive,
        cursor: [Float]? = nil,
        hit: Picked? = nil,
        clicks: UInt32 = 0,
        pendingProbe: String? = nil
    ) {
        self.mode = mode
        self.cursor = cursor
        self.hit = hit
        self.clicks = clicks
        self.pendingProbe = pendingProbe
    }

    public static func withProbe(_ mode: PickMode, key: String) -> PointerPick {
        PointerPick(mode: mode, pendingProbe: key)
    }
}

public func pickPoll(_ s: inout PointerPick, _ now: Double, _ play: inout Play<PointerPick>) -> Bool {
    guard let targetKey = s.pendingProbe else { return false }
    s.pendingProbe = nil
    let mode = s.mode
    play.tx.readElements { (state: inout PointerPick, elements: [ElementInfo], tx: inout Tx) in
        guard let e = elements.first(where: { $0.key == targetKey }), e.rect.count >= 4 else { return }
        let x = e.rect[0] + e.rect[2] * 0.5
        let y = e.rect[1] + e.rect[3] * 0.5
        state.cursor = [x, y]
        tx.elementAtInWith("pick-targets", x: x, y: y, pick: mode.pick()) { (st: inout PointerPick, picked: Picked?, _) in
            st.hit = picked
        }
        tx.wakeAfter(0.0)
    }
    return false
}

public func pickStory() -> Story<PointerPick> {
    Story(path: "Layout/Pointer pick", { PointerPick() }, pickView)
        .poll(pickPoll)
        .trigger("m", "Cycle pick mode") { s, _ in s.mode = s.mode.next() }
        .variant("Interactive (row)") { s, _ in s = .withProbe(.interactive, key: "pick-row-1") }
        .variant("All (passive layer)") { s, _ in s = .withProbe(.all, key: "pick-row-1") }
        .variant("Drop target") { s, _ in s = .withProbe(.dropTargets, key: "pick-drop-zone") }
        .variant("Tilted (local coords)") { s, _ in s = .withProbe(.interactive, key: "pick-rotated") }
}

public func pickView(_ s: PointerPick, _ cx: inout Cx<PointerPick>) -> El<PointerPick> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let green = Tok.accent(4, dark: cx.systemDark)
    let mode = s.mode

    let stageRect = cx.layout("pick-targets")
    let stageOrigin: (x: Float, y: Float) = (stageRect?.count ?? 0) >= 2 ? (stageRect![0], stageRect![1]) : (0, 0)

    var modeBar: El<PointerPick> = row().gap(6).centerY()
    for item in pickModes {
        let on = s.mode == item.mode
        let chosenMode = item.mode
        modeBar = modeBar.child(
            row()
                .key(item.key)
                .h(26)
                .px(10)
                .center()
                .rounded(Tok.Radius.sm)
                .bg(on ? accent : t.controlTrack)
                .hover(on ? accent : t.hover)
                .role(.button)
                .label("Pick mode: \(item.label)")
                .focusable(true)
                .child(text(item.label).font(Tok.Typography.label).color(on ? .white : t.text))
                .onClick { state, tx in
                    state.mode = chosenMode
                    if let c = state.cursor, c.count >= 2 {
                        tx.elementAtInWith("pick-targets", x: c[0], y: c[1], pick: chosenMode.pick()) { (st: inout PointerPick, picked: Picked?, _) in
                            st.hit = picked
                        }
                    }
                }
        )
    }

    let row1: El<PointerPick> = row()
        .key("pick-row-1")
        .wFull()
        .h(36)
        .px(12)
        .centerY()
        .justifyBetween()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .role(.button)
        .label("Inbox row")
        .focusable(true)
        .child(text("Inbox · on_press").font(Tok.Typography.body).color(t.text))
        .child(text("\(s.clicks) clicks").font(Tok.Typography.label).color(t.textSecondary))
        .onClick { state in state.clicks += 1 }

    let row2: El<PointerPick> = row()
        .key("pick-row-2")
        .wFull()
        .h(36)
        .px(12)
        .centerY()
        .justifyBetween()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .role(.button)
        .label("Archive row")
        .focusable(true)
        .child(text("Archive · on_press").font(Tok.Typography.body).color(t.text))
        .child(text("interactive").font(Tok.Typography.label).color(t.textSecondary))
        .onClick { state in state.clicks += 1 }

    let dropZone: El<PointerPick> = row()
        .key("pick-drop-zone")
        .wFull()
        .grow(1)
        .px(12)
        .centerY()
        .justifyBetween()
        .rounded(Tok.Radius.sm)
        .bg(green.alpha(0.12))
        .border(1, green.alpha(0.6))
        .child(text("Attachments · on_drop_files").font(Tok.Typography.body).color(t.text))
        .child(text("drop target").font(Tok.Typography.label).color(t.textSecondary))
        .onDropFiles { _, _, _ in }

    let leftCol: El<PointerPick> = col()
        .grow(1)
        .hFull()
        .gap(8)
        .child(row1)
        .child(row2)
        .child(dropZone)

    let rotatedCard: El<PointerPick> = col()
        .key("pick-rotated")
        .size(104, 60)
        .center()
        .gap(2)
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .rotate(0.16)
        .role(.button)
        .label("Tilted target")
        .focusable(true)
        .child(text("Tilted").font(Tok.Typography.body).color(t.text))
        .child(text("rotate(0.16)").font(Tok.Typography.label).color(t.textSecondary))
        .onClick { state in state.clicks += 1 }

    let rightCol: El<PointerPick> = col()
        .w(128)
        .hFull()
        .center()
        .child(rotatedCard)

    let targetsRow: El<PointerPick> = row()
        .wFull()
        .hFull()
        .p(14)
        .gap(12)
        .child(leftCol)
        .child(rightCol)

    let passiveLayer: El<PointerPick> = el()
        .key("pick-passive-layer")
        .pin(top: 0, right: 0, bottom: 0, left: 0)
        .child(
            el()
                .key("pick-scrollbar")
                .absolute(x: 452, y: 12)
                .size(4, 72)
                .rounded(2)
                .bg(t.textSecondary.alpha(0.35))
        )

    let targets: El<PointerPick> = el()
        .key("pick-targets")
        .wFull()
        .h(196)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .outline(width: 1, offset: 0, color: t.cardBorder)
        .child(targetsRow)
        // Full-size passive overlay layer (e.g. a scrollbar overlay) with no handlers.
        .child(passiveLayer)

    var stage: El<PointerPick> = el()
        .key("pick-stage")
        .wFull()
        .onPointerMoveLocal { (state: inout PointerPick, p: PointerEvent, tx: inout Tx) in
            state.cursor = [p.windowX, p.windowY]
            tx.elementAtInWith("pick-targets", x: p.windowX, y: p.windowY, pick: mode.pick()) { (st: inout PointerPick, picked: Picked?, _) in
                st.hit = picked
            }
        }
        .child(targets)

    if let p = s.hit {
        let r = p.rect()
        if r.count >= 4 {
            let highlight: El<PointerPick> = el()
                .key("pick-highlight")
                .absolute(x: r[0] - stageOrigin.x, y: r[1] - stageOrigin.y)
                .size(r[2], r[3])
                .rounded(Tok.Radius.sm)
                .bg(accent.alpha(0.14))
                .border(1.5, accent)
            stage = stage.child(highlight)
        }
    }

    if let c = s.cursor, c.count >= 2 {
        let dot: El<PointerPick> = el()
            .key("pick-cursor-dot")
            .absolute(x: c[0] - stageOrigin.x - 4.0, y: c[1] - stageOrigin.y - 4.0)
            .size(8, 8)
            .rounded(4)
            .bg(accent)
        stage = stage.child(dot)
    }

    let targetLine: String
    let geomLine: String
    if let p = s.hit {
        let name = p.key ?? p.path
        let r = p.rect()
        let l = p.local()
        let rx = r.count > 0 ? r[0] : 0
        let ry = r.count > 1 ? r[1] : 0
        let rw = r.count > 2 ? r[2] : 0
        let rh = r.count > 3 ? r[3] : 0
        let lx = l.count > 0 ? l[0] : 0
        let ly = l.count > 1 ? l[1] : 0
        targetLine = "Picked: \(name)  (\(p.path))"
        geomLine = String(format: "rect [%.0f, %.0f, %.0f × %.0f] pt · local [%.1f, %.1f] pt", rx, ry, rw, rh, lx, ly)
    } else {
        targetLine = "Move the pointer across the stage to pick elements"
        geomLine = "Passive layer sits over every row and drop zone"
    }

    let readout: El<PointerPick> = col()
        .wFull()
        .p(12)
        .gap(4)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .outline(width: 1, offset: 0, color: t.cardBorder)
        .child(text(targetLine).key("pick-readout-target").font(Tok.Typography.label).color(t.text))
        .child(text(geomLine).key("pick-readout-geom").font(Tok.Typography.label).color(t.textSecondary))

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(464)
                .gap(12)
                .child(modeBar)
                .child(stage)
                .child(readout)
        )
}
