import Testing
import Rune
import RuneKit
import RuneKnobs
@testable import RuneKitGalleryScene

@MainActor
@Suite("Kit gallery shortcuts, sliders and theme", .serialized)
struct GalleryShortcutControlsTests {
    private func selected(_ story: String, explorer: Bool = false) -> GalleryState {
        var state = GalleryState(reduced: true)
        state.explorer = explorer
        applyStorySetup(&state, storyId: story)
        return state
    }

    private func render(_ story: String, dark: Bool = true) -> Runtime<GalleryState> {
        let rt = Runtime(state: selected(story), viewport: Vec2(840, 720), pixelScale: 1,
                         systemDark: dark, view: galleryView)
        _ = rt.frame(at: 0)
        return rt
    }

    private func descendants(_ rt: Runtime<GalleryState>, of key: String) throws -> [String] {
        let path = rt.element(byKey: key)?.path
        let prefix = try #require(path) + "/"
        return rt.elements().filter { !$0.exiting && $0.path.hasPrefix(prefix) }.compactMap(\.key)
    }

    @Test(arguments: [false, true])
    func shortcutsToggleInTheRunningGallery(explorer: Bool) throws {
        let story = "rune-markdown--shortcuts"
        let initial = selected(story, explorer: explorer)
        let app = RuneKitGalleryScene.buildApp().initState { initial }
        let rt = app.headlessRuntime(size: Vec2(1200, 780), processEnvironment: [:])
        _ = rt.frame(at: 0)
        func labels() -> [String] {
            rt.elements().filter { !$0.exiting && $0.path.contains("/@sc0/@k") }.compactMap(\.text)
        }
        #expect(labels() == ["⌥", "⌘", "K"])
        let width = rt.element(byKey: "md-shortcuts")?.rect[2]
        #expect(width == 492)
        let toggle = KeyEvent(key: .command("k"), mods: Mods(shift: true, ctrl: true))
        let opened = rt.keyDown(toggle, at: 0.1)
        #expect(opened)
        _ = rt.frame(at: 0.11)
        let option = "knob-Shortcut spans-opt-1"
        let codeLabel = rt.element(byKey: option)?.label
        #expect(codeLabel == "Code")
        try rt.tryClick(option)
        #expect(labels().isEmpty)
        try rt.tryClick("knob-Shortcut spans-opt-0")
        #expect(labels() == ["⌥", "⌘", "K"])
        try rt.tryClick(option)
        let closed = rt.keyDown(KeyEvent(key: .escape), at: 1)
        #expect(closed)
        _ = rt.frame(at: 1.1)
        let panelOpen = rt.state.knobs.open
        #expect(!panelOpen)
        #expect(labels().isEmpty)
        _ = rt.keyDown(toggle, at: 1.2)
        rt.update(at: 1.3) { state, _ in applyStorySetup(&state, storyId: story) }
        _ = rt.frame(at: 1.4)
        let reseeded = rt.state.knobs.open
        #expect(!reseeded)
        #expect(labels() == ["⌥", "⌘", "K"])
    }

    @Test func escapeClosesTheTopmostPanelBeforeTheSwiftOverlay() {
        var state = selected("ui-dialog--basic")
        state.knobs.show()
        var tx = Tx()
        let escape = KeyEvent(key: .escape)
        let first = galleryHandleKey(&state, escape, &tx)
        #expect(first && !state.knobs.open && state.open == "dialog")
        let next = galleryHandleKey(&state, escape, &tx)
        #expect(next && state.open == nil)
        let last = galleryHandleKey(&state, escape, &tx)
        #expect(!last)
    }

    @Test func scrubStepAndBothCancellationPaths() throws {
        let rt = render("rune-slider--basic")
        let scrub = try descendants(rt, of: "slider-scrub")
        #expect(scrub.contains("fill") && !scrub.contains("knob"))
        rt.update(at: 0.01) { _, tx in tx.focus("slider-scrub") }
        _ = rt.frame(at: 0.02)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.03)
        _ = rt.frame(at: 0.04)
        let played = rt.state.values["slider-scrub"]
        #expect(played == 47)
        let displayed = rt.elements().contains { $0.text == "47.0 s" }
        #expect(displayed)

        let rect = rt.element(byKey: "slider-mixed")?.rect
        let bounds = try #require(rect)
        func point(_ fraction: Float) -> Vec2 {
            Vec2(bounds[0] + bounds[2] * fraction, bounds[1] + bounds[3] / 2)
        }
        func value(_ key: String = "slider-mixed") -> Float? { rt.state.values[key] }
        let committed = "slider-mixed-committed"
        #expect(value() == nil && value(committed) == nil)
        rt.pointerDown(at: point(0.2), at: 0.1)
        _ = rt.frame(at: 0.12)
        #expect(value() != nil && value(committed) == nil)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.15)
        _ = rt.frame(at: 0.17)
        #expect(value() == nil && value(committed) == nil)
        let restored = try descendants(rt, of: "slider-mixed")
        #expect(!restored.contains("fill") && !restored.contains("knob"))

        rt.pointerDown(at: point(0.65), at: 0.2)
        rt.pointerUp(at: point(0.65), at: 0.21)
        _ = rt.frame(at: 0.23)
        let prior = try #require(value(committed))
        #expect(value() == prior)
        rt.pointerDown(at: point(0.25), at: 0.3)
        _ = rt.frame(at: 0.32)
        #expect(value() != prior && value(committed) == prior)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.34)
        _ = rt.frame(at: 0.36)
        #expect(value() == prior && value(committed) == prior)
    }

    @Test func allSliderStatesKeepTheExpectedVisuals() throws {
        let rt = render("rune-slider--states")
        let rows = rt.elements().filter { $0.key?.hasPrefix("slider-state-") == true && $0.role == .slider }
        #expect(rows.count == 11)
        for variant in ["knobless", "mixed"] {
            for suffix in ["", "-focus", "-disabled"] {
                let id = "slider-state-\(variant)-\(variant)\(suffix)"
                let row = rows.first { $0.key == id }
                let disabled = try #require(row?.disabled as Bool?)
                #expect(disabled == (suffix == "-disabled"))
                let children = try descendants(rt, of: id)
                #expect(!children.contains("knob"))
                #expect(children.contains("fill") == (variant == "knobless"))
            }
        }
    }

    @Test(arguments: [false, true])
    func increasedContrastTracksTheSystemAndCustomHeadersStayOpaque(dark: Bool) throws {
        let rt = render("rune-slider--basic", dark: dark)
        let base = resolveGalleryKit(rt.state, dark: dark)
        func ink() -> Color? { rt.elements().first { $0.text == "42.0 s" && !$0.exiting }?.textColor }
        #expect(ink() == base.c.textMuted)
        rt.setSystemIncreasedContrast(true)
        _ = rt.frame(at: 0.1)
        #expect(ink() == base.increasedContrast().c.textMuted)
        rt.setSystemIncreasedContrast(false)
        _ = rt.frame(at: 0.2)
        #expect(ink() == base.c.textMuted)
        let diff = render("rune-diff--custom", dark: dark)
        let fill = diff.element(byKey: "custom-hdr-0")?.fill
        #expect(fill == base.c.layer01)
    }

    @Test(arguments: ["rune-table--wide", "rune-table--options"])
    func tableMenuTriggersFillTheirFrameAndAcceptSecondaryClicks(_ story: String) throws {
        let rt = render(story)
        let wide = story == "rune-table--wide"
        let frameKey = wide ? "wide-frame" : "table-frame"
        let triggerKey = wide ? "table-header-menu-trigger" : "table-row-menu-trigger"
        let viewportKey = wide ? "wide-table-viewport" : "log-table-viewport"
        for time in [0.0, 0.1] {
            if time > 0 {
                rt.settleAll()
                _ = rt.frame(at: time)
            }
            let frame = try #require(rt.element(byKey: frameKey))
            let trigger = try #require(rt.element(byKey: triggerKey))
            let viewport = try #require(rt.element(byKey: viewportKey))
            #expect(trigger.visible == frame.visible)
            #expect(viewport.visible[3] > 200)
        }

        let viewport = try #require(rt.element(byKey: viewportKey))
        let content = rt.elements().filter {
            !$0.exiting && $0.path.hasPrefix(viewport.path + "/") &&
                $0.visible[2] > 20 && $0.visible[3] > 20
        }
        let rows = content.filter { $0.role == .row && $0.key != "header" }
        #expect(rows.count >= 3)
        let target = try #require(wide ? content.first { $0.role == .columnHeader } : rows.first)
        let box = target.visible
        let point = Vec2(box[0] + box[2] / 2, box[1] + box[3] / 2)
        rt.secondaryDown(at: point, at: 0.2)
        rt.secondaryUp(at: point, mods: .none, at: 0.21)
        _ = rt.frame(at: 0.22)
        let which = rt.state.tableMenu?.which
        #expect(which == (wide ? "wide" : "options"))
    }

    @Test func browserChoicesApplyOnceAndNavigationPreservesTheQuery() {
        let base = "https://example.org/showcase/subpath/?q=a%23b&theme=LiGhT&kit=NeUtRaL"
        var state = GalleryState(palette: true)
        GalleryExplorer.applyBrowserURL(base + "#%20rune-%6Darkdown--shortcuts%20", to: &state)
        #expect(state.appearance == .light)
        #expect(state.neutral && !state.palette)
        #expect(state.story == "rune-markdown--shortcuts")
        let story = "rune-slider--basic"
        let next = GalleryExplorer.browserURL(base + "#old", selecting: story)
        #expect(next == base + "#" + story)
        #expect(GalleryExplorer.browserURL(base + "#old", selecting: "index") == base)

        GalleryExplorer.applyBrowserURL("https://example.org/?theme=dark&kit=palette#rune-popup-list--composer",
                                        to: &state)
        #expect(state.appearance == .dark && state.palette && !state.neutral)
        #expect(state.open == "popup-list" && state.edits[7].focused)
        GalleryExplorer.applyBrowserURL("https://example.org/?theme=bad&kit=bad#missing", to: &state)
        #expect(state.story == "rune-popup-list--composer" && state.appearance == .dark && state.palette)
        GalleryExplorer.applyBrowserURL("https://example.org/?theme=system&kit=opencode#all", to: &state)
        #expect(state.story == "index" && state.appearance == .system && !state.palette && !state.neutral)
    }

    @Test func inputScenesRequestTheirInitialFocus() {
        #expect(selected("rune-popup-list--composer").edits[7].focused)
        #expect(selected("rune-text--nowrap-input").nowrapCode.focused)
        #expect(selected("rune-text--align-y-input").alignYEdits[0].focused)
        #expect(selected("rune-text-input--read-only").readOnlyEdits[1].focused)
        #expect(selected("rune-textarea--code-keys").edits[11].focused)
        #expect(selected("rune-focus--key-preview").keyPreviewEdit.focused)
    }

    @Test func buttonAndIconStoriesRenderFullSizeAndVariantRanges() throws {
        let labels = ["Neutral", "Danger", "Warning", "Contrast", "Submit", "Ghost",
                      "Ghost muted", "Ghost faint", "Loading"]
        let variants = render("ui-button--variants").elements()
            .filter { $0.role == .button && $0.key?.hasPrefix("bv-") == true }.compactMap(\.label)
        #expect(variants == labels)
        let sizes = render("ui-button--sizes")
        let icons = render("ui-icon-button--sizes")
        for (rt, prefix) in [(sizes, "bs-"), (icons, "ibs-")] {
            let controls = rt.elements().filter { $0.role == .button && $0.key?.hasPrefix(prefix) == true }
            let heights = controls.map { $0.rect[3] }
            #expect(heights.count == 5)
            #expect(heights == heights.sorted() && Set(heights).count == 5)
        }
        let iconVariants = render("ui-icon-button--variants")
        let submitLabel = iconVariants.element(byKey: "ibv-submit")?.label
        #expect(submitLabel == "Send")
        let extraDanger = iconVariants.element(byKey: "ibv-danger")?.role
        #expect(extraDanger == .button)
        let playground = render("ui-button--playground")
        try playground.tryClick("btn-play")
        #expect(playground.state.is("btn-play"))
    }

    @Test func switchesAndCheckboxesKeepNativeLabelsAndToggles() throws {
        let sizes = render("rune-switch--sizes")
        let controls = sizes.elements().filter { $0.role == .switchControl }
        #expect(controls.count == 20)
        for name in ["Mini", "Small", "Regular", "Large", "Extra large"] {
            let checks = controls.filter { $0.label == name }.compactMap(\.checked)
            #expect(checks == [.falseState, .trueState, .falseState, .trueState])
        }
        try sizes.tryClick("size-Large")
        #expect(sizes.state.is("size-Large"))
        let web = render("rune-switch--web")
        let disabled = web.elements().filter { $0.role == .switchControl && $0.disabled }.compactMap(\.label)
        #expect(disabled == ["Disabled off", "Disabled on"])
        try web.tryClick("web-live")
        #expect(web.state.is("web"))
        for (story, key, flag) in [
            ("ui-switch--hidden-label", "sw-hidden", "sw"), ("ui-checkbox--hidden-label", "cb-hidden", "cb"),
        ] {
            let rt = render(story)
            let label = rt.element(byKey: key)?.label
            #expect(label == "Hidden label")
            let visibleText = rt.elements().compactMap(\.text)
            #expect(!visibleText.contains("Hidden label"))
            try rt.tryClick(key)
            #expect(rt.state.is(flag))
        }
        let checkboxes = render("ui-checkbox--states")
        let helper = checkboxes.element(byKey: "cb-d")?.a11yDescription
        #expect(helper == "Helper text")
    }

    @Test func radioGroupsPreserveValueKeysAndUseRealDisabledItems() throws {
        let basic = render("ui-radio--basic")
        let descriptions = basic.elements().filter { $0.role == .radio }.compactMap(\.a11yDescription)
        #expect(descriptions == ["Once per day at 9am.", "Every Monday morning.", "No notifications."])
        try basic.tryClick("freq-weekly")
        #expect(basic.state.pick["freq"] == "weekly")
        let controlled = render("ui-radio--controlled")
        try controlled.tryClick("ctl-never")
        let values = controlled.elements().compactMap(\.text)
        #expect(values.contains("Value: never"))
        let states = render("ui-radio--states")
        let groups = states.elements().filter { $0.role == .radiogroup }.compactMap(\.label)
        #expect(groups == ["Default", "Disabled group", "Disabled item", "Invalid"])
        let disabled = states.elements().filter { $0.role == .radio && $0.disabled }.compactMap(\.label)
        #expect(disabled == ["Option A", "Option B", "Disabled"])
        let help = states.element(byKey: "inv")?.a11yDescription
        #expect(help == "Pick one option.")
        try states.tryClick("inv-b")
        #expect(states.state.pick["inv"] == "b")
    }

    @Test(arguments: ["ui-button--variants", "ui-icon-button--sizes", "ui-switch--appearances",
                      "ui-checkbox--states", "ui-radio--basic", "rune-slider--basic",
                      "rune-markdown--shortcuts"])
    func pointerMovementOverControlsDoesNotRebuildTheGallery(_ story: String) {
        let rt = Runtime(state: selected(story), viewport: Vec2(720, 480), pixelScale: 1,
                         systemDark: true, view: galleryView)
        rt.checkLiveOnly(false)
        for i in 0..<10 { _ = rt.frame(at: Double(i) / 60) }
        let before = rt.commitCount
        func move(_ point: Vec2) {
            let time = rt.currentTime + 1.0 / 60
            rt.pointerMove(to: point, at: time)
            _ = rt.frame(at: time)
        }
        for row in 0..<4 {
            for column in 0..<6 {
                move(Vec2(Float(40 + column * 120), Float(40 + row * 100)))
            }
        }
        move(Vec2(1000, 1000))
        let commits = rt.commitCount - before
        #expect(commits == 0)
    }

    @Test(arguments: [true, false])
    func linkPreviewsFollowTheHoveredOrActivatedLine(hover: Bool) throws {
        let id = hover ? "rune-markdown--link-hover" : "rune-markdown--link-popover"
        let rt = Runtime(state: selected(id), viewport: Vec2(640, 360), pixelScale: 1,
                         systemDark: true, view: galleryView)
        _ = rt.frame(at: 0)
        rt.settleAll()
        let link = rt.element(byKey: "mention:alex")?.rect
        let rect = try #require(link)
        let point = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
        let now = rt.currentTime + 0.02
        if hover {
            rt.pointerMove(to: point, at: now)
        } else {
            rt.pointerDown(at: point, at: now)
            rt.pointerUp(at: point, at: now + 0.01)
        }
        _ = rt.frame(at: now + 0.02)
        rt.settleAll()
        let current = hover ? rt.state.linkHover : rt.state.linkPopover
        let preview = try #require(current)
        #expect(preview.url == "mention:alex")
        #expect(abs(preview.rect[0] - rect[0]) < 0.5 && abs(preview.rect[1] - rect[1]) < 0.5)
        let card = rt.element(byKey: hover ? "link-hover-card" : "link-popover-card")?.rect
        let actual = try #require(card)
        #expect(abs(actual[1] - (preview.rect[1] + preview.rect[3] + 6)) < (hover ? 1.5 : 1))
        if hover {
            rt.pointerLeave(at: rt.currentTime + 0.01)
            _ = rt.frame(at: rt.currentTime + 0.02)
            let closed = rt.state.linkHover == nil
            #expect(closed)
        } else {
            _ = rt.keyDown(KeyEvent(key: .escape), at: rt.currentTime + 0.01)
            _ = rt.frame(at: rt.currentTime + 0.02)
            rt.settleAll()
            let closed = rt.state.linkPopover == nil
            #expect(closed)
            let issue = rt.element(byKey: "ref:2061")?.rect
            let issueRect = try #require(issue)
            rt.update { _, tx in tx.focus("ref:2061", ring: true) }
            _ = rt.frame(at: rt.currentTime + 0.02)
            _ = rt.keyDown(KeyEvent(key: .enter), at: rt.currentTime + 0.01)
            _ = rt.frame(at: rt.currentTime + 0.02)
            let activated = rt.state.linkPopover
            let popup = try #require(activated)
            #expect(popup.url == "ref:2061")
            #expect(abs(popup.rect[0] - issueRect[0]) < 0.5 && abs(popup.rect[1] - issueRect[1]) < 0.5)
        }
    }
}
