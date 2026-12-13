import Foundation
import OpenCodeTheme
import Rune
import RuneDemoRendering
import RuneFX
import RuneKit
import RuneLight
import RuneMotion

/// Port of `examples/cursed-settings`: a believable OpenCode-styled settings window
/// where every control does exactly what its label says (Firewall builds a wall of fire,
/// Electric Fence electrifies the perimeter, Dark turns the lights off, Spotlight casts
/// a beam from Search, Hot reload heats up and emits embers, Flush cache drains the list).
enum CursedPage: Int, CaseIterable, CustomStringConvertible {
    case general = 0
    case appearance = 1
    case network = 2
    case security = 3
    case accessibility = 4
    case developer = 5

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .network: return "Network"
        case .security: return "Security"
        case .accessibility: return "Accessibility"
        case .developer: return "Developer"
        }
    }

    var id: String { title.lowercased() }
    var description: String { title }

    var icon: SVGIcon {
        switch self {
        case .general: return OpenCodeIcons.settingsGear
        case .appearance: return CursedIcons.sun
        case .network: return OpenCodeIcons.globe
        case .security: return CursedIcons.shield
        case .accessibility: return CursedIcons.personCircle
        case .developer: return OpenCodeIcons.console
        }
    }
}

enum AppearancePick: Int, CaseIterable, CustomStringConvertible {
    case light = 0
    case dark = 1
    case auto = 2

    var description: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .auto: return "Auto"
        }
    }
}

enum HapticsPick: Int, CaseIterable, CustomStringConvertible {
    case off = 0
    case light = 1
    case strong = 2

    var description: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .strong: return "Strong"
        }
    }
}

struct Prefs {
    var launchAtLogin: Bool = true
    var fastStartup: Bool = false
    var spotlight: Bool = false
    var autoUpdate: Bool = true
    var appearance: AppearancePick = .auto
    var brightness: Float = 1.0
    var firewall: Bool = false
    var stealth: Bool = false
    var staticIP: Bool = false
    var fence: Bool = false
    var lockOnSleep: Bool = true
    var contrast: Bool = false
    var reduceTransparency: Bool = false
    var reduceMotion: Bool = false
    var haptics: HapticsPick = .light
    var hotReload: Bool = false
    var flushed: Bool = false
}

struct CursedState {
    var page: CursedPage = .general
    var p = Prefs()
    var search = TextEdit("")
    var ip = TextEdit("192.168.1.42")
    var taps: Int = 0
    var flushRequested: Bool = false
    var flushT0: Double? = nil
    var toastUntil: Double? = nil
    var now: Double = 0.0
    var showCursor = Rune.extraArgs().contains("--cursor")
    var cursor: Vec2?
    var langOpen: Bool = false
    var lang: String = "English"
    var textSizeOpen: Bool = false
    var textSize: String = "13 pt"
    var codeFontOpen: Bool = false
    var codeFont: String = "IBM Plex Mono"
    var brightnessBeforeDrag: Float = 1.0

    /// The view needs another commit only when the visible state changes.
    mutating func advance(to clock: Double) -> Bool {
        now = clock
        var changed = false
        if let until = toastUntil, clock >= until {
            toastUntil = nil
            changed = true
        }
        if flushRequested {
            flushRequested = false
            flushT0 = clock
            changed = true
        }
        if let t0 = flushT0 {
            let elapsed = Float(clock - t0)
            if elapsed >= flushSeconds, !p.flushed {
                p.flushed = true
                changed = true
            }
            if elapsed > flushSeconds + 0.4 {
                flushT0 = nil
                changed = true
            }
        }
        return changed
    }

    mutating func restore() {
        p = Prefs()
        flushRequested = false
        flushT0 = nil
        toastUntil = now + 4.5
        taps += 1
    }
}

private let sidebarW: Float = 232.0
private let navPitch: Float = 30.0
private let navH: Float = 28.0

func isDarkTheme(_ s: CursedState, systemDark: Bool) -> Bool {
    switch s.p.appearance {
    case .light: return false
    case .dark, .auto: return systemDark
    }
}

enum CursedMaterial: UInt32 { case flat, card, control, selection }

/// A nonzero high bit distinguishes explicit flat paint from inherited marks.
enum CursedNode: UInt32 {
    case none, nav, search
    case allowed = 10, ip
    case perimeter = 20
    case reload = 30, cache
    case toast = 0xFFFE, cursor

    func mark(_ material: CursedMaterial = .flat) -> UInt32 {
        0x8000_0000 | (material.rawValue << 16) | rawValue
    }
}

private func sectionCard(
    _ kit: Kit,
    key: String,
    nativeKey: String? = nil,
    title: String,
    trailing: El<CursedState>? = nil,
    hair: Float,
    node: CursedNode = .none,
    rows: [El<CursedState>]
) -> El<CursedState> {
    var inner: El<CursedState> = col().key("rows").wFull().mark(node.mark())
    for (i, r) in rows.enumerated() {
        inner = inner.child(r)
        if i + 1 < rows.count {
            inner = inner.child(el().key("sep\(i)").h(hair).wFull().bg(kit.c.borderBase))
        }
    }

    var head: El<CursedState> = row()
        .key("head")
        .wFull()
        .h(24)
        .itemsCenter()
        .justifyBetween()
        .child(
            text(title).key("title")
                .font(TextStyle(size: 13, weight: 530).lh(16))
                .color(kit.c.textBase)
        )
    if let trailing {
        head = head.child(trailing)
    }

    return col()
        .key(nativeKey ?? key).traceKey(key)
        .wFull()
        .gap(10)
        .child(head)
        .child(
            col()
                .key("\(nativeKey ?? key)-card").traceKey("\(key)-card")
                .wFull()
                .rounded(8)
                .bg(kit.c.layer01)
                .border(0.5, kit.c.borderMuted)
                .px(16)
                .mark(node.mark(.card))
                .child(inner)
        )
}

private func settingRow(
    _ kit: Kit,
    key: String,
    title: String,
    desc: String,
    control: El<CursedState>
) -> El<CursedState> {
    row()
        .key(key)
        .wFull()
        .py(12)
        .gap(16)
        .itemsCenter()
        .child(
            col()
                .key("copy")
                .grow(1)
                .shrink()
                .gap(1)
                .child(text(title).key("title").font(kit.ty.uiMedium).color(kit.c.textBase))
                .child(text(desc).key("desc").font(kit.ty.ui).color(kit.c.textMuted))
        )
        .child(control)
}

private func toggleRow(
    _ kit: Kit,
    key: String,
    nativeKey: String? = nil,
    title: String,
    desc: String,
    on: Bool,
    flip: @escaping (inout CursedState) -> Void
) -> El<CursedState> {
    settingRow(
        kit,
        key: nativeKey ?? key,
        title: title,
        desc: desc,
        control: Switch<CursedState>(checked: on)
            .label(title)
            .hideLabel()
            .onToggle { state in
                flip(&state)
                state.taps += 1
            }
            .build(kit, key: "\(nativeKey ?? key)-switch").traceKey("\(key)-switch")
            .mark(CursedNode.none.mark(.control))
    ).traceKey(key)
}

private func itemRow(
    _ kit: Kit,
    key: String,
    lead: El<CursedState>,
    name: String,
    trailing: El<CursedState>
) -> El<CursedState> {
    row()
        .key(key)
        .wFull()
        .h(44)
        .gap(10)
        .itemsCenter()
        .child(lead)
        .child(text(name).key("name").font(kit.ty.uiMedium).color(kit.c.textBase).grow(1))
        .child(trailing)
}

private func appTile(key: String, letter: String, color: Color) -> El<CursedState> {
    row()
        .key(key)
        .square(22)
        .rounded(5.5)
        .bg(color)
        .center()
        .child(
            text(letter).key("letter")
                .font(TextStyle(size: 11, weight: 640))
                .color(.white)
        )
}

private func pageHeader(_ kit: Kit, title: String, desc: String) -> El<CursedState> {
    col()
        .key("header")
        .gap(2)
        .child(text(title).key("title").font(TextStyle(size: 15, weight: 640).lh(22)).color(kit.c.textBase))
        .child(text(desc).key("desc").font(kit.ty.ui).color(kit.c.textMuted))
}

private func brightnessSlider(_ kit: Kit, _ v: Float) -> El<CursedState> {
    let w: Float = 168.0
    let h: Float = 20.0
    let kd: Float = 16.0
    let bar: Float = 4.0
    let travel = w - kd
    let toValue: (Float) -> Float = { x in max(0.0, min(1.0, (x - kd / 2.0) / travel)) }

    return row()
        .key("brightness-control")
        .gap(10)
        .itemsCenter()
        .child(icon(CursedIcons.sun, size: 14).traceKey("dim").color(kit.c.iconFaint))
        .child(
            el()
                .key("brightness-slider")
                .role(.slider)
                .label("Brightness")
                .size(w, h)
                .animate(Tok.Motion.SNAPPY)
                .onPointerDown { state, press, _ in
                    state.brightnessBeforeDrag = state.p.brightness
                    let knobX = kd / 2.0 + state.p.brightness * travel
                    if abs(press.local.x - knobX) > kd / 2.0 + 3.0 {
                        state.p.brightness = toValue(press.local.x)
                    }
                }
                .onDrag { state, drag, tx in
                    let knobX = kd / 2.0 + state.brightnessBeforeDrag * travel
                    let grab = abs(drag.startLocal.x - knobX) <= kd / 2.0 + 3.0
                        ? (drag.startLocal.x - knobX)
                        : 0.0
                    state.p.brightness = toValue(drag.local.x - grab)
                    tx.instant()
                }
                .onDragEnd { state, cancelled, _ in
                    if cancelled { state.p.brightness = state.brightnessBeforeDrag }
                }
                .child(
                    el()
                        .key("track")
                        .size(w, bar)
                        .absolute(x: 0, y: (h - bar) / 2.0)
                        .rounded(bar / 2.0)
                        .bg(kit.c.layer04)
                )
                .child(
                    el()
                        .key("fill")
                        .size(kd / 2.0 + v * travel, bar)
                        .absolute(x: 0, y: (h - bar) / 2.0)
                        .rounded(bar / 2.0)
                        .bg(kit.c.iconBase)
                )
                .child(
                    el()
                        .key("knob")
                        .square(kd)
                        .absolute(x: v * travel, y: (h - kd) / 2.0)
                        .rounded(kd / 2)
                        .bg(kit.c.knobOn)
                        .border(0.5, kit.c.borderStrong)
                        .shadow(Shadow(y: 1, blur: 3, color: kit.darkA(0.18)))
                        .mark(CursedNode.none.mark(.control))
                )
        )
        .child(icon(CursedIcons.sun, size: 18).traceKey("bright").color(kit.c.iconMuted))
        .child(
            text("\(Int((v * 100.0).rounded()))%")
                .key("value")
                .w(36)
                .font(kit.ty.ui.aligned(.trailing))
                .color(kit.c.textMuted)
        )
}

private func sidebarView(_ s: CursedState, _ kit: Kit) -> El<CursedState> {
    let w = sidebarW - 24.0
    let idx = CursedPage.allCases.firstIndex(of: s.page) ?? 0

    var nav: El<CursedState> = el()
        .key("nav")
        .w(w)
        .h(Float(CursedPage.allCases.count) * navPitch)
        .mark(CursedNode.nav.mark())
        .child(
            el()
                .key("nav-sel")
                .absolute(x: 0, y: Float(idx) * navPitch)
                .size(w, navH)
                .rounded(6)
                .bg(kit.c.layer03)
                .animateLayout(.lead(lead: MotionTokens.LEAD, trail: Tok.Motion.DEFAULT))
                .mark(CursedNode.nav.mark(.selection))
        )

    for (i, p) in CursedPage.allCases.enumerated() {
        let selected = (i == idx)
        let navRow: El<CursedState> = row()
            .key("nav-\(p.id)")
            .role(.tab)
            .label(p.title)
            .selected(selected ? "true" : "false")
            .absolute(x: 0, y: Float(i) * navPitch)
            .size(w, navH)
            .px(8)
            .gap(8)
            .itemsCenter()
            .rounded(6)
            .hover(selected ? .transparent : kit.c.hover)
            .onClick { state in
                state.page = p
                state.taps += 1
            }
            .child(icon(p.icon, size: 16).key("icon").color(selected ? kit.c.iconBase : kit.c.iconMuted))
            .child(text(p.title).key("label").font(kit.ty.ui).color(selected ? kit.c.textBase : kit.c.textMuted))
        nav = nav.child(navRow)
    }

    return col()
        .key("sidebar")
        .w(sidebarW)
        .hFull()
        .bg(kit.c.page)
        .px(12)
        .pt(20)
        .pb(16)
        .gap(16)
        .child(
            TextInput<CursedState>(key: "search", \CursedState.search)
                .placeholder("Search")
                .leadingIcon(OpenCodeIcons.magnifyingGlass)
                .width(w)
                .build(kit)
                .mark(CursedNode.search.mark(.control))
        )
        .child(nav)
        .child(spacer())
        .child(
            kit.button(key: "restore", "Restore Defaults", variant: .neutral) { state, _ in
                state.restore()
            }
            .mark(CursedNode.none.mark(.control))
        )
}

private func generalPage(_ s: CursedState, _ kit: Kit, hair: Float, layer: inout [El<CursedState>]) -> El<CursedState> {
    let p = s.p
    return col()
        .child(pageHeader(kit, title: "General", desc: "Startup, search and updates."))
        .child(sectionCard(kit, key: "startup", title: "Startup", hair: hair, rows: [
            toggleRow(kit, key: "login", title: "Launch at login", desc: "Open OpenCode when you log in.", on: p.launchAtLogin) {
                $0.p.launchAtLogin.toggle()
            },
            toggleRow(kit, key: "fast", title: "Lightning-fast startup", desc: "Skip the splash screen and open instantly.", on: p.fastStartup) {
                $0.p.fastStartup.toggle()
            },
        ]))
        .child(sectionCard(kit, key: "search", nativeKey: "search-sec", title: "Search", hair: hair, rows: [
            toggleRow(kit, key: "spotlight", title: "Show in Spotlight", desc: "Let Spotlight find your sessions and settings.", on: p.spotlight) {
                $0.p.spotlight.toggle()
            },
            settingRow(
                kit,
                key: "language",
                title: "Language",
                desc: "Used for menus and messages.",
                control: Select<CursedState>("lang", options: ["English", "Japanese", "German"])
                    .label("Language")
                    .current(s.lang)
                    .open(s.langOpen)
                    .width(150)
                    .onToggle { $0.langOpen.toggle() }
                    .onClose { $0.langOpen = false }
                    .onChoose { st, v, _ in
                        st.lang = v
                        st.langOpen = false
                    }
                    .build(kit: kit, layer: &layer)
            ),
        ]))
        .child(sectionCard(kit, key: "updates", title: "Updates", hair: hair, rows: [
            toggleRow(kit, key: "updates", nativeKey: "updates-row", title: "Automatic updates", desc: "Download and install updates in the background.", on: p.autoUpdate) {
                $0.p.autoUpdate.toggle()
            },
        ]))
}

private func appearancePage(_ s: CursedState, _ kit: Kit, hair: Float, layer: inout [El<CursedState>]) -> El<CursedState> {
    let p = s.p
    return col()
        .child(pageHeader(kit, title: "Appearance", desc: "How OpenCode looks."))
        .child(sectionCard(kit, key: "theme", title: "Theme", hair: hair, rows: [
            settingRow(
                kit,
                key: "mode",
                title: "Appearance",
                desc: "Match the system, or pick one.",
                control: SegmentedControl<CursedState>(
                    labels: AppearancePick.allCases.map(\.description), selected: p.appearance.rawValue
                )
                .width(204)
                .onPick { state, index, _ in
                    guard let value = AppearancePick(rawValue: index) else { return }
                    state.p.appearance = value
                    state.taps += 1
                }
                .build(kit, key: "mode-control")
                .mark(CursedNode.none.mark(.control))
            ),
            settingRow(kit, key: "brightness", title: "Brightness", desc: "How bright the window is.", control: brightnessSlider(kit, p.brightness)),
        ]))
        .child(sectionCard(kit, key: "text", title: "Text", hair: hair, rows: [
            settingRow(
                kit,
                key: "size",
                title: "Text size",
                desc: "Used across the app.",
                control: Select<CursedState>("size-sel", options: ["12 pt", "13 pt", "14 pt"])
                    .label("Text size")
                    .current(s.textSize)
                    .open(s.textSizeOpen)
                    .width(130)
                    .onToggle { $0.textSizeOpen.toggle() }
                    .onClose { $0.textSizeOpen = false }
                    .onChoose { st, v, _ in
                        st.textSize = v
                        st.textSizeOpen = false
                    }
                    .build(kit: kit, layer: &layer).traceKey("size-trigger")
            ),
            settingRow(
                kit,
                key: "font",
                title: "Code font",
                desc: "Used in diffs and the terminal.",
                control: Select<CursedState>("font-sel", options: ["IBM Plex Mono", "SF Mono", "JetBrains Mono"])
                    .label("Code font")
                    .current(s.codeFont)
                    .open(s.codeFontOpen)
                    .width(168)
                    .onToggle { $0.codeFontOpen.toggle() }
                    .onClose { $0.codeFontOpen = false }
                    .onChoose { st, v, _ in
                        st.codeFont = v
                        st.codeFontOpen = false
                    }
                    .build(kit: kit, layer: &layer).traceKey("font-trigger")
            ),
        ]))
}

private func networkPage(_ s: CursedState, _ kit: Kit, hair: Float) -> El<CursedState> {
    let p = s.p
    func allow(_ key: String, _ letter: String, _ hex: String, _ name: String) -> El<CursedState> {
        itemRow(
            kit,
            key: key,
            lead: appTile(key: "\(key)-tile", letter: letter, color: Color.hex(hex)!).traceKey("tile"),
            name: name,
            trailing: text("Allow incoming connections").traceKey("state").font(kit.ty.ui).color(kit.c.textMuted)
        )
    }

    let allowedSection = sectionCard(kit, key: "allowed", title: "Allowed apps", hair: hair, node: .allowed, rows: [
        allow("opencode", "O", "#1d1d1f", "OpenCode"),
        allow("rune", "R", "#6d4aff", "Rune"),
        allow("display", "S", "#2f80ed", "Studio Display Updater"),
    ])

    return col()
        .child(pageHeader(kit, title: "Network", desc: "Firewall and addresses."))
        .child(sectionCard(kit, key: "firewall", title: "Firewall", hair: hair, rows: [
            toggleRow(kit, key: "firewall", title: "Firewall", desc: "Block incoming connections from unknown apps.", on: p.firewall) {
                $0.p.firewall.toggle()
            },
        ]))
        .child(allowedSection)
        .child(sectionCard(kit, key: "address", title: "Address", hair: hair, rows: [
            toggleRow(kit, key: "static", title: "Static IP", desc: "Use a fixed address instead of DHCP.", on: p.staticIP) {
                $0.p.staticIP.toggle()
            },
            settingRow(
                kit,
                key: "ip",
                title: "IP address",
                desc: "This Mac's address on the local network.",
                control: TextInput<CursedState>(key: "ip-field", \CursedState.ip)
                    .label("IP address")
                    .placeholder("192.168.1.42")
                    .width(168)
                    .disabled(!p.staticIP)
                    .build(kit)
                    .mark(CursedNode.ip.mark(.control))
            ),
        ]))
}

private func securityPage(_ s: CursedState, _ kit: Kit, hair: Float) -> El<CursedState> {
    let p = s.p
    func door(_ key: String, _ name: String, _ status: String) -> El<CursedState> {
        itemRow(
            kit,
            key: key,
            lead: el().traceKey("dot").square(8).rounded(4).bg(kit.c.success.icon).mx(7),
            name: name,
            trailing: Badge(status).variant(.subtle).build(kit)
        )
    }

    let perimeterSection = sectionCard(kit, key: "perimeter", title: "Perimeter", hair: hair, node: .perimeter, rows: [
        door("front", "Front door", "Locked"),
        door("back", "Back door", "Locked"),
        door("ssh", "Port 22", "Closed"),
        door("server", "Port 4096", "OpenCode only"),
    ])

    return col()
        .child(pageHeader(kit, title: "Security", desc: "Locks, passwords and the perimeter."))
        .child(sectionCard(kit, key: "protection", title: "Protection", hair: hair, rows: [
            toggleRow(kit, key: "fence", title: "Electric fence", desc: "Protect the perimeter of your network.", on: p.fence) {
                $0.p.fence.toggle()
            },
            toggleRow(kit, key: "sleep", title: "Require password after sleep", desc: "Ask for your password when the display wakes.", on: p.lockOnSleep) {
                $0.p.lockOnSleep.toggle()
            },
        ]))
        .child(perimeterSection)
}

private func accessibilityPage(_ s: CursedState, _ kit: Kit, hair: Float) -> El<CursedState> {
    let p = s.p
    return col()
        .child(pageHeader(kit, title: "Accessibility", desc: "Display, motion and feedback."))
        .child(sectionCard(kit, key: "display", title: "Display", hair: hair, rows: [
            toggleRow(kit, key: "contrast", title: "Increase contrast", desc: "Make edges and text stand out more.", on: p.contrast) {
                $0.p.contrast.toggle()
            },
            toggleRow(kit, key: "transparency", title: "Reduce transparency", desc: "Make glass surfaces solid.", on: p.reduceTransparency) {
                $0.p.reduceTransparency.toggle()
            },
        ]))
        .child(sectionCard(kit, key: "motion", title: "Motion", hair: hair, rows: [
            toggleRow(kit, key: "reduce", title: "Reduce motion", desc: "Calmer, shorter animations.", on: p.reduceMotion) {
                $0.p.reduceMotion.toggle()
            },
        ]))
        .child(sectionCard(kit, key: "feedback", title: "Feedback", hair: hair, rows: [
            settingRow(
                kit,
                key: "haptics",
                title: "Haptic feedback",
                desc: "How strongly clicks are felt.",
                control: SegmentedControl<CursedState>(
                    labels: HapticsPick.allCases.map(\.description), selected: p.haptics.rawValue
                )
                .width(204)
                .onPick { state, index, _ in
                    guard let value = HapticsPick(rawValue: index) else { return }
                    state.p.haptics = value
                    state.taps += 1
                }
                .build(kit, key: "haptics-control")
                .mark(CursedNode.none.mark(.control))
            ),
        ]))
}

private func developerPage(_ s: CursedState, _ kit: Kit, hair: Float) -> El<CursedState> {
    let p = s.p
    var reloadBtn: El<CursedState> = kit.button(key: "reload-btn", "Reload now") { state, _ in
        state.taps += 1
    }
    .mark(CursedNode.reload.mark(.control))
    .animate(Spring(duration: p.hotReload ? 1.6 : 2, bounce: 0))
    if p.hotReload {
        reloadBtn = reloadBtn.bg(Color.hex("#d8401a")!)
    }

    func sizeRow(_ key: String, _ name: String, _ v: String) -> El<CursedState> {
        itemRow(
            kit,
            key: key,
            lead: icon(OpenCodeIcons.folder, size: 16).traceKey("icon").color(kit.c.iconMuted).mx(3),
            name: name,
            trailing: text(v).traceKey("size").font(kit.ty.ui).color(kit.c.textMuted)
        )
    }

    let cacheRows: [El<CursedState>] = p.flushed
        ? [row().key("empty").wFull().h(44).itemsCenter().child(text("Nothing cached.").traceKey("label").font(kit.ty.ui).color(kit.c.textMuted))]
        : [
            sizeRow("shaders", "Shader cache", "1.2 GB"),
            sizeRow("thumbs", "Thumbnails", "640 MB"),
            sizeRow("snapshots", "Session snapshots", "512 MB"),
        ]

    let flushBtn = Button<CursedState>("Flush cache")
        .controlSize(.regular)
        .disabled(p.flushed || s.flushT0 != nil)
        .onPress { state in
            state.flushRequested = true
            state.taps += 1
        }
        .build(kit).key("flush-btn")
        .mark(CursedNode.none.mark(.control))

    let reloadingCard = sectionCard(kit, key: "reloading", title: "Reloading", hair: hair, rows: [
        toggleRow(kit, key: "hot", title: "Hot reload", desc: "Reload the app when files change.", on: p.hotReload) {
            $0.p.hotReload.toggle()
        },
        settingRow(kit, key: "reload", title: "Reload renderer", desc: "Rebuild shaders and reload the window.", control: reloadBtn),
    ])

    return col()
        .child(pageHeader(kit, title: "Developer", desc: "Builds, reloads and caches."))
        .child(reloadingCard)
        .child(sectionCard(
            kit,
            key: "cache",
            title: p.flushed ? "Cache · Zero KB" : "Cache · 2.4 GB",
            trailing: flushBtn,
            hair: hair,
            node: .cache,
            rows: cacheRows
        ))
}

func cursedView(_ s: CursedState, _ cx: inout Cx<CursedState>) -> El<CursedState> {
    let hair: Float = 1 / max(cx.pixelScale, 0.001)
    cx.reducedMotion(s.p.reduceMotion)
    let dark = isDarkTheme(s, systemDark: cx.systemDark)
    let kit = OpenCodeTheme.kit(dark: dark)

    var layer: [El<CursedState>] = []
    let pageEl: El<CursedState>
    switch s.page {
    case .general: pageEl = generalPage(s, kit, hair: hair, layer: &layer)
    case .appearance: pageEl = appearancePage(s, kit, hair: hair, layer: &layer)
    case .network: pageEl = networkPage(s, kit, hair: hair)
    case .security: pageEl = securityPage(s, kit, hair: hair)
    case .accessibility: pageEl = accessibilityPage(s, kit, hair: hair)
    case .developer: pageEl = developerPage(s, kit, hair: hair)
    }

    let content = col()
        .key("content")
        .grow(1)
        .hFull()
        .bg(kit.c.bgBase)
        .child(
            pageEl
                .key("page-\(s.page.id)")
                .wFull()
                .px(40)
                .pt(32)
                .gap(24)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                .opacityMotion(Spring(duration: 0.18, bounce: 0))
        )

    let window: El<CursedState> = row()
        .key("window")
        .bg(kit.c.bgBase)
        .child(sidebarView(s, kit))
        .child(el().key("sidebar-edge").w(hair).hFull().bg(kit.c.borderBase))
        .child(content)

    if s.toastUntil != nil {
        let toast = Toast<CursedState>("restored", "Defaults restored")
            .description("The fire department has been notified.")
            .icon(OpenCodeIcons.circleCheck)
            .build(kit)
        layer.append(ToastRegion<CursedState>().toast(toast).build(kit).mark(CursedNode.toast.mark()))
    }
    if s.showCursor, let p = s.cursor {
        let arrow: [[Float]] = [[0, 0], [0, 16.5], [4.1, 12.7], [6.9, 19.2], [9.4, 18.1], [6.7, 11.8], [12.2, 11.8]]
        let pointer = Shape().fill(arrow, color: .black).stroke(arrow + [[0, 0]], width: 1.3, color: .white)
        layer.append(canvas(pointer).key("demo-pointer").size(14, 21)
            .absolute(x: p.x, y: p.y).mark(CursedNode.cursor.mark()))
    }
    return RuneKit.root(window, layer)
}

@main
enum RuneCursedSettingsApp {
    static func makeApp() -> App<CursedState> {
        App<CursedState>(
            title: "Settings",
            size: Vec2(960, 660),
            minSize: Vec2(860, 600),
            state: CursedState(),
            view: cursedView
        )
        .fonts(OpenCodeTheme.fonts)
        .families([OpenCodeTheme.families.sans, OpenCodeTheme.families.mono])
        .compositor(CursedCompositor())
        .poll { s, clock, _ in s.advance(to: clock) }
        .scene("default") { _, _ in }
        .scene("general") { s, _ in s.page = .general }
        .scene("appearance") { s, _ in s.page = .appearance }
        .scene("network") { s, _ in s.page = .network }
        .scene("security") { s, _ in s.page = .security }
        .scene("accessibility") { s, _ in s.page = .accessibility }
        .scene("developer") { s, _ in s.page = .developer }
        .scene("fire") { s, _ in
            s.page = .network
            s.p.firewall = true
            s.p.staticIP = true
        }
        .scene("fence") { s, _ in
            s.page = .security
            s.p.fence = true
        }
        .scene("dark") { s, _ in
            s.page = .appearance
            s.p.appearance = .dark
        }
        .scene("spotlight") { s, _ in
            s.p.spotlight = true
        }
        .scene("contrast") { s, _ in
            s.page = .accessibility
            s.p.contrast = true
        }
        .scene("frosted") { s, _ in
            s.page = .accessibility
            s.p.reduceTransparency = true
        }
        .scene("hot") { s, _ in
            s.page = .developer
            s.p.hotReload = true
        }
        .scene("flushed") { s, _ in
            s.page = .developer
            s.p.flushed = true
        }
        .scene("reduced-fire") { s, _ in
            s.page = .network
            s.p.firewall = true
            s.p.reduceMotion = true
        }
    }

    static func main() throws {
        try makeApp().runDemo()
    }
}
