import Foundation
import Rune

/// Port of `examples/playground`: a small Preferences window with `App.playground` (⌘⇧D),
/// grouped stories, triggers, variants, side-column control, viewport presets, and scenes.
public enum PrefSection: String, CaseIterable, Sendable {
    case general = "General"
    case sync = "Sync"
    case devices = "Devices"
}

public struct PlaygroundPrefsState: Sendable {
    public var section: PrefSection = .general
    public var launchAtLogin: Bool = true
    public var sounds: Bool = false
    public var sync: Bool = true
    public var wifiOnly: Bool = true
    public var devices: [String] = ["Studio desk", "Travel laptop"]

    // Sub-story states hosted cleanly on PlaygroundHost<PlaygroundPrefsState>
    public var switchOn: Bool = true
    public var switchDimmed: Bool = false
    public var switchLabel: String = "Sync across devices"

    public var uploadProgress: Int = 0
    public var uploadRunning: Bool = false
    public var uploadLast: Double = 0.0
    public var uploadReplayStart: Double? = nil
    public var uploadReplayPending: Bool = false
    public var uploadPausedByReplay: Bool = false
    public var uploadResumedByReplay: Bool = false

    public var toastMessage: String = "Synced 3 devices"
    public var toastFailed: Bool = false

    public init(
        section: PrefSection = .general,
        launchAtLogin: Bool = true,
        sounds: Bool = false,
        sync: Bool = true,
        wifiOnly: Bool = true,
        devices: [String] = ["Studio desk", "Travel laptop"],
        switchOn: Bool = true,
        switchDimmed: Bool = false,
        switchLabel: String = "Sync across devices",
        uploadProgress: Int = 0,
        uploadRunning: Bool = false,
        toastMessage: String = "Synced 3 devices",
        toastFailed: Bool = false
    ) {
        self.section = section
        self.launchAtLogin = launchAtLogin
        self.sounds = sounds
        self.sync = sync
        self.wifiOnly = wifiOnly
        self.devices = devices
        self.switchOn = switchOn
        self.switchDimmed = switchDimmed
        self.switchLabel = switchLabel
        self.uploadProgress = uploadProgress
        self.uploadRunning = uploadRunning
        self.toastMessage = toastMessage
        self.toastFailed = toastFailed
    }
}

private let everyDeviceList: [String] = [
    "Studio desk", "Travel laptop", "Kitchen tablet", "Spare phone", "Lab machine", "Old desktop",
    "Living room TV", "Garage Pi", "Work phone", "Reading tablet", "Build server", "Test phone",
    "Backup drive", "Guest laptop", "Car display", "Watch", "Office printer", "Media box",
    "Shared iPad", "Loaner laptop", "Render node", "Home server", "Second monitor hub", "Field kit",
]

private func switchControl(
    _ t: ThemeTokens,
    _ accent: Color,
    key: String,
    label: String,
    on: Bool,
    flip: @escaping (inout PlaygroundPrefsState) -> Void
) -> El<PlaygroundPrefsState> {
    let w: Float = 34
    let h: Float = 20
    let k: Float = 16
    let knob: El<PlaygroundPrefsState> = el()
        .size(k, k)
        .absolute(x: on ? (w - k - 2) : 2, y: 2)
        .rounded(k * 0.5)
        .bg(t.knob)
        .shadow(Shadow(y: 1, blur: 3, color: t.knobShadow))
        .animateLayout(Tok.Motion.SNAPPY)

    return row()
        .key(key)
        .wFull()
        .h(44)
        .px(12)
        .itemsCenter()
        .justifyBetween()
        .rounded(Tok.Radius.MD)
        .bg(t.card)
        .outline(width: 1, offset: 0, color: t.cardBorder)
        .role(.switchControl)
        .label(label)
        .onClick(flip)
        .child(text(label).font(Tok.Typography.body).color(t.text))
        .child(
            el()
                .size(w, h)
                .rounded(h * 0.5)
                .bg(on ? accent : t.controlOff)
                .animate(Tok.Motion.SNAPPY)
                .child(knob)
        )
}

private func devicesListView(_ s: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    let t = Tok.theme(dark: cx.systemDark)
    var list: El<PlaygroundPrefsState> = col()
        .key("devices")
        .wFull()
        .rounded(Tok.Radius.MD)
        .bg(t.card)
        .outline(width: 1, offset: 0, color: t.cardBorder)
    for (i, name) in s.devices.enumerated() {
        var entry: El<PlaygroundPrefsState> = col().key("device-\(i)").wFull()
        if i > 0 {
            entry = entry.child(el().wFull().h(1).bg(t.separator))
        }
        let content: El<PlaygroundPrefsState> = row()
            .wFull()
            .h(36)
            .px(12)
            .itemsCenter()
            .justifyBetween()
            .child(text(name).font(Tok.Typography.body).color(t.text))
            .child(text(i == 0 ? "This device" : "Synced").font(Tok.Typography.label).color(t.textSecondary))
        entry = entry.child(content)
        list = list.child(entry)
    }
    return list
}

private func devicesPage(_ s: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    col()
        .wFull()
        .hFull()
        .p(24)
        .child(devicesListView(s, &cx))
}

private func switchStoryView(_ s: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    return col()
        .wFull()
        .hFull()
        .center()
        .child(
            col()
                .w(300)
                .child(
                    switchControl(t, accent, key: "switch", label: s.switchLabel, on: s.switchOn) {
                        $0.switchOn.toggle()
                    }
                    .opacity(s.switchDimmed ? 0.5 : 1.0)
                )
        )
}

private func uploadPoll(_ u: inout PlaygroundPrefsState, _ t: Double, _ tx: inout Tx) -> Bool {
    var changed = false
    if u.uploadReplayPending {
        u.uploadReplayPending = false
        u.uploadReplayStart = t
        u.uploadLast = t
        changed = true
    }
    if let start = u.uploadReplayStart {
        let elapsed = t - start
        if elapsed >= 0.6 && !u.uploadPausedByReplay {
            u.uploadPausedByReplay = true
            u.uploadRunning = false
            changed = true
        }
        if elapsed >= 1.2 && !u.uploadResumedByReplay {
            u.uploadResumedByReplay = true
            u.uploadRunning = true
            u.uploadLast = t
            tx.wakeAfter(0.0)
            changed = true
        }
        if u.uploadPausedByReplay && !u.uploadResumedByReplay {
            tx.wakeAfter(max(0.0, 1.2 - elapsed))
            return changed
        }
    }
    guard u.uploadRunning else { return changed }
    tx.wakeAfter(0.1)
    if t - u.uploadLast < 0.1 { return changed }
    u.uploadLast = t
    u.uploadProgress = min(100, u.uploadProgress + 4)
    u.uploadRunning = u.uploadProgress < 100
    return true
}

private func uploadView(_ u: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let label: String
    switch (u.uploadRunning, u.uploadProgress) {
    case (true, _): label = "Pause"
    case (false, 100): label = "Again"
    case (false, 0): label = "Start"
    default: label = "Resume"
    }
    let track: Float = 240
    return col()
        .wFull()
        .hFull()
        .center()
        .gap(12)
        .child(text("Uploading backup · \(u.uploadProgress)%").font(Tok.Typography.body).color(t.text))
        .child(
            el()
                .w(track)
                .h(6)
                .rounded(3)
                .bg(t.controlTrack)
                .child(
                    el()
                        .w(track * Float(u.uploadProgress) / 100.0)
                        .h(6)
                        .rounded(3)
                        .bg(accent)
                        .animateLayout(Tok.Motion.SNAPPY)
                )
        )
        .child(
            row()
                .key("upload-toggle")
                .h(28)
                .px(14)
                .center()
                .rounded(Tok.Radius.SM)
                .bg(t.controlTrack)
                .hover(t.hover)
                .role(.button)
                .label(label)
                .onPress { state, tx in
                    if state.uploadProgress == 100 { state.uploadProgress = 0 }
                    state.uploadRunning.toggle()
                    tx.wakeAfter(0.0)
                }
                .child(text(label).font(Tok.Typography.label).color(t.text))
        )
}

private func toastView(_ s: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    let t = Tok.theme(dark: cx.systemDark)
    return el()
        .wFull()
        .hFull()
        .center()
        .child(
            row()
                .h(36)
                .px(16)
                .gap(8)
                .itemsCenter()
                .rounded(18)
                .bg(t.card)
                .border(1, t.cardBorder)
                .shadow(Shadow(y: 4, blur: 16, color: t.shadowSoft))
                .child(el().square(8).rounded(4).bg(Tok.accent(s.toastFailed ? 3 : 4, dark: cx.systemDark)))
                .child(text(s.toastMessage).font(Tok.Typography.body).color(t.text))
        )
}

private func syncToastStory() -> Story<PlaygroundPrefsState> {
    let overlay = OverlaySpec(
        name: "Sync toast", size: Vec2(320, 64), margin: 12,
        makeState: { PlaygroundPrefsState() }, view: toastView
    )
    func fail(_ state: inout PlaygroundPrefsState) {
        state.toastMessage = "Sync failed, retrying"
        state.toastFailed = true
    }
    return Story.overlay("Toasts/Sync toast", overlay)
        .trigger("e", "Fail") { state, _ in fail(&state) }
        .variant("Synced") { _ in }
        .variant("Failed", fail)
}

private func deviceCountSide(_ s: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    let t = Tok.theme(dark: cx.systemDark)
    func stepButton(_ key: String, _ label: String, _ action: @escaping (inout PlaygroundPrefsState) -> Void) -> El<PlaygroundPrefsState> {
        row()
            .key(key)
            .size(24, 24)
            .center()
            .rounded(Tok.Radius.SM)
            .hover(t.hover)
            .press(t.press)
            .role(.button)
            .label(label)
            .onClick(action)
            .child(text(label).font(Tok.Typography.body).color(t.text))
    }

    return row()
        .key("device-count")
        .wFull()
        .h(36)
        .pl(12)
        .pr(6)
        .gap(2)
        .itemsCenter()
        .rounded(Tok.Radius.LG)
        .bg(t.card)
        .border(1, t.cardBorder)
        .child(text("Devices").font(Tok.Typography.body).color(t.text))
        .child(el().grow(1))
        .child(text("\(s.devices.count)").font(Tok.Typography.body).color(t.textSecondary).pr(6))
        .child(stepButton("fewer", "−") { if $0.devices.count > 1 { $0.devices.removeLast() } })
        .child(stepButton("more", "+") { $0.devices.append("New device") })
}

public func preferencesView(_ s: PlaygroundPrefsState, _ cx: inout Cx<PlaygroundPrefsState>) -> El<PlaygroundPrefsState> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)

    var nav: El<PlaygroundPrefsState> = col()
        .key("nav")
        .w(176)
        .hFull()
        .pt(cx.titlebarInset() > 0 ? 44 : 12)
        .px(8)
        .gap(2)
    for sec in PrefSection.allCases {
        let on = (s.section == sec)
        nav = nav.child(
            row()
                .key(sec.rawValue)
                .wFull()
                .h(28)
                .px(10)
                .itemsCenter()
                .rounded(Tok.Radius.SM)
                .bg(on ? t.controlTrack : .transparent)
                .hover(on ? t.controlTrack : t.hover)
                .role(.tab)
                .label(sec.rawValue)
                .onClick { $0.section = sec }
                .child(text(sec.rawValue).font(Tok.Typography.body).color(t.text))
        )
    }

    let body: El<PlaygroundPrefsState>
    switch s.section {
    case .general:
        body = col()
            .gap(8)
            .child(switchControl(t, accent, key: "launch", label: "Open at login", on: s.launchAtLogin) {
                $0.launchAtLogin.toggle()
            })
            .child(switchControl(t, accent, key: "sounds", label: "Play sounds", on: s.sounds) {
                $0.sounds.toggle()
            })
    case .sync:
        var syncCol = col()
            .gap(8)
            .child(switchControl(t, accent, key: "sync", label: "Sync across devices", on: s.sync) {
                $0.sync.toggle()
            })
            .child(
                switchControl(t, accent, key: "wifi", label: "Only on Wi-Fi", on: s.wifiOnly && s.sync) {
                    $0.wifiOnly.toggle()
                }
                .opacity(s.sync ? 1.0 : 0.5)
            )
        if !s.sync {
            syncCol = syncCol.child(
                text("Changes stay on this device until sync is back on.")
                    .font(Tok.Typography.body)
                    .color(t.textSecondary)
                    .px(4)
            )
        }
        body = syncCol
    case .devices:
        body = devicesListView(s, &cx)
    }

    return row()
        .wFull()
        .hFull()
        .bg(t.bg)
        .child(nav)
        .child(el().w(1).hFull().bg(t.separator))
        .child(
            col()
                .key("content")
                .grow(1)
                .hFull()
                .p(24)
                .gap(16)
                .child(text(s.section.rawValue).font(Tok.Typography.title).color(t.text))
                .child(body)
        )
}

// MARK: - Inline Main Stories (Layout/Display scale, Text/Runtime font, Layout/Fit & fractions, Layout/Element inspector, Controls/Focus card)

private let zoomSteps: [Float] = [1.0, 1.25, 1.5, 2.0]

/// The "Layout/Display scale" story: a fixed-point surface whose `onLayoutTx` computes its
/// backing pixel size from `tx.scale()` and re-fires whenever display scale or zoom changes.
public struct ScaleReadout: Sendable {
    public var sizePt: [Float] = [0.0, 0.0]
    public var scale: Float = 1.0
    public var zoom: Float = 1.0
    public var reports: Int = 0

    public init(sizePt: [Float] = [0.0, 0.0], scale: Float = 1.0, zoom: Float = 1.0, reports: Int = 0) {
        self.sizePt = sizePt
        self.scale = scale
        self.zoom = zoom
        self.reports = reports
    }
}

public func scaleReadoutView(_ s: ScaleReadout, _ cx: inout Cx<ScaleReadout>) -> El<ScaleReadout> {
    cx.zoom(s.zoom)
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let sw = s.sizePt.count > 0 ? s.sizePt[0] : 0
    let sh = s.sizePt.count > 1 ? s.sizePt[1] : 0
    let pxW = UInt32(max(0, (sw * s.scale).rounded()))
    let pxH = UInt32(max(0, (sh * s.scale).rounded()))

    func zoomBtn(_ key: String, _ label: String, _ z: Float) -> El<ScaleReadout> {
        let on = abs(s.zoom - z) < 1e-3
        return row()
            .key(key)
            .h(26)
            .px(10)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(on ? accent : t.controlTrack)
            .hover(on ? accent : t.hover)
            .child(text(label).font(Tok.Typography.label).color(on ? .white : t.text))
            .focusable(true)
            .role(.button)
            .label("Zoom \(label)")
            .onClick { state in state.zoom = z }
    }

    return col()
        .wFull()
        .hFull()
        .center()
        .gap(12)
        .child(
            col()
                .key("pixel-surface")
                .size(220, 120)
                .center()
                .gap(4)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
                .onLayoutTx { state, rect, tx in
                    let w = rect.count > 2 ? rect[2] : 0
                    let h = rect.count > 3 ? rect[3] : 0
                    state.sizePt = [w, h]
                    state.scale = tx.scale()
                    state.reports += 1
                }
                .child(text("\(pxW) × \(pxH) px").font(Tok.Typography.title).color(t.text))
                .child(
                    text(
                        String(
                            format: "%.0f × %.0f pt @ %.2f× · %d report%@",
                            sw, sh, s.scale, s.reports, s.reports == 1 ? "" : "s"
                        )
                    )
                    .font(Tok.Typography.label)
                    .color(t.textSecondary)
                )
        )
        .child(
            row()
                .gap(6)
                .centerY()
                .child(zoomBtn("zoom-100", "100%", 1.0))
                .child(zoomBtn("zoom-125", "125%", 1.25))
                .child(zoomBtn("zoom-150", "150%", 1.5))
                .child(zoomBtn("zoom-200", "200%", 2.0))
        )
}

public func scaleReadoutStory() -> Story<ScaleReadout> {
    Story(path: "Layout/Display scale", { ScaleReadout() }, scaleReadoutView)
        .trigger("z", "Cycle zoom") { s, _ in
            let idx = zoomSteps.firstIndex(where: { abs(s.zoom - $0) < 1e-3 }) ?? 0
            s.zoom = zoomSteps[(idx + 1) % zoomSteps.count]
        }
        .variant("100% zoom") { _, _ in }
        .variant("150% zoom") { s, _ in s.zoom = 1.5 }
        .variant("200% zoom") { s, _ in s.zoom = 2.0 }
}

public let runtimeFontSample: String = "Hamburgefonstiv 0123456789"

/// The "Text/Runtime font" story: registers bundled font bytes at runtime via `Tx.addFont`.
public struct RuntimeFontDemo: Sendable {
    public var families: [String] = []
    public var active: Bool = false

    public init(families: [String] = [], active: Bool = false) {
        self.families = families
        self.active = active
    }
}

public func runtimeFontView(_ s: RuntimeFontDemo, _ cx: inout Cx<RuntimeFontDemo>) -> El<RuntimeFontDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    var sampleStyle = TextStyle(size: 18, weight: 400)
    sampleStyle.family = s.active ? .custom("IBM Plex Mono") : .systemUI
    let sampleW = TextSystem().measure(runtimeFontSample, style: sampleStyle, maxWidth: nil, pixelScale: cx.pixelScale).x
    let status = s.families.isEmpty
        ? "Not registered yet — sample uses Inter"
        : String(format: "Registered: %@ · width %.1f pt", s.families.joined(separator: ", "), sampleW)

    return col()
        .wFull()
        .hFull()
        .center()
        .gap(14)
        .p(24)
        .child(
            col()
                .key("sample-card")
                .w(360)
                .p(16)
                .gap(8)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
                .child(row().child(text(runtimeFontSample).key("sample-text").font(sampleStyle).color(t.text)))
                .child(text(status).key("sample-status").font(Tok.Typography.label).color(t.textSecondary))
        )
        .child(
            row()
                .gap(8)
                .child(
                    row()
                        .key("register-font")
                        .h(28)
                        .px(12)
                        .center()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .hover(t.hover)
                        .child(text("Register font bytes").font(Tok.Typography.label).color(t.text))
                        .role(.button)
                        .label("Register font bytes")
                        .focusable(true)
                        .onPress { state, tx in
                            let data = bundledIBMPlexMonoData()
                            let registered = tx.addFont(data)
                            if !registered.isEmpty {
                                state.families = registered
                                state.active = true
                            } else if !data.isEmpty {
                                state.families = ["IBM Plex Mono"]
                                state.active = true
                            }
                        }
                )
                .child(
                    row()
                        .key("use-inter")
                        .h(28)
                        .px(12)
                        .center()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .hover(t.hover)
                        .child(text("Use Inter").font(Tok.Typography.label).color(t.text))
                        .role(.button)
                        .label("Use Inter")
                        .focusable(true)
                        .onClick { state in state.active = false }
                )
        )
}

public func runtimeFontStory() -> Story<RuntimeFontDemo> {
    Story(path: "Text/Runtime font", { RuntimeFontDemo() }, runtimeFontView)
        .trigger("l", "Register font bytes") { s, play in
            s.families = play.tx.addFont(bundledIBMPlexMonoData())
            s.active = !s.families.isEmpty
            play.wakeAfter(0.0)
        }
        .trigger("r", "Use Inter") { s, _ in s.active = false }
        .variant("Before load") { _, _ in }
        .variant("Loaded") { s, tx in
            s.families = tx.addFont(bundledIBMPlexMonoData())
            s.active = !s.families.isEmpty
        }
}

/// The "Layout/Fit & fractions" story: `wFit`, `hFit`, `selfAuto`, and `hFrac`.
public struct LayoutDemo: Sendable {
    public var align: Int
    public var split: Float

    public init(align: Int = 0, split: Float = 0.4) {
        self.align = align
        self.split = split
    }
}

public func layoutDemoView(_ s: LayoutDemo, _ cx: inout Cx<LayoutDemo>) -> El<LayoutDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let accent2 = Tok.accent(4, dark: cx.systemDark)

    func pill(_ key: String, _ label: String, bg: Color) -> El<LayoutDemo> {
        row()
            .key(key)
            .wFit()
            .h(28)
            .px(12)
            .centerY()
            .rounded(14)
            .bg(bg)
            .child(text(label).font(Tok.Typography.label).color(.white))
    }

    let alignLabel: String
    let fitBox: El<LayoutDemo>
    switch s.align % 4 {
    case 0:
        alignLabel = "col() · default stretch"
        fitBox = col()
            .wFull()
            .gap(8)
            .child(
                row()
                    .h(28)
                    .px(12)
                    .centerY()
                    .rounded(Tok.Radius.sm)
                    .bg(t.controlTrack)
                    .child(text("Default child (stretches)").font(Tok.Typography.label).color(t.textSecondary))
            )
            .child(pill("fit-pill", "w_fit() pill hugs content", bg: accent))
            .child(
                row()
                    .h(28)
                    .px(12)
                    .centerY()
                    .rounded(Tok.Radius.sm)
                    .bg(t.controlTrack)
                    .selfStart()
                    .selfAuto()
                    .child(text("self_start().self_auto() restores stretch").font(Tok.Typography.label).color(t.text))
            )
    case 1:
        alignLabel = "col().items_center()"
        fitBox = col()
            .wFull()
            .itemsCenter()
            .gap(8)
            .child(pill("fit-pill", "w_fit() centred by col", bg: accent))
            .child(pill("auto-pill", "self_start().self_auto() centred", bg: accent2).selfStart().selfAuto())
    case 2:
        alignLabel = "col().items_end()"
        fitBox = col()
            .wFull()
            .itemsEnd()
            .gap(8)
            .child(pill("fit-pill", "w_fit() aligned end", bg: accent))
            .child(pill("auto-pill", "self_start().self_auto() aligned end", bg: accent2).selfStart().selfAuto())
    default:
        alignLabel = "row().center_y()"
        fitBox = row()
            .wFull()
            .h(72)
            .centerY()
            .gap(8)
            .child(pill("fit-pill", "w_fit() centred in row", bg: accent))
            .child(
                col()
                    .hFit()
                    .px(10)
                    .py(6)
                    .rounded(Tok.Radius.sm)
                    .bg(t.controlTrack)
                    .child(text("h_fit() chip").font(Tok.Typography.label).color(t.text))
            )
    }

    let topPct = Int((s.split * 100.0).rounded())
    let botPct = 100 - topPct
    let fracBox: El<LayoutDemo> = row()
        .wFull()
        .h(140)
        .gap(12)
        .child(
            col()
                .grow(1)
                .hFull()
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
                .p(6)
                .child(
                    row()
                        .wFull()
                        .hFrac(s.split)
                        .px(10)
                        .centerY()
                        .rounded(Tok.Radius.sm)
                        .bg(accent)
                        .child(text(String(format: "h_frac(%.2f) · %d%%", s.split, topPct)).font(Tok.Typography.label).color(.white))
                )
                .child(
                    row()
                        .wFull()
                        .hFrac(1.0 - s.split)
                        .px(10)
                        .centerY()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .child(text(String(format: "h_frac(%.2f) · %d%%", 1.0 - s.split, botPct)).font(Tok.Typography.label).color(t.text))
                )
        )
        .child(
            row()
                .w(140)
                .hFull()
                .p(8)
                .gap(6)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .outline(width: 1, offset: 0, color: t.cardBorder)
                .child(el().w(8).rounded(4).bg(t.controlTrack))
                .child(
                    col()
                        .hFit()
                        .px(8)
                        .py(6)
                        .rounded(Tok.Radius.sm)
                        .bg(accent2)
                        .child(text("h_fit()").font(Tok.Typography.label).color(.white))
                )
        )

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(420)
                .gap(16)
                .child(
                    col()
                        .wFull()
                        .gap(6)
                        .child(text("w_fit / self_auto — \(alignLabel)").font(Tok.Typography.label).color(t.textSecondary))
                        .child(
                            col()
                                .wFull()
                                .p(12)
                                .rounded(Tok.Radius.md)
                                .bg(t.card)
                                .outline(width: 1, offset: 0, color: t.cardBorder)
                                .child(fitBox)
                        )
                )
                .child(
                    col()
                        .wFull()
                        .gap(6)
                        .child(text("h_frac split & h_fit in stretching row").font(Tok.Typography.label).color(t.textSecondary))
                        .child(fracBox)
                )
        )
}

public func layoutDemoStory() -> Story<LayoutDemo> {
    Story(path: "Layout/Fit & fractions", { LayoutDemo() }, layoutDemoView)
        .trigger("a", "Cycle alignment") { s, _ in s.align = (s.align + 1) % 4 }
        .trigger("s", "Cycle split") { s, _ in
            s.split = s.split < 0.3 ? 0.4 : (s.split < 0.55 ? 0.65 : 0.25)
        }
        .variant("40 / 60 · stretch") { _, _ in }
        .variant("25 / 75 · centred col") { s, _ in
            s.align = 1
            s.split = 0.25
        }
        .variant("65 / 35 · row center_y") { s, _ in
            s.align = 3
            s.split = 0.65
        }
}

/// One sampled element captured by `Tx.readElements` in the "Layout/Element inspector" story.
public struct InspectedRow: Sendable, Equatable {
    public var key: String
    public var fill: Color
    public var border: Color?
    public var detail: String

    public init(key: String, fill: Color, border: Color?, detail: String) {
        self.key = key
        self.fill = fill
        self.border = border
        self.detail = detail
    }
}

public let inspectKeys: [String] = ["sample-pill", "sample-card", "sample-trunc", "sample-scroll"]

/// The "Layout/Element inspector" story: inspects the presented frame via `Tx.readElements`
/// and highlights sample elements' fills, borders, descriptions, text metrics, and clips.
public struct ElementInspector: Sendable {
    public var total: Int = 0
    public var bordered: Int = 0
    public var clipped: Int = 0
    public var highlight: Bool = false
    public var pendingInspect: Bool = false
    public var rows: [InspectedRow] = []

    public init(
        total: Int = 0,
        bordered: Int = 0,
        clipped: Int = 0,
        highlight: Bool = false,
        pendingInspect: Bool = false,
        rows: [InspectedRow] = []
    ) {
        self.total = total
        self.bordered = bordered
        self.clipped = clipped
        self.highlight = highlight
        self.pendingInspect = pendingInspect
        self.rows = rows
    }

    public mutating func capture(_ elements: [ElementInfo]) {
        self.total = elements.count
        self.bordered = elements.filter { $0.borderColor != nil }.count
        self.clipped = elements.filter(\.clips).count
        self.highlight = true
        self.rows = inspectKeys.compactMap { key in
            guard let e = elements.first(where: { $0.key == key }) else { return nil }
            var parts: [String] = []
            if let b = e.borderColor {
                parts.append("border \(b.hex())")
            }
            if let d = e.a11yDescription {
                parts.append("desc '\(d)'")
            }
            if let ts = e.textSize, ts.count >= 2 {
                parts.append(String(format: "text %.0f×%.0f%@", ts[0], ts[1], e.textCut ? " (cut)" : ""))
            }
            if e.inset != [0, 0, 0, 0] {
                parts.append("inset \(e.inset.map { Int($0.rounded()) })")
            }
            if e.clips {
                parts.append("clips axes=\(e.scrollAxes)")
            }
            return InspectedRow(
                key: key,
                fill: e.fill,
                border: e.borderColor,
                detail: parts.isEmpty ? "fill \(e.fill.hex())" : parts.joined(separator: " · ")
            )
        }
    }
}

private func inspectorPoll(_ s: inout ElementInspector, _ now: Double, _ play: inout Play<ElementInspector>) -> Bool {
    if s.pendingInspect {
        s.pendingInspect = false
        play.tx.readElements { (state: inout ElementInspector, elements: [ElementInfo], _) in
            state.capture(elements)
        }
    }
    return false
}

public func inspectorView(_ s: ElementInspector, _ cx: inout Cx<ElementInspector>) -> El<ElementInspector> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let green = Tok.accent(4, dark: cx.systemDark)

    func hi(_ node: El<ElementInspector>) -> El<ElementInspector> {
        s.highlight ? node.outline(width: 1, offset: 2, color: accent) : node
    }

    let samples: El<ElementInspector> = row()
        .wFull()
        .gap(10)
        .centerY()
        .child(
            hi(
                row()
                    .key("sample-pill")
                    .h(32)
                    .px(12)
                    .center()
                    .rounded(16)
                    .bg(accent)
                    .role(.button)
                    .label("Deploy")
                    .description("Deploys the active build")
                    .focusable(true)
                    .child(text("Deploy").font(Tok.Typography.label).color(.white))
            )
        )
        .child(
            hi(
                col()
                    .key("sample-card")
                    .size(104, 44)
                    .p(8)
                    .center()
                    .rounded(Tok.Radius.sm)
                    .bg(t.card)
                    .border(1.5, green)
                    .borderLayout()
                    .child(text("Bordered").font(Tok.Typography.label).color(t.text))
            )
        )
        .child(
            hi(
                row()
                    .key("sample-trunc-wrap")
                    .w(96)
                    .h(32)
                    .px(8)
                    .centerY()
                    .rounded(Tok.Radius.sm)
                    .bg(t.card)
                    .child(
                        text("Long label that truncates cleanly")
                            .key("sample-trunc")
                            .font(Tok.Typography.label)
                            .color(t.text)
                            .truncate()
                    )
            )
        )
        .child(
            hi(
                col()
                    .key("sample-scroll")
                    .size(96, 44)
                    .p(6)
                    .gap(4)
                    .rounded(Tok.Radius.sm)
                    .bg(t.card)
                    .scroll()
                    .child(text("Row 1").font(Tok.Typography.label).color(t.text))
                    .child(text("Row 2").font(Tok.Typography.label).color(t.textSecondary))
                    .child(text("Row 3").font(Tok.Typography.label).color(t.textSecondary))
            )
        )

    let summary = s.rows.isEmpty
        ? "Press Inspect frame to snapshot ElementInfo via Tx::read_elements"
        : "\(s.total) elements · \(s.bordered) bordered · \(s.clipped) clipping"

    func swatch(_ c: Color) -> El<ElementInspector> {
        el().size(12, 12).rounded(3).bg(c).border(1, t.cardBorder)
    }

    var report: El<ElementInspector> = col()
        .wFull()
        .p(12)
        .gap(6)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .outline(width: 1, offset: 0, color: t.cardBorder)
        .child(text(summary).key("inspect-summary").font(Tok.Typography.label).color(t.textSecondary))

    for r in s.rows {
        var rowEl: El<ElementInspector> = row()
            .wFull()
            .gap(8)
            .centerY()
            .child(swatch(r.fill))
        if let border = r.border {
            rowEl = rowEl.child(swatch(border))
        }
        rowEl = rowEl
            .child(text(r.key).font(Tok.Typography.label).color(t.text))
            .child(text(r.detail).font(Tok.Typography.label).color(t.textSecondary).truncate())
        report = report.child(rowEl)
    }

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(480)
                .gap(14)
                .child(samples)
                .child(
                    row()
                        .gap(8)
                        .child(
                            row()
                                .key("inspect-btn")
                                .h(28)
                                .px(12)
                                .center()
                                .rounded(Tok.Radius.sm)
                                .bg(t.controlTrack)
                                .hover(t.hover)
                                .role(.button)
                                .label("Inspect frame")
                                .description("Reads presented ElementInfo list")
                                .focusable(true)
                                .child(text("Inspect frame").font(Tok.Typography.label).color(t.text))
                                .onPress { _, tx in
                                    tx.readElements { (state: inout ElementInspector, elements: [ElementInfo], _) in
                                        state.capture(elements)
                                    }
                                }
                        )
                        .child(
                            row()
                                .key("clear-inspect")
                                .h(28)
                                .px(12)
                                .center()
                                .rounded(Tok.Radius.sm)
                                .bg(t.controlTrack)
                                .hover(t.hover)
                                .role(.button)
                                .label("Clear")
                                .focusable(true)
                                .child(text("Clear").font(Tok.Typography.label).color(t.text))
                                .onClick { state in state = ElementInspector() }
                        )
                )
                .child(report)
        )
}

public func elementInspectorStory() -> Story<ElementInspector> {
    Story(path: "Layout/Element inspector", { ElementInspector() }, inspectorView)
        .poll(inspectorPoll)
        .trigger("i", "Inspect frame") { s, play in
            s.pendingInspect = true
            play.wakeAfter(0.0)
        }
        .variant("Idle") { _, _ in }
        .variant("Inspected") { s, _ in s.pendingInspect = true }
}

/// The "Controls/Focus card" story: focusable cards styled via `El.onFocusChange`,
/// `El.onFocusWithinChange`, `El.focusBorder`, `Tx.focusWithin`, and `Tx.focusVisible`.
public struct FocusCard: Sendable {
    public var cardAFocused: Bool = false
    public var cardBFocused: Bool = false
    public var groupWithin: Bool = false
    public var focusVisible: Bool = false
    public var lastWithinGroup: Bool = false
    public var transitions: Int = 0

    public init(
        cardAFocused: Bool = false,
        cardBFocused: Bool = false,
        groupWithin: Bool = false,
        focusVisible: Bool = false,
        lastWithinGroup: Bool = false,
        transitions: Int = 0
    ) {
        self.cardAFocused = cardAFocused
        self.cardBFocused = cardBFocused
        self.groupWithin = groupWithin
        self.focusVisible = focusVisible
        self.lastWithinGroup = lastWithinGroup
        self.transitions = transitions
    }
}

public func focusCardView(_ s: FocusCard, _ cx: inout Cx<FocusCard>) -> El<FocusCard> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)

    func card(_ key: String, _ title: String, _ subtitle: String, focused: Bool, isA: Bool) -> El<FocusCard> {
        col()
            .key(key)
            .w(170)
            .p(12)
            .gap(4)
            .rounded(Tok.Radius.md)
            .bg(focused ? t.controlTrack : t.card)
            .border(1.5, t.cardBorder)
            .focusBorder(accent)
            .noFocusRing()
            .focusable(true)
            .role(.button)
            .label(title)
            .onFocusChange { state, on, tx in
                if isA { state.cardAFocused = on } else { state.cardBFocused = on }
                state.focusVisible = on && tx.focusVisible()
                state.lastWithinGroup = tx.focusWithin("focus-group")
                state.transitions += 1
            }
            .child(text(title).font(Tok.Typography.body).color(t.text))
            .child(text(subtitle).font(Tok.Typography.label).color(t.textSecondary))
            .child(
                text(focused ? (s.focusVisible ? "Keyboard focus" : "Pointer focus") : "Idle")
                    .font(Tok.Typography.label)
                    .color(focused ? accent : t.textSecondary)
            )
    }

    let status = "group within: \(s.groupWithin) · focus_visible: \(s.focusVisible) · transitions: \(s.transitions)"

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .gap(12)
        .child(
            col()
                .key("focus-group")
                .p(14)
                .gap(10)
                .rounded(Tok.Radius.lg)
                .bg(t.bg)
                .border(1, s.groupWithin ? accent : t.cardBorder)
                .onFocusWithinChange { state, within, tx in
                    state.groupWithin = within
                    state.lastWithinGroup = tx.focusWithin("focus-group")
                }
                .child(
                    text(s.groupWithin ? "Card group · focus within" : "Card group · click or Tab to focus")
                        .key("group-header")
                        .font(Tok.Typography.label)
                        .color(s.groupWithin ? accent : t.textSecondary)
                )
                .child(
                    row()
                        .gap(10)
                        .child(card("card-a", "Primary card", "Tab shows accent border", focused: s.cardAFocused, isA: true))
                        .child(card("card-b", "Secondary card", "Click keeps rest border", focused: s.cardBFocused, isA: false))
                )
        )
        .child(
            row()
                .gap(10)
                .centerY()
                .child(
                    row()
                        .key("blur-btn")
                        .h(26)
                        .px(10)
                        .center()
                        .rounded(Tok.Radius.sm)
                        .bg(t.controlTrack)
                        .hover(t.hover)
                        .role(.button)
                        .label("Blur")
                        .focusable(true)
                        .onPress { _, tx in tx.blur() }
                        .child(text("Blur").font(Tok.Typography.label).color(t.text))
                )
                .child(text(status).key("focus-status").font(Tok.Typography.label).color(t.textSecondary))
        )
}

public func focusCardStory() -> Story<FocusCard> {
    Story(path: "Controls/Focus card", { FocusCard() }, focusCardView)
        .variant("Resting") { _, _ in }
        .variant("Card focused") { s, _ in
            s.cardAFocused = true
            s.groupWithin = true
            s.focusVisible = true
        }
}

// MARK: - CLI & Env FPS Configuration

public func configuredRevealFps(
    arguments: [String] = ToolingProcessArgs.extraArgs(),
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> Float {
    for (i, arg) in arguments.enumerated() {
        if arg == "--reveal-fps", i + 1 < arguments.count, let hz = Float(arguments[i + 1]) {
            return hz
        }
        if arg.hasPrefix("--reveal-fps="), let hz = Float(String(arg.dropFirst("--reveal-fps=".count))) {
            return hz
        }
    }
    if let raw = environment["RUNE_REVEAL_FPS"], let hz = Float(raw) {
        return hz
    }
    return 0.0
}

public func configuredAmbientFps(
    arguments: [String] = ToolingProcessArgs.extraArgs(),
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> Float {
    for (i, arg) in arguments.enumerated() {
        if arg == "--ambient-fps", i + 1 < arguments.count, let hz = Float(arguments[i + 1]) {
            return hz
        }
        if arg.hasPrefix("--ambient-fps="), let hz = Float(String(arg.dropFirst("--ambient-fps=".count))) {
            return hz
        }
    }
    if let raw = environment["RUNE_AMBIENT_FPS"], let hz = Float(raw) {
        return hz
    }
    return 0.0
}

// MARK: - Playground Host & App Entry Point

@main
public enum RunePlaygroundApp {
    public static func makeHost() -> PlaygroundHost<PlaygroundPrefsState> {
        PlaygroundHost<PlaygroundPrefsState>()
            .enabled(true)
            .page("Lists/Live devices", view: devicesPage)
            .trigger("Lists/Many devices", key: "a", label: "Add device") { s, _ in
                s.devices.append("New device")
            }
            .trigger("Lists/Many devices", key: "x", label: "Remove the last") { s, _ in
                if !s.devices.isEmpty { s.devices.removeLast() }
            }
            .side("Lists/Many devices", view: deviceCountSide)
            .variant("Lists/Many devices", name: "Six") { _ in }
            .variant("Lists/Many devices", name: "Just this one") { s in
                s.devices = Array(s.devices.prefix(1))
            }
            .variant("Lists/Many devices", name: "Long names") { s in
                s.devices = [
                    "Studio desk in the back office",
                    "Travel laptop (borrowed for the conference)",
                    "Kitchen tablet",
                ]
            }
            .story(
                PlaygroundStory(
                    path: "Lists/Every device",
                    makeState: {
                        PlaygroundPrefsState(devices: everyDeviceList)
                    },
                    view: { s, _, cx in
                        col().wFull().hFull().scroll().child(devicesListView(s, &cx))
                    }
                )
            )
            .story(scrollAnchorStory())
            .story(virtualItemsStory())
            .story(liveTailStory())
            .story(scaleReadoutStory())
            .story(
                PlaygroundStory(
                    path: "Windows/Preferences",
                    makeState: { PlaygroundPrefsState() },
                    view: { s, _, cx in preferencesView(s, &cx) }
                )
            )
            .story(
                PlaygroundStory(
                    path: "Progress/Upload",
                    makeState: { PlaygroundPrefsState() },
                    view: { s, _, cx in uploadView(s, &cx) }
                )
            )
            .trigger("Progress/Upload", key: "r", label: "Run, pause, resume") { u, tx in
                u.uploadRunning = true
                u.uploadReplayPending = true
                u.uploadReplayStart = nil
                u.uploadPausedByReplay = false
                u.uploadResumedByReplay = false
                tx.wakeAfter(0.0)
            }
            .trigger("Progress/Upload", key: "f", label: "Finish") { u, _ in
                u.uploadProgress = 100
                u.uploadRunning = false
            }
            .variant("Progress/Upload", name: "From the start") { _ in }
            .variant("Progress/Upload", name: "Half done") { $0.uploadProgress = 48 }
            .story(syncToastStory())
            .story(hoverPressStory())
            .story(anyPressStory())
            .story(pointerLockStory())
            .story(pressPointerStory())
            .story(loopsPressStory())
            .story(ambientFpsStory())
            .story(
                PlaygroundStory(
                    path: "Controls/Switches/Toggle",
                    makeState: { PlaygroundPrefsState(switchOn: true, switchDimmed: false, switchLabel: "Sync across devices") },
                    view: { s, _, cx in switchStoryView(s, &cx) }
                )
            )
            .trigger("Controls/Switches/Toggle", key: "t", label: "Flip") { s, _ in
                s.switchOn.toggle()
            }
            .variant("Controls/Switches/Toggle", name: "On") { _ in }
            .variant("Controls/Switches/Toggle", name: "Off") { $0.switchOn = false }
            .variant("Controls/Switches/Toggle", name: "Dimmed") { $0.switchDimmed = true }
            .story(
                PlaygroundStory(
                    path: "Controls/Switches/Long label",
                    makeState: {
                        PlaygroundPrefsState(switchOn: false, switchDimmed: false, switchLabel: "Only sync over Wi-Fi when on battery")
                    },
                    view: { s, _, cx in switchStoryView(s, &cx) }
                )
            )
            .story(focusCardStory())
            .story(anyHandlersStory())
            .story(
                PlaygroundStory(
                    path: "Controls/Rows/Two devices",
                    makeState: { PlaygroundPrefsState(devices: ["Studio desk", "Travel laptop"]) },
                    view: { s, _, cx in devicesListView(s, &cx) }
                )
            )
            .story(
                PlaygroundStory(
                    path: "Controls/Rows/One device",
                    makeState: { PlaygroundPrefsState(devices: ["Studio desk"]) },
                    view: { s, _, cx in devicesListView(s, &cx) }
                )
            )
            .story(
                PlaygroundStory(
                    path: "Controls/Rows/Long names",
                    makeState: {
                        PlaygroundPrefsState(devices: [
                            "Studio desk in the back office",
                            "Travel laptop (borrowed for the conference)",
                        ])
                    },
                    view: { s, _, cx in devicesListView(s, &cx) }
                )
            )
            .story(layoutDemoStory())
            .story(hapticsStory())
            .story(textIndentStory())
            .story(positionedPdfStory())
            .story(inlineBoxStory())
            .story(emojiFamilyStory())
            .story(revealFpsStory())
            .story(runtimeFontStory())
            .story(elementInspectorStory())
            .story(mountStory())
            .story(pickStory())
            .groupOrder(["Controls"])
            .startFolded(true)
            .knob(.toggle(id: "compact-density", label: "Compact density", defaultValue: false))
            .knob(.slider(id: "preview-scale", label: "Preview scale", min: 0.75, max: 1.5, step: 0.05, defaultValue: 1.0))
            .knob(.choice(id: "accent-mode", label: "Accent", options: ["Blue", "Green", "Amber"], defaultIndex: 0))
            .knob(.text(id: "preview-tag", label: "Status tag", defaultValue: "Live"))
            .viewportPresets([
                ViewportPreset(name: "Compact", size: Vec2(420, 300)),
                ViewportPreset(name: "Wide", size: Vec2(900, 560)),
            ])
    }

    /// Parses `--hot-theme <FILE.json>` from CLI arguments or `RUNE_HOT_THEME` env var.
    public static func configuredHotThemeURL(
        arguments: [String] = ToolingProcessArgs.extraArgs(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let idx = arguments.firstIndex(of: "--hot-theme"), idx + 1 < arguments.count {
            return URL(fileURLWithPath: arguments[idx + 1])
        }
        if let raw = environment["RUNE_HOT_THEME"], !raw.isEmpty {
            return URL(fileURLWithPath: raw)
        }
        return nil
    }

    public static func makeApp(
        arguments: [String] = ToolingProcessArgs.extraArgs(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> App<PlaygroundPrefsState> {
        let app = App<PlaygroundPrefsState>(
            title: "Preferences",
            size: Vec2(640, 420),
            state: PlaygroundPrefsState(),
            view: preferencesView
        )
        .scene("Sections/General") { s, _ in
            s.section = .general
        }
        .scene("Sections/Sync paused") { s, _ in
            s.section = .sync
            s.sync = false
        }
        .scene("Lists/Many devices") { s, _ in
            s.section = .devices
            s.devices.append(contentsOf: ["Kitchen tablet", "Spare phone", "Lab machine", "Old desktop"])
        }
        .poll(uploadPoll)
        .revealFps(configuredRevealFps(arguments: arguments, environment: environment))
        .ambientFps(configuredAmbientFps(arguments: arguments, environment: environment))
        .playground(makeHost())

        if let themeURL = configuredHotThemeURL(arguments: arguments, environment: environment) {
            let handle = app.handle()
            if let loader = try? HotThemeLoader(url: themeURL, dark: true, handle: handle) {
                HotThemeRetainer.retain(loader)
            }
        }
        return app
    }

    @MainActor
    public static func main() throws {
        try makeApp().run()
    }
}

private final class HotThemeRetainer: @unchecked Sendable {
    private static let shared = HotThemeRetainer()
    private let lock = NSLock()
    private var retained: [HotThemeLoader] = []
    static func retain(_ loader: HotThemeLoader) {
        shared.lock.lock()
        shared.retained.append(loader)
        shared.lock.unlock()
    }
}
