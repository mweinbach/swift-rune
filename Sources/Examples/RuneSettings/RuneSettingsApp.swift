import Foundation
import Rune
import RuneKit
import RuneMotion

public let defaultFontID: String = "__default__"

public struct SettingsState: Sendable {
    public var appearance: ColorScheme = .system
    public var backdropEnabled: Bool = false
    public var backdrop: WindowBackdrop = .none
    public var appHandle: AppHandle<SettingsState>? = nil
    public var accent: Int = 0
    public var launchAtLogin: Bool = true
    /// The OS login-item registration, once read or set (`login_item_status`, 0a3441c31).
    public var loginItemStatus: LoginItemStatus? = nil
    /// Bumped per toggle so a stale background result never overwrites a newer one.
    public var loginItemSeq: UInt64 = 0
    public var menuBar: Bool = true
    public var sounds: Bool = false
    /// Slider position 0..1; animation speed is 2^(2v - 1), so the middle is 1x.
    public var speed: Float = 0.5
    public var reduceMotion: Bool = false
    public var sansFont: String? = nil
    public var monoFont: String? = nil
    public var sansPicker: ComboboxState = ComboboxState()
    public var monoPicker: ComboboxState = ComboboxState()
    public var aboutOpen: Bool = false
    public var quitConfirm: Bool = false

    public init(
        appearance: ColorScheme = .system,
        backdropEnabled: Bool = false,
        backdrop: WindowBackdrop = .none,
        appHandle: AppHandle<SettingsState>? = nil,
        accent: Int = 0,
        launchAtLogin: Bool = true,
        menuBar: Bool = true,
        sounds: Bool = false,
        speed: Float = 0.5,
        reduceMotion: Bool = false,
        sansFont: String? = nil,
        monoFont: String? = nil,
        sansPicker: ComboboxState = ComboboxState(),
        monoPicker: ComboboxState = ComboboxState(),
        aboutOpen: Bool = false,
        quitConfirm: Bool = false
    ) {
        self.appearance = appearance
        self.backdropEnabled = backdropEnabled
        self.backdrop = backdrop
        self.appHandle = appHandle
        self.accent = accent
        self.launchAtLogin = launchAtLogin
        self.menuBar = menuBar
        self.sounds = sounds
        self.speed = speed
        self.reduceMotion = reduceMotion
        self.sansFont = sansFont
        self.monoFont = monoFont
        self.sansPicker = sansPicker
        self.monoPicker = monoPicker
        self.aboutOpen = aboutOpen
        self.quitConfirm = quitConfirm
    }

    public func applyFonts(_ tx: inout Tx) {
        func quote(_ name: String) -> String {
            let escaped = name
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        let sans = sansFont.map { "\(quote($0)), Inter" } ?? "Inter"
        let mono = monoFont.map { "\(quote($0)), ui-monospace" } ?? "ui-monospace"
        tx.setFontFamilies(sans, mono)
    }
}

public func applyColorScheme(_ s: inout SettingsState, _ scheme: ColorScheme, _ tx: inout Tx) {
    s.appearance = scheme
    tx.setColorScheme(scheme)
    s.appHandle?.setColorScheme(scheme)
    tx.colorMotion(Tok.Motion.CALM)
}

/// Flips launch-at-login and registers it with the OS off the main thread, reverting the toggle
/// when registration fails (`toggle_launch_at_login`, upstream 0a3441c31).
public func toggleLaunchAtLogin(_ s: inout SettingsState) {
    let target = !s.launchAtLogin
    s.launchAtLogin = target
    guard let handle = s.appHandle else { return }
    s.loginItemSeq &+= 1
    let seq = s.loginItemSeq
    RuneTask.spawn(name: "settings login item") {
        let result = setLoginItem(target)
        handle.updateIf { s, _ in
            guard s.loginItemSeq == seq else { return false }
            switch result {
            case .success(let status):
                s.loginItemStatus = status
                s.launchAtLogin = status.isEnabled
            case .failure:
                s.launchAtLogin = !target
            }
            return true
        }
    }
}

public func speedOf(_ v: Float) -> Float {
    powf(2.0, v * 2.0 - 1.0)
}

private func isBackdropActive(_ backdrop: WindowBackdrop) -> Bool {
    backdrop != .none
}

private struct SettingsPaint {
    let t: ThemeTokens
    let accent: Color
    let hair: Float
}

private let appearances: [(ColorScheme, String)] = [
    (.system, "System"),
    (.light, "Light"),
    (.dark, "Dark"),
]

private let accentNames: [String] = [
    "blue",
    "purple",
    "pink",
    "orange",
    "green",
    "graphite",
]

private let backdrops: [(WindowBackdrop, String)] = [
    (.none, "None"),
    (.blur, "Blur"),
    (.mica, "Mica"),
    (.micaAlt, "Mica Alt"),
    (.acrylic, "Acrylic"),
]

private func backdropName(_ backdrop: WindowBackdrop) -> String {
    backdrops.first(where: { $0.0 == backdrop })?.1 ?? "None"
}

public func settingsView(_ s: SettingsState, _ cx: inout Cx<SettingsState>) -> El<SettingsState> {
    let dark: Bool = switch s.appearance {
    case .system: cx.systemDark
    case .light: false
    case .dark: true
    }
    cx.reducedMotion(s.reduceMotion)
    cx.timeScale(speedOf(s.speed))
    let p = SettingsPaint(
        t: Tok.theme(dark: dark),
        accent: Tok.accent(s.accent, dark: dark),
        hair: 1.0 / max(1.0, cx.pixelScale)
    )
    let t = p.t
    var k = Kit.neutral(dark: dark)
    k.c.bgAccent = p.accent
    k.c.borderFocus = p.accent

    var overlays: [El<SettingsState>] = []
    let sansControl = fontPicker(
        s,
        kit: k,
        overlays: &overlays,
        cx: cx,
        key: "sans-font",
        label: "Interface font",
        defaultLabel: "Default (Inter)",
        current: s.sansFont,
        pickerPath: \.sansPicker,
        monoOnly: false
    ) { state, chosen, tx in
        state.sansFont = (chosen != defaultFontID) ? chosen : nil
        state.applyFonts(&tx)
    }
    let monoControl = fontPicker(
        s,
        kit: k,
        overlays: &overlays,
        cx: cx,
        key: "mono-font",
        label: "Monospace font",
        defaultLabel: "Default (System)",
        current: s.monoFont,
        pickerPath: \.monoPicker,
        monoOnly: true
    ) { state, chosen, tx in
        state.monoFont = (chosen != defaultFontID) ? chosen : nil
        state.applyFonts(&tx)
    }

    let activeBackdrop = cx.windowBackdrop()
    let blurSupported = cx.windowBackdropSupported(.blur)
    let windowBg: Color
    switch activeBackdrop {
    case .blur:
        windowBg = t.bg.alpha(0.75)
    case _ where isBackdropActive(activeBackdrop):
        windowBg = .transparent
    default:
        windowBg = t.bg
    }

    var appearanceRows: [El<SettingsState>] = [
        settingRow(p, key: "theme", label: "Theme", onPress: nil, control: segmented(p, current: s.appearance)),
        settingRow(p, key: "accent", label: "Accent colour", onPress: nil, control: swatches(p, current: s.accent, dark: dark)),
    ]
    if s.backdropEnabled || isBackdropActive(activeBackdrop) {
        appearanceRows.append(backdropRow(p, requested: s.backdrop, active: activeBackdrop, blurSupported: blurSupported))
    }

    var window: El<SettingsState> = col()
        .key("window")
        .role(.region)
        .bg(windowBg)
        .wFull()
        .hFull()
        .child(
            titlebar(
                p,
                insets: cx.chromeInsets(),
                maximized: cx.isMaximized(),
                fullScreen: cx.isFullScreen()
            )
        )
        .child(
            col()
                .key("content")
                .grow(1)
                .minH(0)
                .scroll()
                .px(Tok.Space.S6)
                .pt(Tok.Space.S1)
                .pb(Tok.Space.S6)
                .gap(Tok.Space.S6)
                .clipFade(left: 0, top: Tok.Space.S1, right: 0, bottom: Tok.Space.S6)
                .child(section(p, key: "appearance", title: "Appearance", rows: appearanceRows))
                .child(
                    section(
                        p,
                        key: "general",
                        title: "General",
                        rows: [
                            toggleRow(
                                p,
                                key: "login",
                                label: s.loginItemStatus == .requiresApproval
                                    ? "Launch at login (needs approval in System Settings)"
                                    : "Launch at login",
                                on: s.launchAtLogin,
                                flip: toggleLaunchAtLogin
                            ),
                            toggleRow(p, key: "menubar", label: "Show in menu bar", on: s.menuBar) {
                                $0.menuBar.toggle()
                            },
                            toggleRow(p, key: "sounds", label: "Play sounds", on: s.sounds) {
                                $0.sounds.toggle()
                            },
                        ]
                    )
                )
                .child(
                    section(
                        p,
                        key: "motion",
                        title: "Motion",
                        rows: [
                            settingRow(p, key: "speed", label: "Animation speed", onPress: nil, control: speedControl(p, dark: dark, v: s.speed)),
                            toggleRow(p, key: "reduce", label: "Reduce motion", on: s.reduceMotion) {
                                $0.reduceMotion.toggle()
                            },
                        ]
                    )
                )
                .child(
                    section(
                        p,
                        key: "fonts",
                        title: "Fonts",
                        rows: [
                            settingRow(p, key: "sans-font-row", label: "Interface font", onPress: nil, control: sansControl),
                            settingRow(p, key: "mono-font-row", label: "Monospace font", onPress: nil, control: monoControl),
                        ]
                    )
                )
        )

    if s.aboutOpen {
        window = window.child(
            modalSheet(
                p,
                key: "about-dialog",
                title: "About Settings",
                body: "Custom macOS app-menu About item (MenuItem::about), replacing AppKit's standard About panel.",
                actions: row()
                    .key("actions")
                    .justifyEnd()
                    .child(sheetButton(p, key: "about-done", label: "Done", primary: true) { state, _ in
                        state.aboutOpen = false
                    }),
                dismiss: { $0.aboutOpen = false }
            )
        )
    }

    if s.quitConfirm {
        window = window.child(
            modalSheet(
                p,
                key: "quit-dialog",
                title: "Quit Settings?",
                body: "⌘Q is claimed by this app's Close Settings menu item; the built-in Quit item yields its shortcut.",
                actions: row()
                    .key("actions")
                    .justifyEnd()
                    .gap(Tok.Space.S2)
                    .child(sheetButton(p, key: "quit-cancel", label: "Cancel", primary: false) { state, _ in
                        state.quitConfirm = false
                    })
                    .child(sheetButton(p, key: "quit-confirm", label: "Quit", primary: true) { _, tx in
                        tx.quit()
                    }),
                dismiss: { $0.quitConfirm = false }
            )
        )
    }

    return RuneKit.root(window, overlays)
}

private func fontPicker(
    _ s: SettingsState,
    kit k: Kit,
    overlays: inout [El<SettingsState>],
    cx: Cx<SettingsState>,
    key: String,
    label: String,
    defaultLabel: String,
    current: String?,
    pickerPath: WritableKeyPath<SettingsState, ComboboxState>,
    monoOnly: Bool,
    choose: @escaping (inout SettingsState, String, inout Tx) -> Void
) -> El<SettingsState> {
    let state = s[keyPath: pickerPath]
    let currentID = current ?? defaultFontID
    // Avoid enumerating system fonts during first-frame launch; query lazily once opened.
    let options: [ComboboxItem]
    if state.isOpen {
        var opts: [ComboboxItem] = [ComboboxItem(id: defaultFontID, label: defaultLabel)]
        for fam in installedFamilies() {
            if monoOnly && !fam.monospace {
                continue
            }
            let n = fam.weights.count
            let weights = n == 1 ? "1 weight" : "\(n) weights"
            let detail = (!monoOnly && fam.monospace) ? "Mono · \(weights)" : weights
            opts.append(ComboboxItem(id: fam.name, label: fam.name, detail: detail))
        }
        options = opts
    } else {
        options = [ComboboxItem(id: currentID, label: current ?? defaultLabel)]
    }
    return Combobox<SettingsState>(key, state: pickerPath, options: options)
        .label(label)
        .current(currentID)
        .placeholder(defaultLabel)
        .searchPlaceholder("Search installed fonts…")
        .width(220.0)
        .placement(.topEnd)
        .onChoose(choose)
        .build(s, kit: k, layer: &overlays, cx: cx)
}

private func titlebar(
    _ p: SettingsPaint,
    insets: ChromeInsets,
    maximized: Bool,
    fullScreen: Bool
) -> El<SettingsState> {
    let status: String
    if fullScreen {
        status = "Full screen"
    } else if maximized {
        status = "Maximized"
    } else {
        status = "Windowed"
    }
    let maxLabel = maximized ? "Restore" : "Maximize"
    let fsLabel = fullScreen ? "Exit full screen" : "Full screen"
    let leading = max(insets.leading, Tok.Space.S3)
    let trailing = max(insets.trailing, Tok.Space.S3)
    let statePill: El<SettingsState> = el()
        .key("window-state")
        .role(.status)
        .label("Window state: \(status)")
        .h(22)
        .px(Tok.Space.S2)
        .center()
        .rounded(Tok.Radius.sm)
        .bg((fullScreen || maximized) ? p.accent.alpha(0.16) : p.t.controlTrack)
        .child(
            text(status)
                .key("label")
                .font(Tok.Typography.label)
                .color((fullScreen || maximized) ? p.accent : p.t.textSecondary)
                .a11yHidden()
        )
    let maxButton = titlebarButton(p, key: "window-maximize", label: maxLabel, active: maximized) { _, tx in
        tx.toggleMaximized()
    }
    let fsButton = titlebarButton(p, key: "window-full-screen", label: fsLabel, active: fullScreen) { _, tx in
        tx.setFullScreen(!fullScreen)
    }
    return row()
        .key("titlebar")
        .h(40)
        .wFull()
        .pl(leading)
        .pr(trailing)
        .centerY()
        .justifyBetween()
        .windowDrag()
        .child(row().key("titlebar-left").centerY().gap(Tok.Space.S2).child(statePill))
        .child(text("Settings").key("title").font(Tok.Typography.title).color(p.t.text))
        .child(
            row()
                .key("titlebar-actions")
                .centerY()
                .gap(Tok.Space.S1)
                .child(maxButton)
                .child(fsButton)
        )
}

private func titlebarButton(
    _ p: SettingsPaint,
    key: String,
    label: String,
    active: Bool,
    action: @escaping (inout SettingsState, inout Tx) -> Void
) -> El<SettingsState> {
    el()
        .key(key)
        .role(.button)
        .label(label)
        .checked(active)
        .focusable(true)
        .h(24)
        .px(Tok.Space.S2)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(active ? p.accent.alpha(0.18) : p.t.controlTrack)
        .hover(p.t.hover)
        .press(p.t.press)
        .onClick(action)
        .child(
            text(label)
                .key("label")
                .font(Tok.Typography.label)
                .color(active ? p.accent : p.t.text)
                .a11yHidden()
        )
}

private func modalSheet(
    _ p: SettingsPaint,
    key: String,
    title: String,
    body: String,
    actions: El<SettingsState>,
    dismiss: @escaping (inout SettingsState) -> Void
) -> El<SettingsState> {
    el()
        .key("backdrop")
        .absolute(x: 0, y: 0)
        .wFull()
        .hFull()
        .center()
        .bg(Color.black.alpha(0.32))
        .child(
            col()
                .key(key)
                .role(.dialog)
                .label(title)
                .modal(clickOutside: true, dismiss: dismiss)
                .w(360)
                .p(Tok.Space.S6)
                .gap(Tok.Space.S3)
                .bg(p.t.card)
                .rounded(Tok.Radius.lg)
                .border(p.hair, p.t.cardBorder)
                .shadow(Shadow(x: 0, y: 8, blur: 28, color: p.t.shadow))
                .child(text(title).key("title").font(Tok.Typography.title).color(p.t.text))
                .child(text(body).key("body").wFull().wrap(.wrap).font(Tok.Typography.body).color(p.t.textSecondary))
                .child(actions)
        )
}

private func sheetButton(
    _ p: SettingsPaint,
    key: String,
    label: String,
    primary: Bool,
    action: @escaping (inout SettingsState, inout Tx) -> Void
) -> El<SettingsState> {
    el()
        .key(key)
        .role(.button)
        .label(label)
        .focusable(true)
        .h(28)
        .px(Tok.Space.S3)
        .center()
        .rounded(Tok.Radius.md)
        .bg(primary ? p.accent : p.t.controlTrack)
        .hover(primary ? p.accent.alpha(0.88) : p.t.hover)
        .press(p.t.press)
        .onClick(action)
        .child(
            text(label)
                .key("label")
                .font(Tok.Typography.label)
                .color(primary ? .white : p.t.text)
                .a11yHidden()
        )
}

private func section(
    _ p: SettingsPaint,
    key: String,
    title: String,
    rows: [El<SettingsState>]
) -> El<SettingsState> {
    var card: El<SettingsState> = col()
        .key("card")
        .p(Tok.Space.S1)
        .bg(p.t.card)
        .rounded(Tok.Radius.lg)
        .border(p.hair, p.t.cardBorder)
        .shadow(Shadow(x: 0, y: 1, blur: 2, color: p.t.shadow))
        .shadow(Shadow(x: 0, y: 8, blur: 24, color: p.t.shadowSoft))

    for (i, r) in rows.enumerated() {
        card = card.child(r)
        if i + 1 < rows.count {
            card = card.child(
                el()
                    .key("sep\(i)")
                    .h(p.hair)
                    .ml(Tok.Space.S3)
                    .mr(Tok.Space.S3)
                    .bg(p.t.separator)
                    .a11yHidden()
            )
        }
    }

    return col()
        .key(key)
        .gap(Tok.Space.S2)
        .child(
            text(title)
                .key("header")
                .font(Tok.Typography.section)
                .color(p.t.textSecondary)
                .ml(Tok.Space.S3)
        )
        .child(card)
}

private func settingRow(
    _ p: SettingsPaint,
    key: String,
    label labelText: String,
    onPress: ((inout SettingsState) -> Void)?,
    control: El<SettingsState>
) -> El<SettingsState> {
    var r: El<SettingsState> = row()
        .key(key)
        .h(44)
        .px(Tok.Space.S3)
        .centerY()
        .justifyBetween()
        .rounded(Tok.Radius.md)
        .label(labelText)
        .child(text(labelText).key("label").font(Tok.Typography.body).color(p.t.text).a11yHidden())
        .child(control)
    if let onPress {
        r = r.hover(p.t.hover).press(p.t.press).focusable(true).onClick(onPress)
    }
    return r
}

private func toggleRow(
    _ p: SettingsPaint,
    key: String,
    label labelText: String,
    on: Bool,
    flip: @escaping (inout SettingsState) -> Void
) -> El<SettingsState> {
    settingRow(p, key: key, label: labelText, onPress: flip, control: toggleControl(p, on: on).a11yHidden())
        .role(.switchControl)
        .checked(on)
        .selected(on ? "true" : "false")
}

private func toggleControl(_ p: SettingsPaint, on: Bool) -> El<SettingsState> {
    let w: Float = 38
    let h: Float = 22
    let k: Float = 18
    let inset = (h - k) / 2.0
    return el()
        .key("switch")
        .role(.switchControl)
        .size(w, h)
        .rounded(h / 2.0)
        .bg(on ? p.accent : p.t.controlOff)
        .animate(Tok.Motion.SNAPPY)
        .child(
            el()
                .key("knob")
                .size(k, k)
                .absolute(x: on ? (w - k - inset) : inset, y: inset)
                .rounded(k / 2.0)
                .bg(p.t.knob)
                .animateLayout(Tok.Motion.SNAPPY)
                .shadow(Shadow(x: 0, y: 1, blur: 3, color: p.t.knobShadow))
                .shadow(Shadow(x: 0, y: 0, blur: 0.5, color: p.t.edge))
        )
}

private func segmented(_ p: SettingsPaint, current: ColorScheme) -> El<SettingsState> {
    let w: Float = 205
    let h: Float = 28
    let pad: Float = 2
    let seg = (w - 2 * pad) / 3.0
    let idx = appearances.firstIndex { $0.0 == current } ?? 0

    var segs: El<SettingsState> = row().key("segments")
    for (i, (appearance, name)) in appearances.enumerated() {
        let isSelected = i == idx
        segs = segs.child(
            El<SettingsState>()
                .key(name)
                .role(.tab)
                .label(name)
                .checked(isSelected)
                .selected(isSelected ? "true" : "false")
                .focusable(true)
                .size(seg, h - 2 * pad)
                .center()
                .rounded(Tok.Radius.sm)
                .hover(isSelected ? .transparent : p.t.hover)
                .onClick { state, tx in
                    applyColorScheme(&state, appearance, &tx)
                }
                .child(
                    text(name)
                        .key("label")
                        .font(Tok.Typography.label)
                        .color(isSelected ? p.t.text : p.t.textSecondary)
                        .a11yHidden()
                )
        )
    }

    return el()
        .key("segmented")
        .role(.group)
        .size(w, h)
        .p(pad)
        .rounded(Tok.Radius.md)
        .bg(p.t.controlTrack)
        .animate(Tok.Motion.SNAPPY)
        .child(
            el()
                .key("indicator")
                .size(seg, h - 2 * pad)
                .absolute(x: pad + Float(idx) * seg, y: pad)
                .rounded(Tok.Radius.sm)
                .bg(p.t.indicator)
                .shadow(Shadow(x: 0, y: 1, blur: 3, color: p.t.shadow))
                .shadow(Shadow(x: 0, y: 0, blur: 0.5, color: p.t.edge))
                .animateLayout(LayoutAnim.lead(lead: MotionTokens.LEAD, trail: Tok.Motion.DEFAULT))
                .a11yHidden()
        )
        .child(segs)
}

private func swatches(_ p: SettingsPaint, current: Int, dark: Bool) -> El<SettingsState> {
    let d: Float = 18
    let gap: Float = 12
    let ringW: Float = 2
    let ring = d + 2 * (ringW + 2)

    var r: El<SettingsState> = row()
        .key("swatches")
        .role(.radiogroup)
        .label("Accent colour")
        .gap(gap)
        .animate(Tok.Motion.SNAPPY)
        .child(
            el()
                .key("ring")
                .size(ring, ring)
                .absolute(
                    x: Float(current) * (d + gap) - (ring - d) / 2.0,
                    y: -(ring - d) / 2.0
                )
                .rounded(ring / 2.0)
                .border(ringW, p.accent)
                .animateLayout(
                    LayoutAnim.lead(
                        lead: Spring(duration: 0.22, bounce: 0.0),
                        trail: Spring(duration: 0.28, bounce: 0.0)
                    )
                )
                .a11yHidden()
        )

    for i in 0..<6 {
        let name = accentNames[i]
        r = r.child(
            El<SettingsState>()
                .key(name)
                .role(.radio)
                .label(name)
                .checked(i == current)
                .selected(i == current ? "true" : "false")
                .focusable(true)
                .size(d, d)
                .rounded(d / 2.0)
                .bg(Tok.accent(i, dark: dark))
                .border(p.hair, Color.black.alpha(dark ? 0.0 : 0.08))
                .onClick { state in
                    state.accent = i
                }
        )
    }
    return r
}

private func speedControl(_ p: SettingsPaint, dark: Bool, v: Float) -> El<SettingsState> {
    var k = Kit.neutral(dark: dark)
    k.c.bgAccent = p.accent
    k.c.borderFocus = p.accent
    let formatted = String(format: "%.2f×", speedOf(v))
    return row()
        .key("speed-control")
        .gap(Tok.Space.S3)
        .centerY()
        .child(
            Slider<SettingsState>("slider", value: v)
                .range(0.0...1.0)
                .label("Animation speed")
                .hideLabel()
                .valueText(formatted)
                .width(180.0)
                .onChange { state, next, _ in
                    state.speed = next
                }
                .build(k)
        )
        .child(
            text(formatted)
                .key("value")
                .w(40)
                .font(Tok.Typography.monoCaption)
                .color(p.t.textSecondary)
                .textAlign(.trailing)
                .a11yHidden()
        )
}

private func accentTitle(_ name: String) -> String {
    guard let first = name.first else { return "" }
    return first.uppercased() + name.dropFirst()
}

public func nativeMenuItems() -> [NativeMenuItem<SettingsState>] {
    let appearanceItems: [NativeMenuItem<SettingsState>] = appearances.map { appearance, name in
        NativeMenuItem<SettingsState>.withAction(
            id: "appearance-\(name.lowercased())",
            title: name,
            location: .named("View")
        ) { state, tx in
            applyColorScheme(&state, appearance, &tx)
        }
    }

    let accentItems: [NativeMenuItem<SettingsState>] = accentNames.enumerated().map { index, name in
        NativeMenuItem<SettingsState>.withAction(
            id: "accent-\(name)",
            title: accentTitle(name),
            location: .named("View")
        ) { state, _ in
            state.accent = index
        }
    }

    let speedPresets: [(String, String, Float)] = [
        ("speed-slow", "0.5× (Slow)", 0.0),
        ("speed-normal", "1.0× (Normal)", 0.5),
        ("speed-fast", "2.0× (Fast)", 1.0),
    ]
    let speedItems: [NativeMenuItem<SettingsState>] = speedPresets.map { id, title, value in
        NativeMenuItem<SettingsState>.withAction(
            id: id,
            title: title,
            location: .named("View")
        ) { state, _ in
            state.speed = value
        }
    }

    var appearanceChildren = appearanceItems
    appearanceChildren.append(.separator(location: .named("View")))
    appearanceChildren.append(
        NativeMenuItem<SettingsState>.submenu(
            id: "accent-submenu",
            title: "Accent Colour",
            location: .named("View"),
            items: accentItems
        )
    )

    return [
        NativeMenuItem<SettingsState>.about(title: "About Settings", id: "about") { state, _ in
            state.quitConfirm = false
            state.aboutOpen = true
        },
        NativeMenuItem<SettingsState>(
            id: "close-settings",
            title: "Close Settings…",
            location: .app,
            keyEquivalent: "cmd+q"
        ) { state, tx in
            if state.quitConfirm {
                tx.quit()
            } else {
                state.aboutOpen = false
                state.quitConfirm = true
            }
        },
        NativeMenuItem<SettingsState>.submenu(
            id: "appearance-submenu",
            title: "Appearance",
            location: .named("View"),
            items: appearanceChildren
        ),
        NativeMenuItem<SettingsState>.submenu(
            id: "speed-submenu",
            title: "Animation Speed",
            location: .named("View"),
            items: speedItems
        ),
    ]
}

private func backdropRow(
    _ p: SettingsPaint,
    requested: WindowBackdrop,
    active: WindowBackdrop,
    blurSupported: Bool
) -> El<SettingsState> {
    let status: String
    if isBackdropActive(active) {
        status = "Active: \(backdropName(active))"
    } else if blurSupported {
        status = "Blur supported"
    } else {
        status = "Inactive"
    }
    let w: Float = 314.0
    let h: Float = 28.0
    let pad: Float = 2.0
    let seg = (w - 2.0 * pad) / Float(backdrops.count)
    let idx = backdrops.firstIndex(where: { $0.0 == requested }) ?? 0

    var segs: El<SettingsState> = row().key("backdrop-segments")
    for (i, (b, name)) in backdrops.enumerated() {
        let selected = i == idx
        segs = segs.child(
            El<SettingsState>()
                .key("backdrop-\(name)")
                .role(.tab)
                .label("Backdrop \(name)")
                .checked(selected)
                .selected(selected ? "true" : "false")
                .focusable(true)
                .size(seg, h - 2.0 * pad)
                .center()
                .rounded(Tok.Radius.sm)
                .hover(selected ? .transparent : p.t.hover)
                .onClick { state, tx in
                    state.backdrop = b
                    tx.setWindowBackdrop(b)
                }
                .child(
                    text(name)
                        .key("label")
                        .font(Tok.Typography.label)
                        .color(selected ? p.t.text : p.t.textSecondary)
                        .a11yHidden()
                )
        )
    }

    let switcher: El<SettingsState> = el()
        .key("backdrop-segmented")
        .role(.group)
        .size(w, h)
        .p(pad)
        .rounded(Tok.Radius.md)
        .bg(p.t.controlTrack)
        .animate(Tok.Motion.SNAPPY)
        .child(
            el()
                .key("indicator")
                .size(seg, h - 2.0 * pad)
                .absolute(x: pad + Float(idx) * seg, y: pad)
                .rounded(Tok.Radius.sm)
                .bg(p.t.indicator)
                .shadow(Shadow(x: 0, y: 1, blur: 3, color: p.t.shadow))
                .shadow(Shadow(x: 0, y: 0, blur: 0.5, color: p.t.edge))
                .animateLayout(LayoutAnim.lead(lead: MotionTokens.LEAD, trail: Tok.Motion.DEFAULT))
                .a11yHidden()
        )
        .child(segs)

    let badge: El<SettingsState> = el()
        .key("backdrop-status")
        .role(.status)
        .label("Window backdrop: \(status)")
        .h(22.0)
        .px(Tok.Space.S2)
        .center()
        .rounded(Tok.Radius.sm)
        .bg(isBackdropActive(active) ? p.accent.alpha(0.16) : p.t.controlTrack)
        .child(
            text(status)
                .key("label")
                .font(Tok.Typography.label)
                .color(isBackdropActive(active) ? p.accent : p.t.textSecondary)
                .a11yHidden()
        )

    return settingRow(
        p,
        key: "backdrop-row",
        label: "Backdrop",
        onPress: nil,
        control: row()
            .key("backdrop-controls")
            .centerY()
            .gap(Tok.Space.S2)
            .child(badge)
            .child(switcher)
    )
}

public func parseBackdropValue(_ raw: String) -> WindowBackdrop? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "none": return WindowBackdrop.none
    case "blur": return WindowBackdrop.blur
    case "mica": return WindowBackdrop.mica
    case "mica-alt", "mica_alt", "micaalt": return WindowBackdrop.micaAlt
    case "acrylic": return WindowBackdrop.acrylic
    default: return nil
    }
}

public func parseBackdropArg(_ args: [String]) -> WindowBackdrop? {
    var out: WindowBackdrop? = nil
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg.hasPrefix("--backdrop=") {
            let val = String(arg.dropFirst("--backdrop=".count))
            if let b = parseBackdropValue(val) {
                out = b
            }
        } else if arg == "--backdrop", i + 1 < args.count, let b = parseBackdropValue(args[i + 1]) {
            out = b
            i += 1
        }
        i += 1
    }
    return out
}

public func parseResizeSyncArg(_ args: [String]) -> ResizeSync {
    func parseVal(_ raw: String) -> ResizeSync? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on": return .on
        case "0", "false", "no", "off": return .off
        case "auto": return .auto
        default: return nil
        }
    }
    var out: ResizeSync = .auto
    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg.hasPrefix("--resize-sync=") {
            let val = String(arg.dropFirst("--resize-sync=".count))
            if let mode = parseVal(val) {
                out = mode
            }
        } else if arg == "--resize-sync" {
            if i + 1 < args.count, let next = parseVal(args[i + 1]) {
                out = next
                i += 1
            } else {
                out = .on
            }
        }
        i += 1
    }
    return out
}

public func parseMacColorSpace(_ value: String?) -> MacColorSpace {
    if let value, value.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("unmanaged") == .orderedSame {
        return .unmanaged
    }
    return .srgb
}

@main
public enum RuneSettingsApp {
    public static func makeSpec() -> AppSpec<SettingsState> {
        makeApp(arguments: [], environment: [:]).intoSpec()
    }

    public static func makeApp(
        arguments: [String] = ToolingProcessArgs.extraArgs(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> App<SettingsState> {
        let colorSpace = parseMacColorSpace(environment["SETTINGS_MAC_COLOR_SPACE"])
        let cliBackdrop = parseBackdropArg(arguments)
        let cliResizeSync = parseResizeSyncArg(arguments)

        var base = App<SettingsState>(
            title: "Settings",
            size: Vec2(620, 640),
            state: SettingsState(),
            view: settingsView
        )
        .scene("default") { _, _ in }
        .scene("light") { s, _ in s.appearance = .light }
        .scene("dark") { s, _ in s.appearance = .dark }
        .scene("backdrop") { s, _ in
            s.backdropEnabled = true
            s.backdrop = .mica
        }
        .scene("reduced-motion") { s, _ in s.reduceMotion = true }
        .scene("toggles-off") { s, _ in
            s.launchAtLogin = false
            s.menuBar = false
            s.sounds = false
        }
        .scene("accent-pink") { s, _ in s.accent = 2 }
        .scene("slow") { s, _ in s.speed = 0.0 }
        .scene("fonts") { s, _ in
            _ = s.monoPicker.step(.toggle(current: defaultFontID))
        }
        .scene("about") { s, _ in s.aboutOpen = true }
        .scene("quit-confirm") { s, _ in s.quitConfirm = true }
        .colorScheme(.system)
        .resizeSync(cliResizeSync)
        .macosWindow(MacWindowOptions(colorSpace: colorSpace))

        if let backdrop = cliBackdrop {
            var winOpts = WindowOptions()
            winOpts.transparent = true
            base = base
                .windowOptions(winOpts)
                .windowBackdrop(backdrop)
        }

        RuneAppIdentity.setAppId("dev.rune.settings")
        let app = nativeMenuItems().reduce(base) { partial, item in
            partial.menuItem(item)
        }
        let handle = app.handle()
        let readyHandle = handle
        return app.initState {
            SettingsState(
                backdropEnabled: cliBackdrop != nil,
                backdrop: cliBackdrop ?? .none,
                appHandle: handle
            )
        }
        .onReady { _ in
            RuneTask.spawn(name: "settings login item status") {
                let status = loginItemStatus()
                readyHandle.update { s, tx in
                    guard s.loginItemSeq == 0 else { return }
                    s.loginItemStatus = status
                    if status.isSupported {
                        s.launchAtLogin = status.isEnabled
                    }
                    tx.instant()
                }
            }
        }
    }

    @MainActor
    public static func main() throws {
        try makeApp().run()
    }
}
