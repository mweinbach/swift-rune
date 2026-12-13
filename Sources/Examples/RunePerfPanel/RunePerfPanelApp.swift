import Foundation
import Rune
import RunePerfMonitor

private func now() -> Double {
    #if os(Windows)
    Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
    #else
    ProcessInfo.processInfo.systemUptime
    #endif
}

private struct Demo {
    let feed = PerfProcessFeed()
    let panel: PerfPanelState
    var pendingWake: Double?
    var burst = false
    var tick: UInt64 = 0
    var status = "Panel open — zero scripting VM loaded."
    var darkOverride: Bool?

    init(panel: PerfPanelState) {
        self.panel = panel
        pendingWake = panel.show(feed, now: now(), clock: 0).wakeAt
    }

    mutating func setupScene(_ layout: PerfLayout?) {
        pendingWake = nil
        guard let layout else {
            panel.close()
            return
        }
        panel.layout = layout
        panel.installSeeded(demoSeededSnapshot())
    }

    mutating func handle(_ action: PerfAction, tx: inout Tx) {
        if let hostAction = panel.applyAction(action, at: now(), feed: feed) {
            guard let snapshot = panel.snapshot else { return }
            switch hostAction {
            case .copySummary:
                let summary = formatSummaryText(snapshot, title: "Demo Monitor", attribution: demoAttribution)
                tx.copyText(summary)
                let first = summary.split(separator: "\n").dropFirst().first ?? "summary ready"
                status = "Copied summary (\(summary.utf8.count) B): \(first)"
            case .exportTrace:
                let json = formatSummaryJSON(snapshot, title: "Demo Monitor", attribution: demoAttribution)
                status = "Prepared JSON summary (\(json.utf8.count) bytes)."
            default:
                break
            }
        } else if action == .close {
            status = "Panel hidden (active leases: \(feed.activeLeases))."
        } else if case .setLayout(let layout) = action {
            status = "Layout: \(layout.label)"
        }
    }

    mutating func toggle(_ tx: inout Tx) {
        pendingWake = nil
        let show = !panel.isVisible
        panel.setVisible(show, feed: feed, now: now(), clock: tx.clock).applyTx(&tx)
        status = "Panel \(show ? "shown" : "hidden") (active leases: \(feed.activeLeases))."
    }

    mutating func poll(_ tx: inout Tx) -> Bool {
        if let pendingWake {
            tx.wakeAtKey(perfWakeKey, pendingWake)
            self.pendingWake = nil
        }
        if burst {
            tick &+= 1
            tx.wakeAfter(.milliseconds(16))
        }
        return panel.poll(feed, tx: &tx, now: now(), appChanged: burst) || burst
    }

    mutating func key(_ event: KeyEvent, tx: inout Tx) -> Bool {
        let mods = event.mods
        if event.key == .f(3), mods.shift, mods.ctrl || mods.cmd {
            toggle(&tx)
            return true
        }
        if case .text(let value) = event.key, value.lowercased() == "l", !mods.ctrl, !mods.cmd, !mods.alt {
            panel.layout = panel.layout.next
            status = "Layout: \(panel.layout.label)"
            return true
        }
        return false
    }
}

private func demoView(_ state: Demo, _ cx: inout Cx<Demo>) -> El<Demo> {
    let dark = state.darkOverride ?? cx.getSystemDark()
    let theme = Tok.theme(dark: dark)
    let layout = state.panel.layout
    let visible = state.panel.isVisible

    func chip(_ key: String, _ title: String, _ active: Bool,
              _ action: @escaping (inout Demo, inout Tx) -> Void) -> El<Demo> {
        row().key(key).role(.button).label(title).checked(active).focusable().pressOnReturn()
            .px(10).h(26).rounded(6).bg(active ? theme.controlOff : theme.bg)
            .border(0.5, theme.text.alpha(0.16)).hover(theme.text.alpha(0.08)).itemsCenter()
            .onPress(action).child(text(title).color(theme.text).nowrap())
    }

    var controls: El<Demo> = row().key("demo-controls").gap(6).flexWrap().itemsCenter()
        .child(chip("btn-vis", visible ? "Hide panel" : "Show panel", visible) { $0.toggle(&$1) })
    let choices: [(String, String, PerfLayout)] = [
        ("btn-bt", "Bottom tape", .bottomTape), ("btn-bf", "Bottom full", .bottomFull),
        ("btn-rt", "Right tape", .rightTape), ("btn-rf", "Right full", .rightFull),
    ]
    for (key, title, choice) in choices {
        controls = controls.child(chip(key, title, visible && choice == layout) { demo, _ in
            demo.panel.layout = choice
        })
    }
    let frozen = state.panel.isFrozen
    controls = controls
        .child(chip("btn-freeze", frozen ? "Resume" : "Freeze", frozen) { demo, _ in
            demo.panel.control(demo.panel.isFrozen ? .resume : .freeze, at: now(), feed: demo.feed)
        })
        .child(chip("btn-burst", state.burst ? "Burst: on" : "Burst: off", state.burst) { demo, tx in
            demo.burst.toggle()
            if demo.burst { tx.wakeAfter(.milliseconds(16)) }
        })
        .child(chip("btn-theme", dark ? "Light theme" : "Dark theme", false) { demo, _ in
            demo.darkOverride = !dark
        })

    let info = "Active process leases: \(state.feed.activeLeases) · FrameGate enabled: \(state.panel.gate.enabled) · Tick: \(state.tick)"
    let shortcuts = "Shortcut: Ctrl/Cmd+Shift+F3 toggles monitor · L cycles layouts"
    // Match the monitor's narrow-width breakpoint so neither long label paints under the tape.
    let (width, height) = cx.windowSize()
    let narrow = PerfLayout.rightFull.isForcedCompact(width: width, height: height)
    func detail(_ value: String) -> El<Demo> {
        let label: El<Demo> = text(value)
        return narrow ? label.wrapText() : label
    }
    let main: El<Demo> = col().key("demo-main").grow().shrink().minW(280).hFull()
        .px(20).py(20).gap(12)
        .child(text("Native PerfPanel Example").font(Tok.Typography.title).color(theme.text))
        .child(detail(info).color(theme.text.alpha(0.7)))
        .child(controls)
        .child(text(state.status).color(theme.text.alpha(0.6)))
        .child(spacer())
        .child(detail(shortcuts).color(theme.text.alpha(0.45)))
    let panel = PerfPanel(state.panel).title("Demo Monitor").theme(.forDark(dark))
        .attribution(demoAttribution).view(cx) { $0.handle($1, tx: &$2) }
    let root: El<Demo> = el().key("demo-root").sizeFull().bg(theme.bg).px(8).py(8)
    if !visible { return root.child(main).child(panel) }
    let columnOrRow: El<Demo> = layout.isBottom ? col() : row()
    return root.child(columnOrRow.sizeFull().gap(8).child(main).child(panel))
}

@main
enum RunePerfPanelApp {
    static func main() throws {
        let panel = PerfPanelState().withLayout(.bottomFull)
        let observer = panel.observer
        let spec = AppSpec<Demo>.withoutInit(title: "Rune PerfPanel Demo", size: Vec2(1_040, 680), view: demoView)
        try App.newWith(spec, { Demo(panel: panel) })
            .scene("bottom-tape") { state, _ in state.setupScene(.bottomTape) }
            .scene("bottom-full") { state, _ in state.setupScene(.bottomFull) }
            .scene("right-tape") { state, _ in state.setupScene(.rightTape) }
            .scene("right-full") { state, _ in state.setupScene(.rightFull) }
            .scene("hidden") { state, _ in state.setupScene(nil) }
            .setup { observer.setWaker($0) }
            .poll { state, _, tx in state.poll(&tx) }
            .onKey { $0.key($1, tx: &$2) }
            .onFrameObservationWhen(observer.gate) { observer.observe($0) }
            .onRest { state, tx in
                state.panel.onRest(at: now(), tx: &tx)
                return false
            }
            .onClose { state, tx in
                state.pendingWake = nil
                state.panel.close()
                tx.cancelWake(perfWakeKey)
                return false
            }
            .run()
    }
}
