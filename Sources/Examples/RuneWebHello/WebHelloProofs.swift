import Foundation
import Rune

/// Port of all 10 browser regression proof modules in `examples/web-hello/src/`:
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
        case "rtl-proof":
            try makeRtlProofApp(arguments: arguments).run()
        case "textbox-mirror-proof":
            try makeTextboxMirrorProofApp(arguments: arguments).run()
        default:
            RuneStandardIO.error("unknown web-hello proof '\(name)'; available: \(allNames.joined(separator: ", "))\n")
            Foundation.exit(2)
        }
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
    // Minimal 1x1 blue PNG for cursor & decode fixture.
    private static let tinyPNG: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
        0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x20, 0x60, 0xF8, 0xCF,
        0x00, 0x00, 0x01, 0x22, 0x00, 0xC3, 0xC4, 0x52, 0xC7, 0xD2, 0x00, 0x00,
        0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]

    struct ImageProofState: Sendable {
        var cache: ImageCache? = nil
        var images: [(String, CachedImage)] = []
    }

    static func makeImageProofApp(scaled: Bool, arguments: [String] = []) -> App<ImageProofState> {
        let cursorImg = CursorImage(png: tinyPNG, hot: SIMD2<Float>(1.0, 2.0))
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
                            ("png_scaled", cache.loadScaled(Data(tinyPNG), sizePt: 3.0, scale: 2.0)),
                            ("svg_load", cache.load(smallSVG)),
                            ("svg_wide", cache.load(wideSVG)),
                            ("svg_scaled", cache.loadScaled(smallSVG, sizePt: 32.0, scale: 2.0)),
                        ]
                    } else {
                        s.images = [
                            ("png", cache.load(Data(tinyPNG))),
                        ]
                    }
                }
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
        App<InputProofState>(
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
                        textInput(key: "single", \.single).label("Single line").nowrap()
                            .font(Tok.Typography.body).wFull().h(48)
                            .onSubmit { s, _, _ in s.submits += 1 }
                    )
                    .child(
                        textInput(key: "secret", \.secret).label("Secret").nowrap()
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
        .poll { s, _, tx in
            s.lastWindowVisible = tx.windowVisible()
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
        var wheelCount: Int = 0
        var pinches: [Float] = []
        var focusLost: UInt32 = 0
        var hovered: Bool = false
        var edit = TextEdit("")
    }

    static func makeInputAuditApp(mediaKeys: Bool, arguments: [String] = []) -> App<InputAuditState> {
        var app = App<InputAuditState>(
            title: "Input audit",
            size: Vec2(450, 600),
            state: InputAuditState(),
            view: { s, cx in
                cx.zoom(s.zoom)
                return col()
                    .wFull().hFull()
                    .child(
                        row().h(60)
                            .child(el().key("left").size(120, 60).onClick { _ in })
                            .child(el().key("right").size(120, 60).onClick { _ in })
                    )
                    .child(
                        row().h(60)
                            .child(
                                el()
                                    .key("drag").size(120, 60).focusable(true)
                                    .onHoverChange { st, h, _ in st.hovered = h }
                                    .onSecondaryPressLocal { st, _, _ in st.secondary += 1 }
                                    .onMiddlePress { st, _ in st.middle += 1 }
                                    .onPhysicalInput { st, ev, _ in
                                        if case .focusLost = ev { st.focusLost += 1; return true }
                                        return false
                                    }
                            )
                            .child(
                                el()
                                    .key("wheel").size(120, 60).hit()
                                    .onWheel { st, _, _ in st.wheelCount += 1; return true }
                                    .onMagnify { st, ev, _ in st.pinches.append(ev.delta); return true }
                            )
                    )
                    .child(
                        el().key("scroller").size(240, 100).scrollXY()
                            .child(el().size(1200, 1200))
                    )
                    .child(
                        textInput(key: "field", \.edit).label("Field")
                            .font(Tok.Typography.body).size(240, 48)
                    )
            }
        )
        .args(arguments)
        if mediaKeys {
            app = app.mediaKeys(true)
        }
        return app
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
            view: { _, _ in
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
                    .label("Secret").nowrap()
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
                    .label("Bottom").nowrap()
                    .font(Tok.Typography.body).wFull().h(48)
                    .onFocusChange { s, focused, _ in if !focused { s.bottomBlurs += 1 } }
                let footer: El<KeyboardResizeState> = col().wFull().h(200).p(16)
                    .child(bottomInput)
                return col().wFull().hFull().child(header).child(middle).child(footer)
            }
        )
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
                        textInput(key: "name", \.name).nowrap().label("Name")
                            .placeholder("Your name", color: phColor).required(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "reason", \.reason).label("Reason")
                            .placeholder("Explain why", color: phColor)
                            .font(Tok.Typography.body).w(320).h(72)
                    )
                    .child(
                        textInput(key: "secret", \.secret).nowrap().label("Password")
                            .placeholder("Enter password", color: phColor).required(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "query", \.query).nowrap()
                            .placeholder("Search query", color: phColor)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "readonly", \.readonly).nowrap().label("Token")
                            .readOnly(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "disabled", \.disabled).nowrap().label("Locked")
                            .disabled(true)
                            .font(Tok.Typography.body).w(320).h(40)
                    )
                    .child(
                        textInput(key: "invalid", \.invalid).nowrap().label("Email")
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
        .args(arguments)
    }
}
