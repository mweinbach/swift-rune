import Foundation
import Rune
#if os(macOS)
import AppKit
#endif

/// Port of `examples/background`: stays alive with no open window (`keepRunning` + `windowless`),
/// drives recording-HUD and clickable-capsule overlays with `onAvailability`, optional `--tray`
/// (`SystemTray` with macOS template icon + live menu/title/tooltip/icon/rect updates),
/// `--maximized`, `--full-screen`, `--release-gpu`, and `onDisplayClose`.
public struct BackgroundState: Sendable {
    public var ticks: UInt64 = 0
    public var closes: UInt32 = 0
    public var note: TextEdit = TextEdit("Type here, close, reopen")
    public var hudSeconds: UInt64 = 0
    public var hudTranscribing: Bool = false
    public var capsulePresses: UInt32 = 0
    public var hud: OverlayHandle<BackgroundState>? = nil
    public var hudAvailability: OverlayAvailability = .pending
    public var hudFailure: String? = nil

    public init() {}
}

private func bgButton(
    key: String,
    label: String,
    t: ThemeTokens,
    action: @escaping (inout BackgroundState, inout Tx) -> Void
) -> El<BackgroundState> {
    row()
        .key(key)
        .role(.button)
        .label(label)
        .h(28)
        .px(Tok.Space.md)
        .center()
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .hover(t.hover)
        .border(1, t.cardBorder)
        .onClick(action)
        .child(text(label).font(Tok.Typography.label).color(t.text))
}

public func backgroundView(_ s: BackgroundState, _ cx: inout Cx<BackgroundState>) -> El<BackgroundState> {
    let t = Tok.theme(dark: cx.systemDark)
    let availability = s.hudAvailability.rawValue.capitalized
    let hudAvailText: String = if let reason = s.hudFailure {
        "HUD overlay: \(availability) (\(reason))"
    } else {
        "HUD overlay: \(availability)"
    }

    return col()
        .key("window")
        .bg(t.bg)
        .px(Tok.Space.xl)
        .py(Tok.Space.xl)
        .gap(Tok.Space.md)
        .child(text("Background app").key("title").font(Tok.Typography.title).color(t.text))
        .child(
            text("\(s.ticks) ticks from a background thread, window closed \(s.closes) times")
                .key("ticks")
                .font(Tok.Typography.body)
                .color(t.textSecondary)
        )
        .child(
            text(hudAvailText)
                .key("hud-availability")
                .font(Tok.Typography.body)
                .color(t.textSecondary)
        )
        .child(
            el()
                .key("note-field")
                .wFull()
                .h(32)
                .px(Tok.Space.sm)
                .rounded(Tok.Radius.md)
                .bg(t.card)
                .border(1, t.cardBorder)
                .itemsCenter()
                .child(
                    textInput(key: "note", \.note)
                        .label("Note")
                        .font(Tok.Typography.body)
                        .color(t.text)
                )
        )
        .child(
            row()
                .key("actions")
                .gap(Tok.Space.sm)
                .child(bgButton(key: "hud-show", label: "Show HUD", t: t) { state, _ in
                    state.hud?.show()
                })
                .child(bgButton(key: "hud-hide", label: "Hide HUD", t: t) { state, _ in
                    state.hud?.hide()
                })
                .child(bgButton(key: "close", label: "Close window", t: t) { _, tx in
                    tx.closeWindow()
                })
                .child(bgButton(key: "quit", label: "Quit", t: t) { _, tx in
                    tx.requestQuit()
                })
        )
}

public func backgroundHudView(_ s: BackgroundState, _ cx: inout Cx<BackgroundState>) -> El<BackgroundState> {
    let label = s.hudTranscribing
        ? "Transcribing"
        : String(format: "Recording %d:%02d", s.hudSeconds / 60, s.hudSeconds % 60)
    let dotColor = s.hudSeconds.isMultiple(of: 2)
        ? oklch(0.65, 0.2, 25.0)
        : oklch(0.45, 0.12, 25.0)

    let pill: El<BackgroundState> = row()
        .key("pill")
        .h(36)
        .px(Tok.Space.md)
        .gap(Tok.Space.sm)
        .center()
        .rounded(18)
        .bg(oklch(0.20, 0.0, 0.0))
        .border(1, oklch(0.30, 0.0, 0.0))
        .child(el().key("dot").size(8, 8).rounded(4).bg(dotColor))
        .child(text(label).key("label").font(Tok.Typography.label).color(oklch(0.93, 0.0, 0.0)))

    return row()
        .key("hud")
        .wFull()
        .hFull()
        .center()
        .child(pill)
}

public func backgroundCapsuleView(_ s: BackgroundState, _ cx: inout Cx<BackgroundState>) -> El<BackgroundState> {
    let t = Tok.theme(dark: true)
    return row()
        .key("capsule")
        .wFull()
        .hFull()
        .px(Tok.Space.sm)
        .gap(Tok.Space.sm)
        .center()
        .rounded(24)
        .bg(t.card)
        .border(1, t.cardBorder)
        .child(
            text("Pressed \(s.capsulePresses) times")
                .key("presses")
                .font(Tok.Typography.label)
                .color(t.text)
        )
        .child(
            row()
                .key("press")
                .role(.button)
                .label("Press")
                .h(28)
                .px(Tok.Space.md)
                .center()
                .rounded(Tok.Radius.md)
                .bg(t.controlOff)
                .hover(t.hover)
                .onClick { state, _ in
                    state.capsulePresses += 1
                    RuneStandardIO.error("background: capsule pressed \(state.capsulePresses)\n")
                }
                .child(text("Press").font(Tok.Typography.label).color(t.text))
        )
}

public func onBackgroundKey(_ s: inout BackgroundState, _ ev: KeyEvent, _ tx: inout Tx) -> Bool {
    switch ev.key {
    case .command("w"):
        tx.closeWindow()
        return true
    case .command("q"):
        tx.requestQuit()
        return true
    default:
        return false
    }
}

/// A 44x44 (2x for 22 pt) ring-and-dot glyph. Normal mode uses a macOS template image so macOS
/// tints it for light and dark menu bars; alert mode uses a coloured non-template glyph.
public func backgroundTrayIcon(alert: Bool) -> TrayIcon {
    let size: UInt32 = 44
    let center = Float(size - 1) * 0.5
    let rgb: (UInt8, UInt8, UInt8) = alert ? (235, 87, 68) : (240, 240, 240)
    var pixels = [UInt8](repeating: 0, count: Int(size * size * 4))
    for y in 0..<size {
        for x in 0..<size {
            let dx = Float(x) - center
            let dy = Float(y) - center
            let dist = sqrtf(dx * dx + dy * dy)
            let ring = min(max(1.5 - abs(dist - 12.5), 0.0), 1.0)
            let dot = min(max(4.5 - dist, 0.0), 1.0)
            let alpha = UInt8((max(ring, dot) * 255.0).rounded())
            let idx = Int((y * size + x) * 4)
            pixels[idx] = rgb.0
            pixels[idx + 1] = rgb.1
            pixels[idx + 2] = rgb.2
            pixels[idx + 3] = alpha
        }
    }
    return TrayIcon(width: size, height: size, rgba: Data(pixels)).template(!alert)
}

public func backgroundTrayMenu(hudVisible: Bool, alert: Bool) -> [TrayItem] {
    [
        .action(id: "open", label: "Open Window"),
        .check(id: "hud", label: "Show HUD", checked: hudVisible),
        .check(id: "alert", label: "Alert icon", checked: alert),
        .separator,
        .action(id: "quit", label: "Quit"),
    ]
}

private final class OverlayBox: @unchecked Sendable {
    let lock = NSLock()
    var handle: OverlayHandle<BackgroundState>?
}

private final class TrayBox: @unchecked Sendable {
    let lock = NSLock()
    var tray: SystemTray?
    var hudVisible: Bool = false
    var alertOn: Bool = false
}

@main
public enum RuneBackgroundApp {
    public static func makeApp(arguments: [String] = Array(CommandLine.arguments.dropFirst())) -> App<BackgroundState> {
        let hudBox = OverlayBox()
        let capsuleBox = OverlayBox()
        let trayBox = TrayBox()
        let isHeadless = ToolingArgs.parse(arguments).isHeadlessRequested || arguments.contains("--headless")
        let ignoredFlags: Set<String> = [
            "--open", "--accessory", "--release-gpu", "--hud-large",
            "--maximized", "--full-screen", "--tray",
        ]
        let customArgs = arguments.filter { !ignoredFlags.contains($0) }

        var app = App<BackgroundState>(
            title: "Background",
            size: Vec2(480, 420),
            state: BackgroundState(),
            view: backgroundView
        )
        .args(RunOptions(arguments: customArgs))
        .keepRunning(true)
        .onKey(onBackgroundKey)
        .onClose { state, _ in
            state.closes += 1
            RuneStandardIO.error("background: window closed; still running\n")
            return true
        }
        .onWindow { window in
            let native = try? window.withRawHandle { handle in
                switch handle {
                case .appKit: "AppKit"
                case .win32: "Win32"
                case .xlib: "Xlib"
                case .wayland: "Wayland"
                }
            }
            let display = try? window.withRawDisplayHandle { handle in
                switch handle {
                case .appKit: "AppKit"
                case .windows: "Windows"
                case .xlib: "Xlib"
                case .wayland: "Wayland"
                }
            }
            let fallback = "\(window.title) (number: \(String(describing: window.windowNumber)))"
            RuneStandardIO.error("background: native window \(native ?? fallback) on \(display ?? window.display()?.name ?? "default")\n")
        }
        .onDisplayClose {
            RuneStandardIO.error("background: display closing\n")
        }
        .scene("ticked") { state, _ in
            state.ticks = 42
        }

        // Only enable windowless when interactive and `--open` was omitted; in headless CLI
        // mode (`--snap`/`--tree`/`--script`) HeadlessRunner renders the main window directly.
        if !isHeadless && !arguments.contains("--open") {
            app = app.windowless(true)
        }
        if arguments.contains("--accessory") {
            app = app.accessory(true)
        }
        if arguments.contains("--release-gpu") {
            app = app.releaseGpuWhenClosed(true)
        }
        if arguments.contains("--maximized") {
            app = app.maximized(true)
        }
        if arguments.contains("--full-screen") {
            app = app.fullScreen(true)
        }

        let appHandle = app.handle()
        let hudSize = arguments.contains("--hud-large") ? Vec2(1200, 700) : Vec2(240, 44)
        let hudConfigured = OverlaySpec<BackgroundState>(
            name: "background-hud",
            size: hudSize,
            options: OverlayOptions(placement: .edge(.top, margin: 16), keyPolicy: .nonActivating),
            makeState: { BackgroundState() },
            view: backgroundHudView
        )
        .configured(OverlayOptions(placement: .edge(.top, margin: 16), keyPolicy: .nonActivating))
        .onAvailability { _, availability, _ in
            hudBox.lock.lock()
            let failure = hudBox.handle?.failure
            hudBox.lock.unlock()
            if let reason = failure {
                RuneStandardIO.error("background: hud availability -> \(availability.rawValue) (\(reason))\n")
            } else {
                RuneStandardIO.error("background: hud availability -> \(availability.rawValue)\n")
            }
            appHandle.update { state, _ in
                state.hudAvailability = availability
                state.hudFailure = failure
            }
        }

        app = app.overlay(hudConfigured) { handle in
            hudBox.lock.lock()
            hudBox.handle = handle
            hudBox.lock.unlock()
            appHandle.update { state, _ in
                state.hud = handle
            }
        }

        app = app.overlay(
            OverlaySpec<BackgroundState>(
                name: "background-capsule",
                size: Vec2(220, 48),
                options: OverlayOptions(placement: .edge(.top, margin: 40), keyPolicy: .nonActivating),
                makeState: { BackgroundState() },
                view: backgroundCapsuleView
            )
        ) { handle in
            capsuleBox.lock.lock()
            capsuleBox.handle = handle
            capsuleBox.lock.unlock()
        }

        if arguments.contains("--tray") && !isHeadless {
            let spec = TraySpec(
                id: "dev.rune.background",
                title: "Rune Background",
                tooltip: "Rune Background — click to open",
                icon: backgroundTrayIcon(alert: false),
                menu: backgroundTrayMenu(hudVisible: false, alert: false)
            )
            let tray = SystemTray(spec: spec) { event in
                switch event {
                case .hostChanged, .menuOpened, .filesDropped: break
                case .activate(let token):
                    trayBox.lock.lock()
                    let currentTray = trayBox.tray
                    trayBox.lock.unlock()
                    if let currentTray {
                        RuneStandardIO.error("background: tray activate rect \(String(describing: currentTray.rect()))\n")
                    }
                    if token != nil {
                        appHandle.activate()
                    } else {
                        appHandle.open()
                    }
                case .menu(let id):
                    switch id {
                    case "open":
                        appHandle.open()
                    case "hud":
                        trayBox.lock.lock()
                        trayBox.hudVisible.toggle()
                        let next = trayBox.hudVisible
                        let alert = trayBox.alertOn
                        let currentTray = trayBox.tray
                        trayBox.lock.unlock()
                        hudBox.lock.lock()
                        let hud = hudBox.handle
                        hudBox.lock.unlock()
                        if next { hud?.show() } else { hud?.hide() }
                        currentTray?.setMenu(backgroundTrayMenu(hudVisible: next, alert: alert))
                        currentTray?.setTooltip(next ? "Rune Background — HUD visible" : "Rune Background — click to open")
                    case "alert":
                        trayBox.lock.lock()
                        trayBox.alertOn.toggle()
                        let next = trayBox.alertOn
                        let hudVis = trayBox.hudVisible
                        let currentTray = trayBox.tray
                        trayBox.lock.unlock()
                        if let currentTray {
                            do {
                                try currentTray.setIcon(backgroundTrayIcon(alert: next))
                            } catch {
                                RuneStandardIO.error("background: set_icon failed: \(error)\n")
                            }
                            currentTray.setTitle(next ? "ALERT" : "")
                            currentTray.setMenu(backgroundTrayMenu(hudVisible: hudVis, alert: next))
                        }
                    case "quit":
                        appHandle.quit()
                    default:
                        break
                    }
                }
            }
            trayBox.lock.lock()
            trayBox.tray = tray
            trayBox.lock.unlock()
        }

        if !isHeadless {
            Thread.detachNewThread { [weak ticker = appHandle] in
                while !Thread.current.isCancelled {
                    Thread.sleep(forTimeInterval: 1.0)
                    guard let ticker else { break }
                    ticker.update { state, _ in
                        state.ticks += 1
                    }
                    hudBox.lock.lock()
                    let hud = hudBox.handle
                    hudBox.lock.unlock()
                    hud?.update { state in
                        state.hudSeconds += 1
                    }
                }
            }

            Thread.detachNewThread { [weak commands = appHandle] in
                while let line = readLine(), let commands {
                    let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
                    guard let cmd = words.first else { continue }
                    let arg1 = words.count > 1 ? words[1] : nil
                    hudBox.lock.lock()
                    let hud = hudBox.handle
                    hudBox.lock.unlock()
                    capsuleBox.lock.lock()
                    let capsule = capsuleBox.handle
                    capsuleBox.lock.unlock()
                    trayBox.lock.lock()
                    let tray = trayBox.tray
                    trayBox.lock.unlock()

                    switch (cmd, arg1) {
                    case ("open", _): commands.open()
                    case ("show", _): commands.show()
                    case ("hide", _): commands.hide()
                    case ("focus", _): commands.focus()
                    case ("position", let sx?):
                        if words.count > 2, let x = Float(sx), let y = Float(words[2]) {
                            commands.setPosition(Vec2(x, y))
                        }
                    case ("activate", _): commands.activate()
                    case ("close", _): commands.close()
                    case ("quit", _): commands.quit()
                    case ("status", _):
                        RuneStandardIO.error("background: visible \(commands.isVisible), window error \(String(describing: commands.windowError))\n")
                    case ("dock", let on?):
                        #if os(macOS)
                        let showDock = (on == "on")
                        DispatchQueue.main.async {
                            NSApplication.shared.setActivationPolicy(showDock ? .regular : .accessory)
                        }
                        #else
                        _ = on
                        #endif
                    case ("hud", "show"): hud?.show()
                    case ("hud", "hide"): hud?.hide()
                    case ("hud", "transcribing"): hud?.update { $0.hudTranscribing = true }
                    case ("hud", "recording"): hud?.update { $0.hudTranscribing = false }
                    case ("hud", "top"): hud?.setEdge(.top)
                    case ("hud", "bottom"): hud?.setEdge(.bottom)
                    case ("hud", "status"):
                        RuneStandardIO.error(
                            "background: hud \(String(describing: hud?.availability)), visible \(String(describing: hud?.isVisible)), windowNumber \(String(describing: hud?.windowNumber))\n"
                        )
                    case ("capsule", "show"): capsule?.show()
                    case ("capsule", "hide"): capsule?.hide()
                    case ("capsule", "left"): capsule?.setAlign(.start, inset: 12.0)
                    case ("capsule", "wide"): capsule?.resize(Vec2(320, 48))
                    case ("capsule", "status"):
                        RuneStandardIO.error(
                            "background: capsule \(String(describing: capsule?.availability)), visible \(String(describing: capsule?.isVisible)), windowNumber \(String(describing: capsule?.windowNumber))\n"
                        )
                    case ("tray", "tooltip"):
                        let tip = words.dropFirst(2).joined(separator: " ")
                        tray?.setTooltip(tip)
                    case ("tray", "title"):
                        let title = words.dropFirst(2).joined(separator: " ")
                        tray?.setTitle(title)
                    case ("tray", "icon"):
                        let alert = words.count > 2 && words[2] == "alert"
                        trayBox.lock.lock()
                        trayBox.alertOn = alert
                        let hudVis = trayBox.hudVisible
                        trayBox.lock.unlock()
                        if let tray {
                            do {
                                try tray.setIcon(backgroundTrayIcon(alert: alert))
                            } catch {
                                RuneStandardIO.error("background: set_icon failed: \(error)\n")
                            }
                            tray.setMenu(backgroundTrayMenu(hudVisible: hudVis, alert: alert))
                        }
                    case ("tray", "icon-name"):
                        let name = words.dropFirst(2).joined(separator: " ")
                        tray?.setIconName(name)
                    case ("tray", "rect"):
                        if let tray {
                            RuneStandardIO.error("background: tray rect \(String(describing: tray.rect()))\n")
                        }
                    default:
                        RuneStandardIO.error(
                            "background: unknown command \(cmd) (open | show | hide | focus | position X Y | activate TOKEN | close | dock on|off | hud show|hide|top|bottom|recording|transcribing|status | capsule show|hide|left|wide|status | tray tooltip|title|icon|icon-name|rect | quit)\n"
                        )
                    }
                }
            }
        }

        return app
    }

    public static func main() throws {
        try makeApp().run()
    }
}
