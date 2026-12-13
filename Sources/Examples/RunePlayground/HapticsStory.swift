import Foundation
import Rune

public let hapticStops: [String] = ["Peek", "Quarter", "Half", "Three-quarter", "Tall", "Full"]

public struct HapticsDemo: Sendable {
    public var stop: Int
    private var entries: [String]
    private var oldest = 0
    public var log: [String] {
        get {
            guard oldest != 0 else { return entries }
            return Array(entries[oldest...]) + entries[..<oldest]
        }
        set {
            entries = Array(newValue.suffix(6))
            oldest = 0
        }
    }

    public init(stop: Int = 2, log: [String] = []) {
        self.stop = stop
        self.entries = Array(log.suffix(6))
        entries.reserveCapacity(6)
    }

    fileprivate mutating func pushLog(_ label: String) {
        if entries.count < 6 {
            entries.append(label)
        } else {
            entries[oldest] = label
            oldest = (oldest + 1) % entries.count
        }
    }

    public mutating func record(_ label: String, haptic: Haptic, tx: inout Tx) {
        tx.haptic(haptic)
        pushLog(label)
    }
}

private func hapticTriggerButton(
    key: String,
    label: String,
    haptic: Haptic,
    theme t: ThemeTokens
) -> El<HapticsDemo> {
    row()
        .key(key)
        .h(30)
        .px(10)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(t.controlTrack)
        .hover(t.hover)
        .role(.button)
        .label(label)
        .focusable(true)
        .onPress { state, tx in
            state.record(label, haptic: haptic, tx: &tx)
        }
        .child(text(label).font(Tok.Typography.label).color(t.text))
}

public func hapticsView(_ s: HapticsDemo, _ cx: inout Cx<HapticsDemo>) -> El<HapticsDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)

    var stops: El<HapticsDemo> = row().key("detent-stops").gap(6)
    for (i, name) in hapticStops.enumerated() {
        let active = s.stop == i
        stops = stops.child(
            row()
                .key("stop-\(i)")
                .h(28)
                .px(10)
                .center()
                .rounded(Tok.Radius.sm)
                .bg(active ? accent : t.controlTrack)
                .hover(active ? accent : t.hover)
                .role(.radio)
                .label(name)
                .checked(active)
                .focusable(true)
                .onPress { state, tx in
                    if state.stop != i {
                        state.stop = i
                        state.record("Selection", haptic: .selection, tx: &tx)
                    }
                }
                .child(text(name).font(Tok.Typography.label).color(active ? .white : t.text))
        )
    }

    let impacts: El<HapticsDemo> = row()
        .key("impact-buttons")
        .gap(6)
        .child(hapticTriggerButton(key: "impact-light", label: "Light", haptic: .impact(.light), theme: t))
        .child(hapticTriggerButton(key: "impact-medium", label: "Medium", haptic: .impact(.medium), theme: t))
        .child(hapticTriggerButton(key: "impact-heavy", label: "Heavy", haptic: .impact(.heavy), theme: t))
        .child(hapticTriggerButton(key: "impact-soft", label: "Soft", haptic: .impact(.soft), theme: t))
        .child(hapticTriggerButton(key: "impact-rigid", label: "Rigid", haptic: .impact(.rigid), theme: t))

    let outcomes: El<HapticsDemo> = row()
        .key("notify-buttons")
        .gap(6)
        .child(hapticTriggerButton(key: "notify-success", label: "Success", haptic: .success, theme: t))
        .child(hapticTriggerButton(key: "notify-warning", label: "Warning", haptic: .warning, theme: t))
        .child(hapticTriggerButton(key: "notify-error", label: "Error", haptic: .error, theme: t))

    let recent = s.log
    let logText = recent.isEmpty
        ? "No haptics requested yet — pick a stop or trigger above"
        : "Recent requests: \(recent.joined(separator: " -> "))"

    return col()
        .key("haptics-story")
        .w(540)
        .px(20)
        .py(20)
        .gap(14)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, t.cardBorder)
        .child(text("System Haptics (Tx::haptic)").font(Tok.Typography.section).color(t.text))
        .child(
            text("macOS plays Selection (LevelChange), Light/Soft (Alignment) and Medium/Heavy/Rigid (Generic) on Force Touch trackpads; Notify is silent on macOS. iOS/Android hosts drain LayerHost::take_haptics().")
                .font(Tok.Typography.body)
                .color(t.textSecondary)
                .wrap(.wrap)
        )
        .child(text("Sheet stop: \(hapticStops[min(max(0, s.stop), hapticStops.count - 1)]) (Haptic::Selection)").font(Tok.Typography.label).color(t.text))
        .child(stops)
        .child(text("Impact (Haptic::Impact)").font(Tok.Typography.label).color(t.text))
        .child(impacts)
        .child(text("Notification (Haptic::Notify)").font(Tok.Typography.label).color(t.text))
        .child(outcomes)
        .child(text(logText).key("haptics-log").font(Tok.Typography.body).color(t.textSecondary))
}

public func hapticsStory() -> Story<HapticsDemo> {
    Story(path: "Controls/Haptics", { HapticsDemo() }, hapticsView)
        .trigger("n", "Next stop (Selection)") { s, _ in
            s.stop = (s.stop + 1) % hapticStops.count
            s.pushLog("Selection")
        }
        .variant("Default") { _, _ in }
        .variant("Full stop") { s, _ in
            s.stop = hapticStops.count - 1
            s.log = ["Selection", "Light", "Medium", "Success"]
        }
}
