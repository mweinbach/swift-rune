import Foundation
import Rune

/// Upstream regression fixtures from `examples/web-hello/src/` and additional Swift host checks.
/// - `a11y-proof` (`a11y_proof.rs`)
/// - `aria-proof` (`aria_proof.rs`)
/// - `auto-complete-proof` (`auto_complete_proof.rs`)
/// - `caret-browsing-proof` (`caret_browsing_proof.rs`)
/// - `image-proof` & `image-scaled-proof` (`image_proof.rs`)
/// - `input-proof`, `input-audit`, `keyboard-resize` (`input_proof.rs`)
/// - `pointer-lock-proof` (`pointer_lock_proof.rs`)
/// - `popup-modal-proof` (`popup_modal_proof.rs`)
/// - `rtl-proof` (`rtl_proof.rs`)
/// - `textbox-mirror-proof` (`textbox_mirror_proof.rs`)
enum WebHelloProofs {
    static let allNames: [String] = [
        "a11y-proof",
        "aria-proof",
        "auto-complete-proof",
        "caret-browsing-proof",
        "image-proof",
        "image-scaled-proof",
        "input-proof",
        "input-audit",
        "keyboard-resize",
        "pointer-lock-proof",
        "popup-modal-proof",
        "pose-proof",
        "retained-scroll",
        "in-canvas",
        "islands",
        "turns",
        "share",
        "capture",
        "clipboard",
        "outlines",
        "live-wake",
        "loop-only",
        "browser-host",
        "dev-state",
        "rtl-proof",
        "textbox-mirror-proof",
    ]

    @MainActor
    static func run(named name: String, arguments: [String]) throws {
        switch name {
        case "a11y-proof":
            try makeA11yProofApp(arguments: arguments).run()
        case "aria-proof":
            try makeAriaProofApp(arguments: arguments).run()
        case "auto-complete-proof":
            try makeAutoCompleteProofApp(arguments: arguments).run()
        case "caret-browsing-proof":
            try makeCaretBrowsingProofApp(arguments: arguments).run()
        case "image-proof":
            try makeImageProofApp(scaled: false, arguments: arguments).run()
        case "image-scaled-proof":
            try makeImageProofApp(scaled: true, arguments: arguments).run()
        case "input-proof":
            try makeInputProofApp(arguments: arguments).run()
        case "input-audit":
            try makeInputAuditApp(mediaKeys: arguments.contains("--media-keys"), arguments: arguments).run()
        case "keyboard-resize":
            try makeKeyboardResizeApp(arguments: arguments).run()
        case "pointer-lock-proof":
            try makePointerLockProofApp(arguments: arguments).run()
        case "popup-modal-proof":
            try makePopupModalProofApp(arguments: arguments).run()
        case "share":
            try makeShareProofApp(arguments: arguments).run()
        case "capture":
            try makeCaptureProofApp(arguments: arguments).run()
        case "clipboard":
            try makeClipboardProofApp(arguments: arguments).run()
        case "outlines":
            try makeOutlinesProofApp(arguments: arguments).run()
        case "browser-host":
            try makeBrowserHostProofApp(arguments: arguments).run()
        case "loop-only":
            try makeLoopProofApp(arguments: arguments).run()
        case "live-wake":
            try makeLiveWakeProofApp(arguments: arguments).run()
        case "dev-state":
            try makeDevStateProofApp(arguments: arguments).run()
        case "turns":
            try runWebTurns(arguments: arguments)
        case "islands":
            try makeIslandsProofApp(arguments: arguments).run()
        case "in-canvas":
            try makeInCanvasProofApp(arguments: arguments).run()
        case "pose-proof":
            try makePoseProofApp(retained: !arguments.contains("--plain"), gpuFirst: arguments.contains("--gpu-first"),
                                 arguments: arguments.filter { $0 != "--plain" && $0 != "--gpu-first" }).run()
        case "retained-scroll":
            try makeRetainedScrollProofApp(arguments: arguments).run()
        case "rtl-proof":
            try makeRtlProofApp(arguments: arguments).run()
        case "textbox-mirror-proof":
            try makeTextboxMirrorProofApp(arguments: arguments).run()
        default:
            RuneStandardIO.error("unknown web-hello proof '\(name)'; available: \(allNames.joined(separator: ", "))\n")
            Foundation.exit(2)
        }
    }

    /// A browser test drives the two halves independently and verifies the
    /// resulting colors after the asynchronous host answers.
    static func makeShareProofApp(arguments: [String] = []) -> App<Color> {
        func answer(_ color: inout Color, _ result: ShareResult, _ tx: inout Tx) {
            switch result {
            case .success("navigator.share"): color = Color(r: 0, g: 1, b: 0)
            case .success(nil): color = Color(r: 0, g: 0, b: 1)
            case .failure(.failed): color = Color(r: 1, g: 0, b: 0)
            case .failure(.unsupported): color = Color(r: 1, g: 0, b: 1)
            case .failure, .success: color = .white
            }
        }
        let link = Share().title("Notes").text("Read this").url("https://example.com/notes/42")
        return App(title: "Share", size: Vec2(120, 80), state: Color.black) { color, _ in
            el().sizeFull().bg(color)
                .child(el().absolute(x: 0, y: 0).size(60, 80).key("share").onPress { _, tx in
                    tx.share(link, at: "share", answer)
                })
                .child(el().absolute(x: 60, y: 0).size(60, 80).onPress { _, tx in
                    tx.share(link.file("notes.pdf"), at: Vec2(90, 40), answer)
                })
        }.args(arguments)
    }

    /// A reload restores the byte before setup. A fresh or release launch
    /// starts at zero. A duplicate restore or wrong order is visible in red.
    static func makeDevStateProofApp(arguments: [String] = []) -> App<UInt8> {
        App(title: "Reload", size: Vec2(96, 48), state: UInt8(0)) { phase, _ in
            let color = phase == 3 ? Color(r: 0, g: 1, b: 0)
                : phase == 1 ? Color(r: 0, g: 0, b: 1) : Color(r: 1, g: 0, b: 0)
            return el().sizeFull().bg(color)
        }
        .setup { phase, _ in phase = phase == 2 ? 3 : phase == 0 ? 1 : 255 }
        .devState(save: { [$0] }, restore: { phase, bytes in
            phase = phase == 0 && bytes == [1] ? 2 : 255
        })
        .args(arguments)
    }

    /// Live opacity changes the painted instance in place. The static
    /// siblings make the sparse transfer measurable.
    static func makeLoopProofApp(arguments: [String]) -> App<Void> {
        let alpha = Tween<Float>.linear(from: 0.15, to: 0.95, duration: 30)
        return App(title: "Loop updates", size: Vec2(160, 80), state: ()) { _, _ in
            var view: El<Void> = el().sizeFull().bg(.black)
            for index in 0..<12 {
                view = view.child(el().absolute(x: Float(index * 12), y: 56).size(8, 8).bg(.white))
            }
            return view.child(el().absolute(x: 15, y: 12).size(100, 24).bg(.black).clipSoft(0)
                .child(el().key("strip").absolute(x: 10, y: 4).size(40, 16).bg(.white)
                    .liveOpacity(alpha.binding)))
        }
        .cpuFirst(.off).args(arguments)
    }

    struct LiveWakeProof {
        let offset = Live<Vec2>(.zero)
        var nextStep: Int?
    }

    /// A poll publishes paint-only geometry and asks for a later timer.
    /// Its own live publication must not hurry that timer into the next RAF.
    static func makeLiveWakeProofApp(arguments: [String] = []) -> App<LiveWakeProof> {
        App(title: "Live wake", size: Vec2(160, 40), state: LiveWakeProof()) { state, _ in
            el().sizeFull().bg(.black)
                .child(el().key("bar").size(12, 8).bg(.white).liveOffset(state.offset.binding))
                .onPress { state, _ in state.nextStep = 1 }
        }
        .poll { state, _, tx in
            // Pointer activation runs a synchronous DOM commit before the
            // first visible draw. Drive the timer from drawable frames.
            guard !tx.inputWaiting(), let step = state.nextStep else { return false }
            state.offset.set(Vec2(Float(step * 8), 0))
            if step < 5 {
                state.nextStep = step + 1
                tx.wakeAfter(0.08)
            } else {
                state.nextStep = nil
            }
            return false
        }
        .cpuFirst(.off).args(arguments)
    }

    /// Diagram paths use the same Windfoil records as glyphs. This fixture
    /// exercises real records even on browsers that supply only font bitmaps.
    static func makeOutlinesProofApp(arguments: [String] = []) -> App<Bool> {
        let ellipse = DiagramPathSpec.ellipse(center: Vec2(20, 20), rx: 18, ry: 18)
        let pill = DiagramPathSpec.roundedRect([0, 0, 40, 32], radius: 8)
        return App(title: "Outline store", size: Vec2(120, 80), state: false) { expanded, _ in
            var paths = Shape().fillDiagramPath(ellipse, color: Color(r: 1, g: 0, b: 0))
            if expanded {
                paths = paths.fillDiagramPathAt(pill, offset: Vec2(60, 4), color: Color(r: 0, g: 1, b: 0))
            }
            return el().sizeFull().bg(.black)
                .child(canvas(paths).key("shapes").absolute(x: 10, y: 20).size(100, 40))
                .onPress { expanded, _ in expanded.toggle() }
        }.cpuFirst(.off).args(arguments)
    }

    /// The page supplies an isolated clipboard endpoint. Green requires both
    /// a successful image write and a correctly reported text denial.
    static func makeClipboardProofApp(arguments: [String] = []) -> App<Int> {
        App(title: "Clipboard", size: Vec2(120, 80), state: 0) { mask, _ in
            let background = mask == 3 ? Color(r: 0, g: 1, b: 0)
                : mask >= 4 ? Color(r: 1, g: 0, b: 0) : Color.black
            return el().sizeFull().bg(background)
                .child(el().absolute(x: 0, y: 0).size(60, 80).onPress { _, tx in
                    let pixels = Pixels.fromRGBA(width: 2, height: 1, rgba: [255, 0, 0, 255, 0, 255, 0, 255])
                    tx.copyImageThen(pixels) { (mask: inout Int, result, _) in
                        if case .success = result { mask |= 1 } else { mask |= 4 }
                    }
                })
                .child(el().absolute(x: 60, y: 0).size(60, 80).onPress { _, tx in
                    tx.copyThen("denied") { (mask: inout Int, result, _) in
                        if case .failure(.failed) = result { mask |= 2 } else { mask |= 8 }
                    }
                })
        }.cpuFirst(.off).args(arguments)
    }

    /// A red card is partially covered by a blue sibling. Its isolated subtree
    /// must stay red while a capture from the same part of the screen is blue.
    static func makeCaptureProofApp(arguments: [String] = []) -> App<Int> {
        App(title: "Capture", size: Vec2(120, 80), state: 0) { mask, _ in
            let red = Color(r: 1, g: 0, b: 0)
            let blue = Color(r: 0, g: 0, b: 1)
            let status = mask == 31 ? Color(r: 0, g: 1, b: 0) : (mask >= 32 ? red : Color.black)
            return el().sizeFull().bg(status)
                .child(el().key("behind").absolute(x: 2, y: 2).size(60, 24).bg(red))
                .child(el().absolute(x: 2, y: 2).size(30, 24).bg(blue))
                .onPress { state, tx in
                    state = 0
                    tx.captureFrameRect(x: 4, y: 5, width: 13, height: 7) { (mask: inout Int, result, _) in
                        guard case .success(let frame) = result,
                              frame.rgba.prefix(4).elementsEqual([0, 0, 255, 255]) else { mask |= 32; return }
                        mask |= 1
                    }
                    tx.captureFrameRectLinear(x: 36, y: 6, width: 8, height: 3) { (mask: inout Int, result, _) in
                        guard case .success(let frame) = result, let pixel = frame.rgba.first,
                              pixel.x > 0.98, pixel.y < 0.02, pixel.z < 0.02, pixel.w > 0.98 else { mask |= 64; return }
                        mask |= 2
                    }
                    tx.captureSubtree("behind") { (mask: inout Int, result, _) in
                        guard case .success(let pixels) = result, let image = pixels.toRGBA(),
                              image.width >= 30, image.height >= 12,
                              image.rgba.prefix(4).elementsEqual([255, 0, 0, 255]) else { mask |= 128; return }
                        mask |= 4
                    }
                    tx.captureFrameRect(x: -32, y: -40, width: 5, height: 7) { (mask: inout Int, result, _) in
                        if case .failure(.emptyRect) = result { mask |= 8 } else { mask |= 256 }
                    }
                    tx.captureSubtree("absent") { (mask: inout Int, result, _) in
                        if case .failure = result { mask |= 16 } else { mask |= 512 }
                    }
                }
        }.cpuFirst(.off).args(arguments)
    }

    final class IslandControls {
        var handle: IslandHandle?
        var owner: AppHandle<Bool>?

        static func shared() -> WebIsland<Bool> {
            WebIsland("shared") { active, _ in
                el().sizeFull().bg(active ? Color(r: 0, g: 1, b: 0) : Color(r: 1, g: 0, b: 0))
                    .onPress { value, _ in value.toggle() }
            }.size(Vec2(100, 72))
        }

        func toggleMount() {
            if let handle {
                handle.unmount()
                self.handle = nil
            } else {
                handle = owner?.mountWebIsland(Self.shared())
            }
        }
    }

    /// The white right edge mounts or retires the shared-state canvas. The
    /// third canvas is an independently started app in the same WASI module.
    static func makeIslandsProofApp(arguments: [String] = []) -> App<Bool> {
        let controls = IslandControls()
        var root = App(title: "Shared", size: Vec2(100, 72), state: false) { active, _ in
            el().sizeFull().bg(active ? Color(r: 0, g: 1, b: 0) : Color(r: 1, g: 0, b: 0))
                .child(el().absolute(x: 0, y: 0).size(70, 72).onPress { value, _ in value.toggle() })
                .child(el().absolute(x: 70, y: 0).size(30, 72).bg(.white)
                    .onPress { _, _ in controls.toggleMount() })
        }.canvasId("primary").args(arguments)
        controls.handle = root.webIslandWith(IslandControls.shared())
        controls.owner = root.handle()
        let independent = App(title: "Independent", size: Vec2(100, 72), state: false) { active, _ in
            el().sizeFull().bg(active ? Color(r: 1, g: 1, b: 0) : Color(r: 0, g: 0, b: 1))
                .onPress { value, _ in value.toggle() }
        }.canvasId("other")
        _ = root.window(AppWindowSpec.fromApp("independent", independent))
        return root
    }

    /// One independently hosted child and a click-through HUD share this canvas.
    /// Each color is a readback target in the browser interaction test.
    static func makeInCanvasProofApp(arguments: [String] = []) -> App<Bool> {
        var main = App(title: "One canvas", size: Vec2(320, 240), state: false) { state, _ in
            el().sizeFull().bg(state ? Color(r: 1, g: 0, b: 0) : Color(r: 0, g: 0, b: 1))
                .onPress { pressed, _ in pressed.toggle() }
        }.args(arguments)
        let child = App(title: "Child", size: Vec2(196, 132), state: 0) { state, _ in
            let pressed = Color(r: 0, g: 1, b: 0)
            let typed = Color(r: 1, g: 0, b: 1)
            return el().sizeFull().bg(state == 0 ? .white : state == 1 ? pressed : typed)
                .onPress { count, _ in count += 1 }
        }.onKey { value, _, _ in value = 2; return true }
        _ = main.window(AppWindowSpec.fromApp("child", child).logicalPosition((24, 32)))
        let hud = OverlaySpec(name: "Swatch", size: Vec2(72, 26), edge: .bottom, margin: 10,
                              makeState: { false }) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 1, b: 0))
        }
        return main.overlay(hud) { $0.show() }
    }

    /// Browser retained-scroll fixture with static siblings on either side
    /// of the moving paint range. The top stripe changes after a row press.
    static func makeRetainedScrollProofApp(arguments: [String] = []) -> App<Int> {
        App(title: "Rune retained wheel", size: Vec2(320, 240), state: 0) { state, _ in
            let rows: [El<Int>] = (0..<24).map { i in
                let color = i % 2 == 0 ? Color(r: 0.75, g: 0.2, b: 0.2) : Color(r: 0.2, g: 0.5, b: 0.9)
                return el().key("row-\(i)").size(200, 36).bg(color).clipX().clipY()
                    .onPress { value, _ in value = i + 1 }
                    .child(el().absolute(x: 8, y: 4).size(10, 28).bg(.white))
            }
            let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 960), initialY: 0))
            let scroller: El<Int> = col().key("scroller").absolute(x: 20, y: 40).size(200, 160)
                .scroll().gap(4).children(rows).retainedLayer(spec)
            return el().sizeFull().bg(.black)
                .child(el().absolute(x: 0, y: 0).size(320, 24).bg(state == 0 ? .white : .black))
                .child(scroller)
                .child(el().absolute(x: 140, y: 80).size(120, 60).bg(Color(r: 0.9, g: 0.75, b: 0.2)))
        }.args(arguments)
    }

    // MARK: - 1. a11y_proof.rs

    struct A11yProofState: Sendable {
        var busy: Bool = true
        var locked: Bool = true
        var tab: Int = 0
        var volume: Double = 40.0
        var retries: Double = 3.0
        var previews: Int = 0
    }

    static func makeA11yProofApp(arguments: [String] = []) -> App<A11yProofState> {
        App<A11yProofState>(
            title: "Rune Web A11y Proof",
            size: Vec2(440, 720),
            state: A11yProofState(),
            view: { s, cx in
                cx.webFocus()
                let t = Tok.theme(dark: false)

                let toolbar: El<A11yProofState> = row()
                    .key("toolbar")
                    .role(.toolbar)
                    .label("Editor actions")
                    .wFull()
                    .gap(8)
                    .child(
                        el()
                            .key("toggle-states")
                            .role(.button)
                            .label("Toggle states")
                            .focusable(true)
                            .h(32).px(10).center().rounded(6).bg(t.controlOff)
                            .child(text("Toggle states").font(Tok.Typography.label).color(t.text))
                            .onClick { state in
                                state.busy.toggle()
                                state.locked.toggle()
                                state.volume = state.volume < 60.0 ? 75.0 : 40.0
                            }
                    )
                    .child(
                        el()
                            .key("disabled-btn")
                            .role(.button)
                            .label("Disabled button")
                            .disabled(s.locked)
                            .h(32).px(10).center().rounded(6).bg(t.card)
                            .child(text("Disabled button").font(Tok.Typography.label).color(t.textSecondary))
                    )
                    .child(
                        el()
                            .key("focus-slider")
                            .role(.button)
                            .label("Focus volume")
                            .focusable(true)
                            .h(32).px(10).center().rounded(6).bg(t.controlOff)
                            .child(text("Focus volume").font(Tok.Typography.label).color(t.text))
                            .onClick { _, tx in tx.focus("volume", ring: true) }
                    )

                let menu: El<A11yProofState> = col()
                    .key("file-menu")
                    .role(.menu)
                    .label("File menu")
                    .wFull().gap(4).p(8).rounded(8).bg(t.card)
                    .child(
                        row()
                            .key("mi-open").role(.menuItem).label("Open").focusable(true)
                            .h(26).px(8).centerY()
                            .child(text("Open").font(Tok.Typography.body).color(t.text))
                            .onClick { state in state.previews += 1 }
                    )
                    .child(
                        row()
                            .key("mi-disabled").role(.menuItem).label("Disabled item").disabled(s.locked)
                            .h(26).px(8).centerY()
                            .child(text("Disabled item").font(Tok.Typography.body).color(t.textSecondary))
                    )

                let tabs: El<A11yProofState> = col()
                    .key("tabs-section")
                    .wFull().gap(4)
                    .child(
                        row()
                            .key("tablist").role(.tabList).label("Views").focusGroup(true).gap(6)
                            .child(
                                el()
                                    .key("tab-day").role(.tab).label("Day").focusable(true)
                                    .focusSelected(s.tab == 0)
                                    .h(28).px(10).center().rounded(6).bg(t.card)
                                    .child(text("Day").font(Tok.Typography.label).color(t.text))
                                    .onClick { state in state.tab = 0 }
                            )
                            .child(
                                el()
                                    .key("tab-week").role(.tab).label("Week")
                                    .focusSelected(s.tab == 1).disabled(true)
                                    .h(28).px(10).center().rounded(6).bg(t.card)
                                    .child(text("Week").font(Tok.Typography.label).color(t.textSecondary))
                            )
                    )
                    .child(
                        col()
                            .key("tabpanel").role("tabpanel").label("Day")
                            .wFull().p(8).rounded(8).bg(t.card)
                            .child(text("Monday").key("panel-day").font(Tok.Typography.body).color(t.text))
                    )

                let tree: El<A11yProofState> = col()
                    .key("files-tree").role(.tree).label("Files").busy(s.busy)
                    .wFull().gap(4).p(8).rounded(8).bg(t.card)
                    .child(
                        row()
                            .key("tree-src").role(.treeItem).label("src").level(1).expanded(true).busy(s.busy)
                            .focusable(true).h(26).px(8).centerY()
                            .child(text("src").font(Tok.Typography.body).color(t.text))
                            .onClick { _ in }
                    )
                    .child(
                        row()
                            .key("tree-main").role(.treeItem).label("main.rs").level(2)
                            .focusSelected(true).focusable(true).h(28).px(8).gap(8).centerY()
                            .onClick { _ in }
                            .child(text("main.rs").font(Tok.Typography.body).color(t.text).grow(1))
                            .child(
                                el()
                                    .key("preview-btn").role(.button).label("Preview").focusable(true)
                                    .h(24).px(8).center().rounded(4).bg(t.controlOff)
                                    .child(text("Preview").font(Tok.Typography.label).color(t.text))
                                    .onClick { state in state.previews += 1 }
                            )
                    )

                let grid: El<A11yProofState> = col()
                    .key("metrics-grid").role(.grid).label("Metrics")
                    .wFull().gap(4).p(8).rounded(8).bg(t.card)
                    .child(
                        row()
                            .key("grid-header").role(.row).wFull().gap(12)
                            .child(row().key("col-metric").role(.columnHeader).label("Metric").h(22).child(text("Metric").font(Tok.Typography.label).color(t.text)))
                            .child(row().key("col-val").role(.columnHeader).label("Value").h(22).child(text("Value").font(Tok.Typography.label).color(t.text)))
                    )
                    .child(
                        row()
                            .key("grid-row-0").role(.row).wFull().gap(12)
                            .child(row().key("cell-name").role(.gridCell).h(22).child(text("Latency").font(Tok.Typography.body).color(t.text)))
                            .child(row().key("cell-val").role(.gridCell).h(22).child(text("12 ms").font(Tok.Typography.body).color(t.text)))
                    )

                let form: El<A11yProofState> = col()
                    .key("settings-form").role(.form).label("Audio settings")
                    .wFull().gap(8).p(8).rounded(8).bg(t.card)
                    .child(
                        row()
                            .key("search-box").role(.search).label("Filter audio").h(24)
                            .child(text("Filter controls").font(Tok.Typography.body).color(t.textSecondary))
                    )
                    .child(
                        el()
                            .key("volume").role(.slider).label("Volume")
                            .rangeValue(s.volume, min: 0.0, max: 100.0)
                            .a11yValue("\(Int(s.volume.rounded()))%")
                            .busy(s.busy).focusable(true)
                            .size(200, 24).rounded(12).bg(t.controlOff)
                    )
                    .child(
                        el()
                            .key("retries").role(.spinbutton).label("Retries")
                            .rangeValue(s.retries, min: 1.0, max: 10.0)
                            .a11yValue("\(Int(s.retries.rounded())) retries")
                            .disabled(s.locked)
                            .size(140, 24).rounded(6).bg(t.controlOff)
                    )

                return col()
                    .wFull().hFull().p(12).gap(8).bg(t.bg)
                    .child(toolbar)
                    .child(menu)
                    .child(tabs)
                    .child(tree)
                    .child(grid)
                    .child(form)
            }
        )
        .args(arguments)
    }

    // MARK: - 2. aria_proof.rs

    struct AriaProofState: Sendable {
        var pending: Bool = true
        var open: Bool = true
        var presses: UInt32 = 0
    }

    static func makeAriaProofApp(arguments: [String] = []) -> App<AriaProofState> {
        App<AriaProofState>(
            title: "ARIA proof",
            size: Vec2(390, 760),
            state: AriaProofState(),
            view: { s, cx in
                let t = Tok.theme(dark: cx.systemDark)
                var root: El<AriaProofState> = col()
                    .wFull().hFull().p(16).gap(12).bg(t.bg)
                    .child(
                        row()
                            .key("pending-save").role(.button).h(36).px(12).centerY().rounded(8).bg(t.card)
                            .focusable(true).ariaDisabled(s.pending)
                            .onClick { state in state.presses += 1 }
                            .child(text(s.pending ? "Saving" : "Save").font(Tok.Typography.label).color(t.text))
                    )
                    .child(
                        row()
                            .key("toggle-pending").role(.button).h(36).px(12).centerY().rounded(8).bg(t.controlOff)
                            .focusable(true)
                            .onClick { state in state.pending.toggle() }
                            .child(text("Toggle pending").font(Tok.Typography.label).color(t.text))
                    )
                    .child(
                        row()
                            .key("tabs").role(.tabList).label("Sections").orientation(.horizontal).gap(8)
                            .child(
                                row()
                                    .key("tab-a").role(.tab).h(32).px(10).centerY().rounded(6).bg(t.card)
                                    .focusable(true).focusSelected(true)
                                    .onClick { _ in }
                                    .child(text("Alpha").font(Tok.Typography.label).color(t.text))
                            )
                    )
                    .child(
                        row()
                            .key("fruit-trigger").role(.button).h(36).px(12).centerY().rounded(8).bg(t.controlOff)
                            .focusable(true).expanded(s.open).hasPopup(.listbox)
                            .controls("fruit-list").owns("fruit-list")
                            .onClick { state in state.open.toggle() }
                            .child(text("Fruit").font(Tok.Typography.label).color(t.text))
                    )
                if s.open {
                    root = root.child(
                        col()
                            .key("fruit-list").role(.listbox).label("Fruit options")
                            .gap(4).p(8).rounded(8).bg(t.card)
                            .multiselectable(true).required(true).orientation(.vertical)
                            .child(
                                row()
                                    .key("opt-apple").role(.option).h(32).px(8).centerY()
                                    .focusable(true).focusSelected(true)
                                    .onClick { _ in }
                                    .child(text("Apple").font(Tok.Typography.body).color(t.text))
                            )
                    )
                }
                return root
            }
        )
        .args(arguments)
    }

    // MARK: - 3. auto_complete_proof.rs

    struct AutoCompleteProofState: Sendable {
        var fruit: TextEdit = TextEdit("Ap")
        var search: TextEdit = TextEdit("")
        var open: Bool = false
        var mode: Int = 0

        var autoComplete: AutoComplete? {
            switch mode % 4 {
            case 0: return .list
            case 1: return .inline
            case 2: return .both
            default: return nil
            }
        }

        var modeLabel: String {
            switch mode % 4 {
            case 0: return "list"
            case 1: return "inline"
            case 2: return "both"
            default: return "none"
            }
        }
    }

    static func makeAutoCompleteProofApp(arguments: [String] = []) -> App<AutoCompleteProofState> {
        App<AutoCompleteProofState>(
            title: "AutoComplete proof",
            size: Vec2(390, 640),
            state: AutoCompleteProofState(),
            view: { s, cx in
                let t = Tok.theme(dark: cx.systemDark)
                func btn(_ key: String, _ labelText: String) -> El<AutoCompleteProofState> {
                    row()
                        .key(key).role(.button).h(32).px(12).centerY().rounded(6).bg(t.controlOff)
                        .focusable(true)
                        .child(text(labelText).font(Tok.Typography.label).color(t.text))
                }

                var combo: El<AutoCompleteProofState> = textInput(key: "fruit-combo", \.fruit)
                    .nowrap()
                    .role(.combobox)
                    .label("Fruit")
                    .placeholder("Type a fruit", color: t.textSecondary)
                    .font(Tok.Typography.body)
                    .color(t.text)
                    .size(220, 32).px(10).rounded(6).bg(t.card)
                    .expanded(s.open).hasPopup(.listbox).controls("fruit-list")
                if let mode = s.autoComplete {
                    combo = combo.autoComplete(mode)
                }

                let search: El<AutoCompleteProofState> = textInput(key: "search-input", \.search)
                    .nowrap()
                    .label("Search items")
                    .placeholder("Filter items", color: t.textSecondary)
                    .font(Tok.Typography.body)
                    .color(t.text)
                    .size(220, 32).px(10).rounded(6).bg(t.card)
                    .autoComplete(.list)
                    .activeDescendant("search-opt-1")

                var root: El<AutoCompleteProofState> = col()
                    .wFull().hFull().p(16).gap(10).bg(t.bg)
                    .child(text("Mode: \(s.modeLabel)").key("mode-text").font(Tok.Typography.label).color(t.text))
                    .child(combo)
                    .child(
                        row().gap(8)
                            .child(btn("toggle-popup", "Toggle popup").onClick { state in state.open.toggle() })
                            .child(btn("cycle-mode", "Cycle mode").onClick { state in state.mode = (state.mode + 1) % 4 })
                            .child(btn("other-btn", "Other").onClick { _ in })
                    )
                    .child(search)
                    .child(
                        col()
                            .key("search-list").role(.listbox).label("Search results")
                            .gap(4).p(6).rounded(6).bg(t.card)
                            .child(
                                el()
                                    .key("search-opt-1").role(.option).label("Apricot").size(200, 26)
                                    .child(text("Apricot").font(Tok.Typography.body).color(t.text))
                            )
                    )

                if s.open {
                    root = root.child(
                        col()
                            .key("fruit-list").role(.listbox).label("Fruit")
                            .p(6).gap(4).rounded(8).bg(t.card)
                            .transition(.none)
                            .anchoredFit("fruit-combo", side: .bottom, align: .start, gap: 4.0)
                            .modal(clickOutside: true) { state in state.open = false }
                            .child(
                                el()
                                    .key("opt-apple").role(.option).label("Apple").focusable(true).size(180, 28)
                                    .onClick { state in
                                        state.fruit = TextEdit("Apple")
                                        state.open = false
                                    }
                                    .child(text("Apple").font(Tok.Typography.body).color(t.text))
                            )
                    )
                }
                return root
            }
        )
        .args(arguments)
    }

    // MARK: - 4. caret_browsing_proof.rs

    static func makeCaretBrowsingProofApp(arguments: [String] = []) -> App<()> {
        App<()>(
            title: "Caret Browsing Proof",
            size: Vec2(390, 320),
            state: (),
            view: { _, cx in
                let t = Tok.theme(dark: cx.systemDark)
                return col()
                    .wFull().hFull().p(16).gap(12).bg(t.bg)
                    .child(
                        col()
                            .key("doc")
                            .label("Caret browsing proof")
                            .w(320).gap(6)
                            .selectionGroup(true)
                            .caretBrowsing(true)
                            .child(text("Alpha beta").key("p1").font(Tok.Typography.body).color(t.text).selectable(true))
                            .child(text("Gamma delta").key("p2").font(Tok.Typography.body).color(t.text).selectable(true))
                    )
            }
        )
        .args(arguments)
    }

    // MARK: - 5. image_proof.rs

    private static let smallSVG = Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="8"><rect width="16" height="8" fill="#2060a0"/></svg>"##.utf8)
    private static let wideSVG = Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="5000" height="1"><rect width="5000" height="1" fill="#2060a0"/></svg>"##.utf8)
    // Embedded 12 × 6 fixtures from examples/web-hello/assets so the WASI
    // reactor can render the custom cursor and test real raster downsampling.
    private static let proofPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAGAQMAAADNIO3CAAAAA1BMVEXQcDAjFUGwAAAAC0lEQVQI12NgQAcAABIAAe+JVKQAAAAASUVORK5CYII=")!
    private static let proofJPEG = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRT/2wBDAQMEBAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBT/wAARCAAGAAwDAREAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFgEBAQEAAAAAAAAAAAAAAAAAAAcI/8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAwDAQACEQMRAD8An7TqKAP/2Q==")!

    struct ImageProofState: Sendable {
        var cache: ImageCache? = nil
        var images: [(String, CachedImage)] = []
    }

    static func makeImageProofApp(scaled: Bool, arguments: [String] = []) -> App<ImageProofState> {
        let cursorImg = CursorImage(png: Array(proofPNG), hot: SIMD2<Float>(1.0, 2.0))
        let app = App<ImageProofState>(
            title: scaled ? "Image scaled proof" : "Image proof",
            size: Vec2(390, 760),
            state: ImageProofState(),
            view: { s, _ in
                var out: El<ImageProofState> = col().wFull().hFull().p(16).gap(8)
                for (name, img) in s.images {
                    out = out.child(
                        el()
                            .key(name).w(120).h(60).pixels(img.pixels)
                            .cursor(.image(cursorImg))
                            .onClick { _ in }
                    )
                }
                let diagCursors: [(String, Cursor)] = [
                    ("resize-ew", .resizeEw),
                    ("resize-ns", .resizeNs),
                    ("resize-nwse", .resizeNwse),
                    ("resize-nesw", .resizeNesw),
                ]
                for (name, cursor) in diagCursors {
                    out = out.child(el().key(name).w(120).h(40).hit().cursor(cursor))
                }
                let oneWayCursors: [(String, Cursor)] = [
                    ("resize-n", .resizeN),
                    ("resize-e", .resizeE),
                    ("resize-s", .resizeS),
                    ("resize-w", .resizeW),
                    ("cursor-alias", .alias),
                    ("cursor-copy", .copy),
                ]
                for (name, cursor) in oneWayCursors {
                    out = out.child(el().key(name).w(120).h(28).hit().cursor(cursor))
                }
                return out
            }
        )
        let handle = app.handle()
        return app
            .setup { waker in
                handle.update { s, _ in
                    let cache = ImageCache(wake: { waker.wake() })
                    s.cache = cache
                    if scaled {
                        s.images = [
                            ("jpeg_scaled", cache.loadScaled(proofJPEG, sizePt: 3.0, scale: 2.0)),
                            ("jpeg_no_upscale", cache.loadScaled(proofJPEG, sizePt: 32.0, scale: 2.0)),
                            ("png_scaled", cache.loadScaled(proofPNG, sizePt: 3.0, scale: 2.0)),
                            ("svg_load", cache.load(smallSVG)),
                            ("svg_wide", cache.load(wideSVG)),
                            ("svg_scaled", cache.loadScaled(smallSVG, sizePt: 32.0, scale: 2.0)),
                        ]
                    } else {
                        s.images = [
                            ("jpeg", cache.load(proofJPEG)),
                            ("png", cache.load(proofPNG)),
                        ]
                    }
                }
            }
            .poll { s, _, _ in
                for (name, image) in s.images { WebHelloReports.image(name, image, scaled: scaled) }
                return false
            }
            .args(arguments)
    }

    // MARK: - 6. input_proof.rs

    struct InputProofState: Sendable {
        var plain = TextEdit("")
        var single = TextEdit("")
        var secret: TextEdit = {
            var e = TextEdit("")
            e.isSecure = true
            return e
        }()
        var submits: UInt32 = 0
        var shortcuts: UInt32 = 0
        var lastWindowVisible: Bool = true
    }

    static func makeInputProofApp(arguments: [String] = []) -> App<InputProofState> {
        let app = App<InputProofState>(
            title: "Input proof",
            size: Vec2(390, 760),
            state: InputProofState(),
            view: { _, _ in
                col()
                    .wFull().hFull().p(16).gap(8)
                    .child(
                        textInput(key: "plain", \.plain).label("Plain")
                            .font(Tok.Typography.body).wFull().h(48)
                            .onSubmit { s, _, _ in s.submits += 1 }
                    )
                    .child(
                        textInput(key: "single", \.single).label("Single line").singleLine()
                            .font(Tok.Typography.body).wFull().h(48)
                            .onSubmit { s, _, _ in s.submits += 1 }
                    )
                    .child(
                        textInput(key: "secret", \.secret).label("Secret").singleLine()
                            .font(Tok.Typography.body).wFull().h(48)
                            .onSubmit { s, _, _ in s.submits += 1 }
                    )
                    .child(
                        el()
                            .key("button").focusable(true).wFull().h(48)
                            .child(text("Button"))
                            .onClick { s in s.submits += 1 }
                    )
            }
        )
        let handle = app.handle()
        return app.poll { s, _, tx in
            s.lastWindowVisible = tx.windowVisible()
            WebHelloReports.input(s, visible: handle.isVisible)
            return false
        }
        .onKey { s, ev, _ in
            if ev.key == .command("k") {
                s.shortcuts += 1
                return true
            }
            return false
        }
        .args(arguments)
    }

    struct InputAuditState: Sendable {
        var zoom: Float = 1.0
        var secondary: UInt32 = 0
        var middle: UInt32 = 0
        var clicks: [(String, Mods)] = []
        var wheels: [WheelEvent] = []
        var keys: [WebHelloReports.KeyDown] = []
        var keyUps: [Key] = []
        var physicalMods: [Mods] = []
        var visible = false
        var drags: [(DragPhase, Bool)] = []
        let scroll = WebHelloReports.Scroll()
        var pinches: [Float] = []
        var focusLost: UInt32 = 0
        var hovered: Bool = false
        var edit = TextEdit("")
    }

    static func makeInputAuditApp(mediaKeys: Bool, zoom: Float = 1, arguments: [String] = []) -> App<InputAuditState> {
        var app = App<InputAuditState>(
            title: "Input audit",
            size: Vec2(450, 600),
            state: InputAuditState(zoom: zoom),
            view: { s, cx in
                cx.zoom(s.zoom)
                WebHelloReports.audit(s, visible: s.visible)
                func button(_ name: String) -> El<InputAuditState> {
                    el().key(name).size(120, 60).onPress { st, tx in st.clicks.append((name, tx.mods)) }
                }
                return col()
                    .wFull().hFull()
                    .onKeyUp { st, ev, _ in st.keyUps.append(ev.key); return true }
                    .child(
                        row().h(60)
                            .child(button("left"))
                            .child(button("right"))
                    )
                    .child(
                        row().h(60)
                            .child(
                                el()
                                    .key("drag").size(120, 60).focusable(true)
                                    .onHoverChange { st, h, _ in st.hovered = h }
                                    .onDrag { st, d, _ in st.drags.append((d.phase, d.cancelled())) }
                                    .onSecondaryPressLocal { st, _, _ in st.secondary += 1 }
                                    .onMiddlePress { st, _ in st.middle += 1 }
                                    .onPhysicalInput { st, ev, _ in
                                        switch ev {
                                        case .modifiers(let mods): st.physicalMods.append(mods)
                                        case .focusLost: st.focusLost += 1
                                        case .key: return false
                                        }
                                        return true
                                    }
                            )
                            .child(
                                el()
                                    .key("wheel").size(120, 60).hit()
                                    .onWheel { st, ev, _ in st.wheels.append(ev); return true }
                                    .onMagnify { st, ev, _ in st.pinches.append(ev.delta); return true }
                            )
                    )
                    .child(
                        el().key("scroller").size(240, 100).scrollXY()
                            .onScrollOffset(s.scroll.record)
                            .child(el().size(1200, 1200))
                    )
                    .child(
                        textInput(key: "field", \.edit).label("Field")
                            .font(Tok.Typography.body).size(240, 48)
                    )
            }
        )
        .onKey { s, ev, tx in
            s.keys.append(WebHelloReports.KeyDown(ev, tx))
            return true
        }
        .args(arguments)
        if mediaKeys { app = app.mediaKeys(true) }
        let handle = app.handle()
        return app.poll { s, _, _ in
            s.visible = handle.isVisible
            WebHelloReports.audit(s, visible: s.visible)
            return false
        }
    }

    struct KeyboardResizeState: Sendable {
        var secret: TextEdit = {
            var e = TextEdit("")
            e.isSecure = true
            return e
        }()
        var bottom = TextEdit("")
        var readOnly = TextEdit("Read only")
        var dismisses: UInt32 = 0
        var shiftedClicks: UInt32 = 0
        var secretBlurs: UInt32 = 0
        var bottomBlurs: UInt32 = 0
    }

    static func makeKeyboardResizeApp(arguments: [String] = []) -> App<KeyboardResizeState> {
        App<KeyboardResizeState>(
            title: "Keyboard resize proof",
            size: Vec2(390, 699),
            state: KeyboardResizeState(),
            view: { s, _ in
                WebHelloReports.keyboard(s)
                let header: El<KeyboardResizeState> = row().wFull().h(56).p(8).gap(8)
                    .child(
                        el()
                            .key("dismiss").focusable(true).size(110, 40)
                            .child(text("Dismiss"))
                            .onClick { s in s.dismisses += 1 }
                    )
                    .child(
                        textInput(key: "readonly", \.readOnly).label("Read only")
                            .font(Tok.Typography.body).size(220, 40).readOnly(true)
                    )
                let secretInput: El<KeyboardResizeState> = textInput(key: "secret", \.secret)
                    .label("Secret").singleLine()
                    .font(Tok.Typography.body).wFull().h(48).shrink(1).minH(0)
                    .onFocusChange { s, focused, _ in if !focused { s.secretBlurs += 1 } }
                let shiftedBtn: El<KeyboardResizeState> = el()
                    .key("shifted-btn").focusable(true).wFull().h(48)
                    .child(text("Shifted action"))
                    .onClick { s in s.shiftedClicks += 1 }
                let middle: El<KeyboardResizeState> = col().wFull().grow(1).minH(0).p(16)
                    .child(el().wFull().h(180))
                    .child(secretInput)
                    .child(el().wFull().grow(1).minH(0))
                    .child(shiftedBtn)
                let bottomInput: El<KeyboardResizeState> = textInput(key: "bottom", \.bottom)
                    .label("Bottom").singleLine()
                    .font(Tok.Typography.body).wFull().h(48)
                    .onFocusChange { s, focused, _ in if !focused { s.bottomBlurs += 1 } }
                let footer: El<KeyboardResizeState> = col().wFull().h(200).p(16)
                    .child(bottomInput)
                return col().wFull().hFull().child(header).child(middle).child(footer)
            }
        )
        .poll { s, _, _ in
            WebHelloReports.keyboard(s)
            return false
        }
        .args(arguments)
    }

    // MARK: - 7. pointer_lock_proof.rs

    struct PointerLockProofState: Sendable {
        var enabled: Bool = true
        var yaw: Float = 0.0
        var pitch: Float = 0.0
        var samples: Int = 0
        var resets: Int = 0
        var clicks: Int = 0
    }

    static func makePointerLockProofApp(arguments: [String] = []) -> App<PointerLockProofState> {
        App<PointerLockProofState>(
            title: "Pointer Lock Proof",
            size: Vec2(400, 260),
            state: PointerLockProofState(),
            view: { s, cx in
                let t = Tok.theme(dark: cx.systemDark)
                let accent = Tok.accent(0, dark: cx.systemDark)
                let locked = cx.pointerLocked()

                let status: String = if locked {
                    "Pointer locked · Move mouse to look · Press Esc to release"
                } else if s.enabled {
                    "Click viewport to capture pointer · Press Esc to release"
                } else {
                    "Pointer lock disabled · Re-enable to capture"
                }

                let rx = min(max(180.0 + min(max(s.yaw, -150.0), 150.0), 16.0), 344.0)
                let ry = min(max(90.0 + min(max(s.pitch, -70.0), 70.0), 16.0), 164.0)

                let hudReset: El<PointerLockProofState> = row()
                    .key("hud-reset")
                    .absolute(x: 12, y: 12)
                    .h(26).px(10).center().rounded(Tok.Radius.sm)
                    .bg(t.controlOff).hover(t.hover)
                    .role(.button).label("Reset camera").focusable(true)
                    .onClick { state in
                        state.yaw = 0
                        state.pitch = 0
                        state.samples = 0
                        state.resets += 1
                    }
                    .child(text("Reset HUD").font(Tok.Typography.label).color(t.text))

                let reticle: El<PointerLockProofState> = el()
                    .key("reticle")
                    .absolute(x: rx - 8.0, y: ry - 8.0)
                    .size(16, 16).rounded(8)
                    .bg(locked ? accent : t.textSecondary)

                var viewport: El<PointerLockProofState> = col()
                    .key("look-viewport")
                    .size(360, 180).center().gap(6).rounded(Tok.Radius.md)
                    .bg(t.card)
                    .border(locked ? 1.5 : 1.0, locked ? accent : t.cardBorder)
                    .onClick { state in state.clicks += 1 }
                    .child(
                        text(String(format: "yaw %.1f · pitch %.1f", s.yaw, s.pitch))
                            .key("look-readout").font(Tok.Typography.title).color(t.text)
                    )
                    .child(
                        text(status)
                            .key("look-hint").font(Tok.Typography.label)
                            .color(locked ? accent : t.textSecondary)
                    )
                    .child(reticle)
                    .child(hudReset)

                if s.enabled {
                    viewport = viewport.pointerLock { state, delta, _ in
                        state.yaw += delta.x
                        state.pitch = min(max(state.pitch + delta.y, -70.0), 70.0)
                        state.samples += 1
                    }
                }

                let toggle: El<PointerLockProofState> = row()
                    .key("toggle-lock")
                    .h(28).px(12).center().rounded(Tok.Radius.sm)
                    .bg(s.enabled ? accent : t.controlOff)
                    .role(.button).label("Toggle pointer lock").focusable(true)
                    .onClick { state in state.enabled.toggle() }
                    .child(
                        text(s.enabled ? "Enabled" : "Disabled")
                            .font(Tok.Typography.label)
                            .color(s.enabled ? .white : t.text)
                    )

                let summary = "locked=\(locked) deltas=\(s.samples) presses=\(s.clicks) resets=\(s.resets)"
                return col()
                    .key("pointer-lock-proof")
                    .wFull().hFull().p(16).gap(12).bg(t.bg)
                    .child(viewport)
                    .child(
                        row()
                            .w(360).justifyBetween().centerY()
                            .child(toggle)
                            .child(text(summary).key("lock-summary").font(Tok.Typography.label).color(t.textSecondary))
                    )
            }
        )
        .args(arguments)
    }

    // MARK: - 8. popup_modal_proof.rs

    struct PopupModalProofState: Sendable {
        var menu: Bool = false
        var dialog: Bool = false
        var list: Bool = false
        var anchoredDialog: Bool = false
        var menuClicks: UInt32 = 0
    }

    static func makePopupModalProofApp(arguments: [String] = []) -> App<PopupModalProofState> {
        App<PopupModalProofState>(
            title: "Popup modal proof",
            size: Vec2(390, 640),
            state: PopupModalProofState(),
            view: { s, cx in
                let t = Tok.theme(dark: cx.systemDark)
                func btn(_ key: String, _ labelText: String) -> El<PopupModalProofState> {
                    row()
                        .key(key).role(.button).h(32).px(12).centerY().rounded(6).bg(t.controlOff)
                        .focusable(true)
                        .child(text(labelText).font(Tok.Typography.label).color(t.text))
                }
                var root: El<PopupModalProofState> = col()
                    .wFull().hFull().p(16).gap(10).bg(t.bg)
                    .child(
                        btn("menu-button", "Edit")
                            .expanded(s.menu).hasPopup(.menu).controls("edit-menu")
                            .onClick { state in
                                state.menuClicks += 1
                                state.menu.toggle()
                            }
                    )
                    .child(btn("other-button", "Other").onClick { _ in })
                    .child(
                        btn("open-dialog", "Open dialog")
                            .onClick { state in
                                state.dialog = true
                                state.list = true
                            }
                    )
                    .child(
                        btn("confirm-trigger", "Confirm")
                            .expanded(s.anchoredDialog).hasPopup(.dialog).controls("confirm-dialog")
                            .onClick { state in state.anchoredDialog.toggle() }
                    )

                if s.menu {
                    root = root.child(
                        col()
                            .key("edit-menu").role(.menu).label("Edit").p(6).gap(4).rounded(8).bg(t.card)
                            .transition(.none)
                            .anchoredFit("menu-button", side: .bottom, align: .start, gap: 4.0)
                            .modal(clickOutside: true) { state in state.menu = false }
                            .child(
                                el()
                                    .key("mi-copy").role(.menuItem).label("Copy").focusable(true).size(120, 28)
                                    .onClick { state in state.menu = false }
                                    .child(text("Copy").font(Tok.Typography.body).color(t.text))
                            )
                    )
                }

                if s.dialog {
                    let fruit: El<PopupModalProofState> = row()
                        .key("fruit-trigger").role(.combobox).label("Fruit")
                        .h(32).px(12).centerY().rounded(6).bg(t.controlOff).focusable(true)
                        .expanded(s.list).hasPopup(.listbox).controls("fruit-list")
                        .onClick { state in state.list.toggle() }
                        .child(text("Fruit").font(Tok.Typography.label).color(t.text))

                    root = root.child(
                        col()
                            .key("settings-dialog").role(.dialog).label("Settings")
                            .p(12).gap(8).rounded(8).bg(t.card)
                            .transition(.none)
                            .absolute(x: 40, y: 140)
                            .modal(clickOutside: true) { state in
                                state.list = false
                                state.dialog = false
                            }
                            .child(fruit)
                            .child(btn("save-btn", "Save").onClick { _ in })
                    )

                    if s.list {
                        root = root.child(
                            col()
                                .key("fruit-list").role(.listbox).label("Fruit")
                                .p(6).gap(4).rounded(8).bg(t.card)
                                .transition(.none)
                                .anchoredFit("fruit-trigger", side: .bottom, align: .start, gap: 4.0)
                                .modal(clickOutside: true) { state in state.list = false }
                                .child(
                                    el()
                                        .key("opt-apple").role(.option).label("Apple").focusable(true).size(120, 28)
                                        .onClick { state in state.list = false }
                                        .child(text("Apple").font(Tok.Typography.body).color(t.text))
                                )
                        )
                    }
                }

                if s.anchoredDialog {
                    root = root.child(
                        col()
                            .key("confirm-dialog").role(.dialog).label("Sure?")
                            .p(12).gap(8).rounded(8).bg(t.card)
                            .transition(.none)
                            .anchoredFit("confirm-trigger", side: .bottom, align: .start, gap: 4.0)
                            .modal(clickOutside: true) { state in state.anchoredDialog = false }
                            .child(btn("confirm-ok", "OK").onClick { state in state.anchoredDialog = false })
                    )
                }
                return root
            }
        )
        .args(arguments)
    }

    // MARK: - 9. rtl_proof.rs

    struct RtlProofState: Sendable {
        var rtl: Bool = true
        var lang: String? = "ar-EG"

        init() {
            RuneLabels.shared.setLocale("ar-EG")
        }
    }

    static func makeRtlProofApp(arguments: [String] = []) -> App<RtlProofState> {
        App<RtlProofState>(
            title: "Rune Web RTL Proof",
            size: Vec2(440, 520),
            state: RtlProofState(),
            view: { s, cx in
                let t = Tok.theme(dark: false)
                let rootDir: Direction = s.rtl ? .rtl : .ltr
                let locale = cx.locale() ?? "none"
                let langs = cx.systemLanguages().joined(separator: ", ")

                let controls: El<RtlProofState> = row()
                    .key("controls").role(.toolbar).label("Direction controls").wFull().gap(8)
                    .child(
                        el()
                            .key("toggle-dir").role(.button).label("Toggle direction").focusable(true)
                            .h(32).px(12).center().rounded(6).bg(t.controlOff)
                            .child(text("Toggle direction").font(Tok.Typography.label).color(t.text))
                            .onClick { state in
                                state.rtl.toggle()
                                state.lang = state.rtl ? "ar-EG" : "en-US"
                                RuneLabels.shared.setLocale(state.lang)
                            }
                    )
                    .child(
                        el()
                            .key("clear-lang").role(.button).label("Clear language").focusable(true)
                            .h(32).px(12).center().rounded(6).bg(t.controlOff)
                            .child(text("Clear language").font(Tok.Typography.label).color(t.text))
                            .onClick { state in
                                state.lang = nil
                                RuneLabels.shared.setLocale(nil)
                            }
                    )

                let ltrIsland: El<RtlProofState> = col()
                    .key("ltr-wrapper").dir(.ltr).wFull().p(8).rounded(8).bg(t.card).gap(4)
                    .child(text("README.md").key("ltr-file").textAlign(.leading).font(Tok.Typography.body).color(t.text))
                    .child(
                        row()
                            .key("ltr-bar").role(.toolbar).label("File actions").gap(8)
                            .child(
                                el()
                                    .key("open-btn").role(.button).label("Open")
                                    .h(28).px(10).center().rounded(6).bg(t.controlOff)
                                    .child(text("Open").font(Tok.Typography.label).color(t.text))
                                    .onClick { _ in }
                            )
                            .child(text("إرسال").key("inner-rtl").dir(.rtl).font(Tok.Typography.body).color(t.text))
                    )

                return col()
                    .dir(rootDir)
                    .wFull().hFull().p(16).gap(10).bg(t.bg)
                    .child(text("واجهة عربية").key("rtl-heading").role(.heading).level(1).textAlign(.leading).font(Tok.Typography.title).color(t.text))
                    .child(text("افتح README.md الآن").key("rtl-start").textAlign(.leading).font(Tok.Typography.body).color(t.text))
                    .child(text("محاذاة النهاية").key("rtl-end").textAlign(.trailing).font(Tok.Typography.body).color(t.textSecondary))
                    .child(text("Auto Latin text").key("auto-latin").dir(.auto).font(Tok.Typography.body).color(t.text))
                    .child(ltrIsland)
                    .child(text("locale:\(locale) | langs:\(langs)").key("locale-readout").dir(.ltr).font(Tok.Typography.body).color(t.textSecondary))
                    .child(controls)
            }
        )
        .args(arguments)
    }

    // MARK: - 10. textbox_mirror_proof.rs

    struct TextboxMirrorProofState: Sendable {
        var name = TextEdit("Ada")
        var reason = TextEdit("Line 1\nLine 2")
        var secret: TextEdit = {
            var e = TextEdit("hunter2secret")
            e.isSecure = true
            return e
        }()
        var query = TextEdit("")
        var readonly = TextEdit("fixed-token")
        var disabled = TextEdit("locked-value")
        var invalid = TextEdit("bad@")
    }

    static func makeTextboxMirrorProofApp(arguments: [String] = []) -> App<TextboxMirrorProofState> {
        App<TextboxMirrorProofState>(
            title: "Textbox mirror proof",
            size: Vec2(390, 760),
            state: TextboxMirrorProofState(),
            view: { _, _ in
                let phColor = Color.white
                return col()
                    .role(.main).wFull().hFull().p(16).gap(8)
                    .child(
                        textInput(key: "name", \.name).singleLine().label("Name")
                            .placeholder("Your name", color: phColor).required(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "reason", \.reason).label("Reason")
                            .placeholder("Explain why", color: phColor)
                            .font(Tok.Typography.body).w(320).h(72)
                    )
                    .child(
                        textInput(key: "secret", \.secret).singleLine().label("Password")
                            .placeholder("Enter password", color: phColor).required(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "query", \.query).singleLine()
                            .placeholder("Search query", color: phColor)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "readonly", \.readonly).singleLine().label("Token")
                            .readOnly(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "disabled", \.disabled).singleLine().label("Locked")
                            .disabled(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "invalid", \.invalid).singleLine().label("Email")
                            .invalid(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        el()
                            .key("blur-btn").role(.button).focusable(true).w(160).h(36)
                            .child(text("Done"))
                            .onClick { _ in }
                    )
            }
        )
        .poll { s, _, _ in
            WebHelloReports.mirror(s)
            return false
        }
        .args(arguments)
    }
}
