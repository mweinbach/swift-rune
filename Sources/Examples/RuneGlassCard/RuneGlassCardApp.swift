import Foundation
import Rune

/// Port of `examples/glass-card`: two borderless windows (`pattern` + transparent `card` with
/// `SystemMaterial.glass` / `.popover` / `.sidebar`), spring-animated frame & corner radius,
/// `maxNativeMaterials` overflow scene, `tx.animated()` auto-toggle, `--overlay` pill probe,
/// and `LoopSpec` backdrop.
private let canvasSize = Vec2(760, 480)
private let magenta = Color(r: 1.0, g: 0.0, b: 1.0, a: 1.0)

public enum GlassCardLayout: String, Sendable, Equatable {
    case single
    case sidebar
    case overflow
}

public struct GlassCardState: Sendable {
    public var docked: Bool = false
    public var busyMs: UInt64 = 0
    public var measure: Bool = false
    public var material: SystemMaterial = .glass
    public var layout: GlassCardLayout = .single

    public init(
        docked: Bool = false,
        busyMs: UInt64 = 0,
        measure: Bool = false,
        material: SystemMaterial = .glass,
        layout: GlassCardLayout = .single
    ) {
        self.docked = docked
        self.busyMs = busyMs
        self.measure = measure
        self.material = material
        self.layout = layout
    }

    public static func initial(environment: [String: String] = ProcessInfo.processInfo.environment) -> GlassCardState {
        let busyMs = environment["GLASS_CARD_BUSY_MS"].flatMap { UInt64($0) } ?? 0
        let measure = environment["GLASS_CARD_PATTERN"] == "black"
        let material: SystemMaterial
        if environment["GLASS_CARD_SIDEBAR"] != nil {
            material = .sidebar
        } else if environment["GLASS_CARD_POPOVER"] != nil {
            material = .popover
        } else {
            material = .glass
        }
        return GlassCardState(docked: false, busyMs: busyMs, measure: measure, material: material, layout: .single)
    }
}

public func glassCardMaterialName(_ m: SystemMaterial) -> String {
    switch m {
    case .glass: return "Liquid glass"
    case .popover: return "Popover"
    case .sidebar: return "Sidebar"
    default: return "Material"
    }
}

public func glassCardNextMaterial(_ m: SystemMaterial) -> SystemMaterial {
    switch m {
    case .glass: return .popover
    case .popover: return .sidebar
    default: return .glass
    }
}

private func cardFrame(docked: Bool) -> (x: Float, y: Float, w: Float, h: Float, radius: Float) {
    if docked {
        return (canvasSize.x - 290, canvasSize.y - 94, 250, 60, 30)
    } else {
        return (70, 60, 400, 260, 28)
    }
}

public func glassCardSidebarPanel() -> El<GlassCardState> {
    col()
        .key("sidebar")
        .absolute(x: 20, y: 20)
        .size(200, canvasSize.y - 40)
        .rounded(18)
        .p(20)
        .gap(10)
        .shadow(Shadow(y: 10, blur: 28, color: Color(r: 0, g: 0, b: 0, a: 0.28)))
        .systemMaterial(.sidebar)
        .child(
            text("Sidebar")
                .key("sidebar-title")
                .font(TextStyle(size: 18.0, weight: 650.0))
                .color(.white)
        )
        .child(
            text("NSVisualEffectMaterialSidebar behind the window, following the window's active state.")
                .key("sidebar-body")
                .wFull()
                .wrap(.wrap)
                .font(TextStyle(size: 13.0, weight: 450.0))
                .color(Color.white.alpha(0.8))
        )
}

public func glassCardOverflowView() -> El<GlassCardState> {
    var root: El<GlassCardState> = el()
        .key("root")
        .sizeFull()
        .child(glassCardSidebarPanel())
    for k in 0..<5 {
        let y = 20.0 + Float(k) * 88.0
        root = root.child(
            row()
                .key("card-\(k)")
                .absolute(x: 240, y: y)
                .size(500, 76)
                .rounded(18)
                .px(20)
                .centerY()
                .shadow(Shadow(y: 8, blur: 22, color: Color(r: 0, g: 0, b: 0, a: 0.25)))
                .systemMaterial(.glass)
                .child(
                    text("Glass card \(k + 1)")
                        .font(TextStyle(size: 15.0, weight: 600.0))
                        .color(.white)
                )
        )
    }
    return root
}

public func cardView(_ s: GlassCardState, _ cx: inout Cx<GlassCardState>) -> El<GlassCardState> {
    if s.layout == .overflow {
        return glassCardOverflowView()
    }
    let f: (x: Float, y: Float, w: Float, h: Float, radius: Float)
    if s.layout == .sidebar {
        f = s.docked ? (canvasSize.x - 290, canvasSize.y - 94, 250, 60, 30) : (244, 60, 460, 260, 28)
    } else {
        f = cardFrame(docked: s.docked)
    }

    let actionLabel = s.docked ? "Fly" : "Dock"
    let matLabel = glassCardMaterialName(s.material)

    let button: El<GlassCardState> = row()
        .key("toggle")
        .role(.button)
        .label(actionLabel)
        .focusable(true)
        .hit()
        .h(30)
        .px(14)
        .center()
        .rounded(15)
        .bg(Color.white.alpha(0.18))
        .border(1, Color.white.alpha(0.3))
        .onClick { state in state.docked.toggle() }
        .child(
            text(actionLabel)
                .font(TextStyle(size: 13.0, weight: 600.0))
                .color(.white)
        )

    let matButton: El<GlassCardState> = row()
        .key("material-cycle")
        .role(.button)
        .label("Material: \(matLabel)")
        .focusable(true)
        .hit()
        .h(30)
        .px(14)
        .center()
        .rounded(15)
        .bg(Color.white.alpha(0.12))
        .border(1, Color.white.alpha(0.25))
        .onClick { state in state.material = glassCardNextMaterial(state.material) }
        .child(
            text(matLabel)
                .font(TextStyle(size: 12.0, weight: 550.0))
                .color(Color.white.alpha(0.9))
        )

    let title: El<GlassCardState> = text(s.docked ? "Docked" : matLabel)
        .key("title")
        .font(TextStyle(size: s.docked ? 15.0 : 26.0, weight: 650.0))
        .color(.white)

    var card: El<GlassCardState> = col()
        .key("card")
        .absolute(x: f.x, y: f.y)
        .size(f.w, f.h)
        .rounded(f.radius)
        .p(s.docked ? 16 : 26)
        .gap(12)
        .shadow(Shadow(y: 18, blur: 44, color: Color(r: 0, g: 0, b: 0, a: 0.35)))
        .systemMaterial(s.material)
        .animateLayout(Spring(duration: 0.7, bounce: 0.22))
        .animate(Spring(duration: 0.7, bounce: 0.22))

    if s.measure {
        card = card.border(2.0, magenta)
    }

    if s.docked {
        card = card.child(
            row()
                .wFull()
                .hFull()
                .itemsCenter()
                .gap(12)
                .child(title)
                .child(el().grow(1))
                .child(button)
        )
    } else {
        let body: El<GlassCardState> = text(
            "Frame and corner radius on one spring. The material moves in the same transaction as this text, its shadow and the button."
        )
        .key("body")
        .wFull()
        .wrap(.wrap)
        .font(TextStyle(size: 14.0, weight: 450.0))
        .color(Color.white.alpha(0.85))

        card = card
            .child(title)
            .child(body)
        if s.busyMs > 0 {
            card = card.child(
                text("Main thread busy \(s.busyMs) ms a frame")
                    .key("busy")
                    .font(TextStyle(size: 12.0, weight: 500.0))
                    .color(Color.white.alpha(0.7))
            )
        }
        card = card
            .child(el().grow(1))
            .child(
                row()
                    .wFull()
                    .gap(8)
                    .child(matButton)
                    .child(el().grow(1))
                    .child(button)
            )
    }

    var root: El<GlassCardState> = el()
        .key("root")
        .sizeFull()
    if s.layout == .sidebar {
        root = root.child(glassCardSidebarPanel())
    }
    return root.child(card)
}

/// Background auto-toggle for the toplevel card: calls `tx.animated()` because toplevel
/// windows snap unprompted (non-input) updates unless the update opts into motion.
public func toggleCardAuto(_ s: inout GlassCardState, _ tx: inout Tx) {
    s.docked.toggle()
    tx.animated()
}

public struct GlassCardOverlayPill: Sendable {
    public var expanded: Bool
    public var material: SystemMaterial

    public init(expanded: Bool = false, material: SystemMaterial = .popover) {
        self.expanded = expanded
        self.material = material
    }
}

public func toggleOverlayAuto(_ s: inout GlassCardOverlayPill, _ tx: inout Tx) {
    s.expanded.toggle()
    tx.animated()
}

public func glassCardOverlayPillView(
    _ s: GlassCardOverlayPill,
    _ cx: inout Cx<GlassCardOverlayPill>
) -> El<GlassCardOverlayPill> {
    let (w, h, r): (Float, Float, Float) = s.expanded ? (420.0, 96.0, 28.0) : (220.0, 48.0, 24.0)
    let label = s.expanded ? "Expanded HUD pill (300 ms spring)" : "Dynamic pill"
    let fg = cx.systemDark ? Color.white : Color(r: 0.08, g: 0.08, b: 0.1, a: 1.0)
    return col()
        .key("overlay-root")
        .wFull()
        .hFull()
        .itemsCenter()
        .pt(24.0)
        .child(
            row()
                .key("overlay-pill")
                .size(w, h)
                .rounded(r)
                .px(20.0)
                .center()
                .clipSoft(0.0)
                .border(1.0, fg.alpha(0.22))
                .shadow(Shadow(y: 10, blur: 28, color: Color(r: 0, g: 0, b: 0, a: 0.32)))
                .systemMaterial(s.material)
                .motion(Spring(duration: 0.3, bounce: 0.0))
                .child(text(label).font(TextStyle(size: 14.0, weight: 600.0)).color(fg))
        )
}

public func patternView(measure: Bool) -> El<Void> {
    if measure {
        return el()
            .key("pattern")
            .sizeFull()
            .bg(Color(r: 0, g: 0, b: 0, a: 1))
    }

    let cols = 16
    let rows = 10
    let tileW = canvasSize.x / Float(cols)
    let tileH = canvasSize.y / Float(rows)

    var pattern: El<Void> = el()
        .key("pattern")
        .sizeFull()
        .bg(Color(r: 0.1, g: 0.1, b: 0.12, a: 1.0))

    for i in 0..<(cols * rows) {
        let c = i % cols
        let r = i / cols
        let light: Float = (c + r).isMultiple(of: 2) ? 0.78 : 0.42
        pattern = pattern.child(
            el()
                .absolute(x: Float(c) * tileW, y: Float(r) * tileH)
                .size(tileW, tileH)
                .bg(Color.oklch(light, 0.16, Float((i * 23) % 360)))
        )
    }

    for k in 0..<6 {
        let barColor = k.isMultiple(of: 2) ? Color.white : Color(r: 0, g: 0, b: 0, a: 1)
        pattern = pattern.child(
            el()
                .absolute(x: 0, y: 0)
                .size(36, canvasSize.y)
                .bg(barColor)
                .loopSlide(
                    period: 3.6,
                    from: Vec2(-1.0, 0.0),
                    to: Vec2(canvasSize.x / 36.0, 0.0),
                    delay: Double(k) * 0.6
                )
        )
    }

    for k in 0..<3 {
        pattern = pattern.child(
            text("RUNE 120 Hz")
                .font(TextStyle(size: 64.0, weight: 800.0))
                .color(.white)
                .absolute(x: 40, y: 60 + Float(k) * 170)
                .loopSlide(
                    period: 4.0,
                    from: Vec2(0.0, 0.0),
                    to: Vec2(0.9, 0.0),
                    delay: Double(k) * 1.3
                )
        )
    }

    return pattern
}

@main
public enum RuneGlassCardApp {
    private static func busyPoll(_ s: inout GlassCardState, _ now: Double, _ tx: inout Tx) -> Bool {
        if s.busyMs > 0 {
            Thread.sleep(forTimeInterval: Double(s.busyMs) / 1000.0)
        }
        return false
    }

    private static func onKey(_ s: inout GlassCardState, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        switch event.key {
        case .space, .text(" "):
            s.docked.toggle()
            return true
        case .text("m"):
            s.material = glassCardNextMaterial(s.material)
            return true
        case .text("b"):
            s.busyMs = s.busyMs > 0 ? 0 : 8
            return true
        default:
            return false
        }
    }

    public static func makeOverlayProbeWindows(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [AnyWindowSpec] {
        let material: SystemMaterial
        if environment["GLASS_CARD_SIDEBAR"] != nil {
            material = .sidebar
        } else if environment["GLASS_CARD_GLASS"] != nil {
            material = .glass
        } else {
            material = .popover
        }
        let place = environment["GLASS_CARD_AT"].flatMap { raw -> (Float, Float)? in
            let parts = raw.split(separator: ",", maxSplits: 1)
            guard parts.count == 2, let x = Float(parts[0]), let y = Float(parts[1]) else { return nil }
            return (x, y)
        }
        let originPt = place ?? (80.0, 80.0)
        let origin: (Int32, Int32) = (Int32((originPt.0 * 2.0).rounded()), Int32((originPt.1 * 2.0).rounded()))
        let measure = environment["GLASS_CARD_PATTERN"] == "black"
        let overlaySize = Vec2(720.0, 200.0)
        let opts = OverlayOptions(
            placement: .rect(MotionRect(
                left: originPt.0 + 20.0,
                top: originPt.1 + 40.0,
                right: originPt.0 + 20.0 + overlaySize.x,
                bottom: originPt.1 + 40.0 + overlaySize.y
            )),
            display: .primary,
            keyPolicy: .none,
            input: .none,
            prewarm: true
        )

        let parsed = ToolingArgs.parse(Array(arguments.dropFirst()))
        var patternApp = App<Void>(
            title: "Glass card pattern",
            size: canvasSize,
            minSize: canvasSize,
            state: (),
            view: { _, _ in patternView(measure: measure) }
        )
        .args([])
        .overlay(
            OverlaySpec<GlassCardOverlayPill>(
                name: "glass-card-overlay",
                size: overlaySize,
                options: opts,
                makeState: { GlassCardOverlayPill(expanded: false, material: material) },
                view: glassCardOverlayPillView
            )
        ) { hud in
            hud.show()
            if !parsed.isHeadlessRequested && !arguments.contains("--headless") && environment["GLASS_CARD_MANUAL"] == nil {
                DispatchQueue.global(qos: .utility).async { [weak hud] in
                    while true {
                        Thread.sleep(forTimeInterval: 1.6)
                        guard let hud else { return }
                        hud.update { pill in pill.expanded.toggle() }
                    }
                }
            }
        }

        if !parsed.isHeadlessRequested && !arguments.contains("--headless"),
           let secStr = environment["GLASS_CARD_SECONDS"],
           let seconds = Double(secStr),
           seconds > 0 {
            let handle = patternApp.handle()
            patternApp = patternApp.onReady { window in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                    if !window.isClosed { handle.quit() }
                }
            }
        }

        let at = WindowOptions(
            minSize: canvasSize,
            resizable: false,
            borderless: true,
            position: origin
        )
        var patternWin = AppWindowSpec<Void>.fromApp(patternApp).options(at)
        patternWin.key = "pattern"
        return [patternWin.boxed()]
    }

    public static func makeWindows(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [AnyWindowSpec] {
        let place = environment["GLASS_CARD_AT"].flatMap { raw -> (Float, Float)? in
            let parts = raw.split(separator: ",", maxSplits: 1)
            guard parts.count == 2, let x = Float(parts[0]), let y = Float(parts[1]) else { return nil }
            return (x, y)
        }
        let originPt = place ?? (80.0, 80.0)
        let origin: (Int32, Int32) = (Int32((originPt.0 * 2.0).rounded()), Int32((originPt.1 * 2.0).rounded()))
        let measure = environment["GLASS_CARD_PATTERN"] == "black"

        let patternApp = App<Void>(
            title: "Glass card pattern",
            size: canvasSize,
            minSize: canvasSize,
            state: (),
            view: { _, _ in patternView(measure: measure) }
        )
        .args([])

        var cardApp = App<GlassCardState>(
            title: "Glass card",
            size: canvasSize,
            minSize: canvasSize,
            state: GlassCardState.initial(environment: environment),
            view: cardView
        )
        .poll(busyPoll)
        .onKey(onKey)
        .scene("glass") { s, _ in s.material = .glass; s.layout = .single }
        .scene("popover") { s, _ in s.material = .popover; s.layout = .single }
        .scene("sidebar") { s, _ in s.material = .glass; s.layout = .sidebar }
        .scene("overflow") { s, _ in s.layout = .overflow }
        .scene("floating") { s, _ in s.docked = false; s.measure = false; s.layout = .single }
        .scene("docked") { s, _ in s.docked = true; s.measure = false; s.layout = .single }
        .scene("measure") { s, _ in s.docked = false; s.measure = true; s.layout = .single }

        if let path = environment["GLASS_CARD_TRACE"] {
            cardApp = cardApp.args(["--native", "--trace", path])
        }

        if let maxStr = environment["GLASS_CARD_MAX_MATERIALS"], let maxCount = Int(maxStr) {
            cardApp = cardApp.maxNativeMaterials(maxCount)
        }

        let cardHandle = cardApp.handle()
        let parsed = ToolingArgs.parse(Array(arguments.dropFirst()))
        if !parsed.isHeadlessRequested && !arguments.contains("--headless") {
            // Building a spec also happens for deterministic, in-process
            // headless runs. Start the wall clock only for a live window.
            cardApp = cardApp.onReady { window in
                if environment["GLASS_CARD_MANUAL"] == nil {
                    DispatchQueue.global(qos: .utility).async {
                        while true {
                            Thread.sleep(forTimeInterval: 1.6)
                            guard !window.isClosed else { return }
                            cardHandle.update(toggleCardAuto)
                        }
                    }
                }
                if let secStr = environment["GLASS_CARD_SECONDS"], let seconds = Double(secStr), seconds > 0 {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                        if !window.isClosed { cardHandle.quit() }
                    }
                }
            }
        }

        let at = WindowOptions(
            minSize: canvasSize,
            resizable: false,
            alwaysOnTop: true,
            borderless: true,
            position: origin
        )
        var over = at
        over.transparent = true
        let overConfigured = over.macos(MacWindowOptions(shadow: false))

        var patternWin = AppWindowSpec<Void>.fromApp(patternApp).options(at)
        patternWin.key = "pattern"

        var cardWin = AppWindowSpec.fromApp(cardApp).configuredOptions(overConfigured)
        cardWin.key = "card"

        return [patternWin.boxed(), cardWin.boxed()]
    }

    @MainActor
    public static func main() throws {
        if CommandLine.arguments.contains("--overlay") {
            try RuneMultiWindow.runWindows(makeOverlayProbeWindows())
            return
        }
        try RuneMultiWindow.runWindows(makeWindows())
    }
}
