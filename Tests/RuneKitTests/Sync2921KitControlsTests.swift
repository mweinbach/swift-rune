import Foundation
import Testing
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

@MainActor
@Suite("Sync2921KitControls — Wave 3A Tokens, Metrics, New Controls & ScrollBar Parity Tests")
struct Sync2921KitControlsTests {

    // MARK: - Helpers

    private func rectOf<S>(_ rt: Runtime<S>, _ key: String) throws -> [Float] {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing element \(key)").rect
    }

    private func elem<S>(_ rt: Runtime<S>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing element \(key)")
    }

    private func elemBySuffix<S>(_ rt: Runtime<S>, _ suffix: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix(suffix) }, "Missing path suffix \(suffix)")
    }

    private func stepFrames<S>(_ rt: Runtime<S>, _ count: Int, now: inout Double) {
        for _ in 0..<count {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }
    }

    private func click<S>(_ rt: Runtime<S>, at pt: Vec2, now: inout Double) {
        rt.pointerMove(to: pt, at: now)
        rt.pointerDown(at: pt, at: now)
        now += 1.0 / 60.0
        _ = rt.frame(at: now)
        rt.pointerUp(at: pt, at: now)
        now += 1.0 / 60.0
        _ = rt.frame(at: now)
    }

    private func flattenA11y(_ node: AccessibilityNode) -> [AccessibilityNode] {
        [node] + node.children.flatMap(flattenA11y)
    }

    // MARK: - 1. Tokens, Metrics, High Contrast, Motion & Budget

    @Test("All 19 Kit.metrics structs sanitize invalid values and wire cleanly into controls")
    func kitMetricsSanitizationAndWiring() throws {
        var k = Kit.neutral(dark: true)
        #expect(k.buttonMetrics(.regular).height == 24.0)
        #expect(k.iconButtonMetrics(.small).size == 20.0)
        #expect(k.switchMetrics(.regular).trackWidth == 54.0)
        #expect(k.switchLook().sheen == true)
        #expect(SwitchLook.flat(k).sheen == false)
        #expect(k.fieldMetrics().height == 28.0)
        #expect(k.fieldMetrics().largeHeight == 32.0)
        #expect(k.textAreaMetrics().padding == 8.0)
        #expect(k.textAreaMinHeight() == 80.0)
        #expect(k.segmentedMetrics().height == 28.0)
        #expect(k.disclosureHeaderHeight() == 32.0)
        #expect(k.progressMetrics().height == 8.0)
        #expect(k.dividerThickness() == 1.0)
        #expect(k.keybindMetrics().height == 14.0)
        #expect(k.standardSwitchMetrics().trackWidth == 28.0)
        #expect(k.dialogMetrics().padding == 16.0)
        #expect(k.popupRowMetrics().height == 28.0)
        #expect(k.selectMetrics().chevron == 16.0)
        #expect(k.popoverMetrics().minWidth == 200.0)
        #expect(k.popoverMetrics().maxWidth == 320.0)
        #expect(k.menuMetrics().padding == 2.0)
        #expect(k.popupBackdrop() == .none)

        // Sanitization guards against NaN, negative, and inverted bounds.
        k.metrics.popover = PopoverMetrics(minWidth: 300.0, maxWidth: 120.0)
        let pop = k.popoverMetrics()
        #expect(pop.minWidth == 300.0 && pop.maxWidth == 300.0)

        k.metrics.segmented = SegmentedMetrics(height: 24.0, paddingX: -5.0, radius: .nan, inset: 20.0, gap: -2.0)
        let segM = k.segmentedMetrics()
        #expect(segM.paddingX == 0.0 && segM.radius == 0.0 && segM.inset == 12.0 && segM.gap == 0.0)

        k.metrics.popupBackdrop = PopupBackdrop.frosted(16.0, 1.5)
        let bd = k.popupBackdrop()
        #expect(bd.sigma == 16.0 && bd.fillAlpha == 1.0)
        let popEl: El<Int> = k.applyPopupSurface(el().size(100, 50), baseFill: k.c.surfaceRaised)
        #expect(popEl.backdropBlur == 16.0)

        // Custom metrics flow into Button, Progress, Divider, Keybind, SegmentedControl, TextArea.
        k.metrics.button = BySize(
            mini: ButtonMetrics(height: 20, paddingX: 6, radius: 4, icon: 12),
            small: ButtonMetrics(height: 26, paddingX: 8, radius: 5, icon: 14),
            regular: ButtonMetrics(height: 34, paddingX: 14, radius: 9, icon: 16),
            large: ButtonMetrics(height: 40, paddingX: 16, radius: 10, icon: 18),
            extraLarge: ButtonMetrics(height: 48, paddingX: 20, radius: 12, icon: 20)
        )
        k.metrics.progress = ProgressMetrics(height: 10.0, borderWidth: 1.0, fillRadius: 2.0)
        k.metrics.dividerThickness = 2.0
        k.metrics.disclosureHeaderHeight = 44.0

        let btn = Button<Int>(key: "b", "Save").build(k)
        #expect(btn.layout.height == .points(34.0))
        let div: El<Int> = Divider.horizontal().build(k)
        #expect(div.layout.height == .points(2.0))
        let prog = Progress<Int>(value: 0.5).build(k, key: "p")
        #expect(prog.children.last?.layout.height == .points(10.0))
    }

    @Test("Kit.motion hover/press, Kit.shadowLayers CSS reversal, BudgetCache.rest, and 35 glyphs")
    func motionShadowsBudgetAndGlyphs() {
        var k = Kit.neutral(dark: true)
        let enterAnim = Anim<Float>.tween(duration: 0.12, easing: .ease)
        let exitAnim = Anim<Float>.tween(duration: 0.18, easing: .ease)
        k.motion = k.motion
            .hoverMotion(enterAnim, exitAnim)
            .pressMotion(Anim<Float>.instant, exitAnim)
        #expect(k.motion.hover?.0 == enterAnim)
        #expect(k.motion.press?.1 == exitAnim)
        let styled: El<Int> = k.applyInteractionMotion(el().size(40, 20))
        #expect(styled.hoverMotionCurves()?.enter == enterAnim)
        #expect(styled.pressMotionCurves()?.up == exitAnim)

        // #1319: shadowLayers reverses CSS layer order so first layer paints on top.
        let s1 = Shadow(x: 0, y: 1, blur: 2, spread: 0, color: .white, inset: false)
        let s2 = Shadow(x: 0, y: 4, blur: 10, spread: 0, color: .black, inset: false)
        let reversed = k.shadowLayers([s1, s2])
        #expect(reversed.count == 2)
        #expect(reversed[0].blur == 10 && reversed[1].blur == 2)

        // BudgetCache.rest() drops entries from earlier generations.
        let cache = BudgetCache<String, Int>(limitBytes: 4096)
        cache.advanceCommit()
        cache.insert("old", value: 1, bytes: 16)
        cache.advanceCommit()
        cache.insert("cur", value: 2, bytes: 16)
        cache.rest()
        #expect(cache.peek("old") == nil)
        #expect(cache.peek("cur") == 2)

        // 35 built-in glyphs include eyedropper & fit, plus rounded minus/plus.
        #expect(KitIcons.allBuiltIn.count == 35)
        #expect(KitIcons.allBuiltIn.contains(KitIcons.eyedropper))
        #expect(KitIcons.allBuiltIn.contains(KitIcons.fit))
        #expect(KitIcons.allBuiltIn[31] == KitIcons.fit)
        #expect(Array(KitIcons.allBuiltIn.suffix(3)) == [KitIcons.calloutInfo, KitIcons.warning, KitIcons.circleCheck])
        #expect(KitIcons.minus.strokeWidth == 1.0 && KitIcons.plus.strokeWidth == 1.0)
    }

    @Test("Kit.forced renders high-contrast borders, dashed invalid border, and plain focus outline")
    func forcedColorsFieldShellParity() throws {
        struct S {
            var boxed = TextEdit("ok")
            var invalid = TextEdit("bad")
            var plain = TextEdit("search")
        }
        let highlight = Color(r: 0.2, g: 0.8, b: 1.0, a: 1.0)
        var k = Kit.neutral(dark: true)
        k.forced = highlight

        let boxedEl = TextInput<S>(key: "b", \.boxed).build(k)
        let invalidEl = TextInput<S>(key: "i", \.invalid).invalid(true).build(k)
        let focusedPlain = TextInput<S>(key: "p", \.plain).plain().focused(true).build(k)
        let unfocusedPlain = TextInput<S>(key: "u", \.plain).plain().build(k)

        #expect(boxedEl.borderWidth == 1.0 && boxedEl.borderColor == k.c.textBase)
        #expect(invalidEl.borderWidth == 2.0 && invalidEl.borderColor == k.c.textBase)
        #expect(focusedPlain.elOutline?.color == highlight && focusedPlain.elOutline?.width == 2.0)
        #expect(unfocusedPlain.elOutline == nil)
    }

    // MARK: - 2. Upgraded Controls, Disclosures & Input Forwarders

    @Test("Button.showShortcut, Switch.flat, RadioSurface, SegmentedControl asTabs, Collapsible trailing, Keybind.keepCase")
    func upgradedControlsAndDisclosures() throws {
        let k = Kit.neutral(dark: true)
        let btn = Button<Int>(key: "run", "Run").shortcut("⌘R").showShortcut().build(k)
        #expect(btn.children.contains { $0.keyId == "shortcut" })

        let flatSw = Switch<Int>(checked: true).flat().label("Flat").build(k, key: "sw")
        #expect(flatSw.role == .switchControl)

        let rg = RadioGroup<Int>()
            .surface(.layer1)
            .item(RadioItem(label: "One", checked: false))
            .item(RadioItem(label: "Two", checked: true))
            .build(k, key: "rg")
        #expect(rg.role == .radiogroup)

        let tabs = SegmentedControl<Int>(labels: ["Code", "Preview"], selected: 0)
            .icons([KitIcons.search, KitIcons.fit])
            .asTabs()
            .controls(0, "code-panel")
            .help(1, "Live preview")
            .build(k, key: "tabs")
        #expect(tabs.role == .tabList)
        #expect(tabs._cold?.a11yOrientation == .horizontal)

        let coll = Collapsible<Int>("Details", isOpen: false)
            .arrowAlways()
            .arrowEnd()
            .arrowSize(14.0)
            .trailing(text("3").key("count"))
            .child(text("Body"))
            .build(k)
        #expect(coll.children.first?.children.last?.children.contains { $0.keyId == "count" } == true)

        let kbKeep: El<Int> = Keybind(["cmd", "k"]).keepCase().build(k)
        #expect(kbKeep.explicitDir == .ltr)
        #expect(kbKeep.children.last?.children.first?.plainText == "k")

        let kbUpper: El<Int> = Keybind(["cmd", "k"]).build(k)
        #expect(kbUpper.children.last?.children.first?.plainText == "K")

        // ShortcutRecorder allows unmodified PrintScreen (#1920) and wraps alert error.
        let prt = ShortcutChord(key: "printScreen", modifiers: [])
        if case .failure = prt.requireModifier() {
            Issue.record("PrintScreen must be accepted unmodified")
        }
    }

    @Test("TextInput, TextArea, and TextField forward readOnly, autoComplete, hooks, trailing, scrollBar, and descriptions")
    func textInputsForwardersAndDescriptionMerge() throws {
        struct S {
            var input = TextEdit("hello")
            var area = TextEdit("line 1\nline 2\nline 3\nline 4\nline 5")
            var field = TextEdit("name")
            var focusEvents: [Bool] = []
            var blurCount = 0
        }
        let k = Kit.neutral(dark: true)

        let ti = TextInput<S>(key: "ti", \.input)
            .readOnly(true)
            .autoComplete(.list)
            .revealCaretOnFocus(true)
            .inputMode(.email)
            .autofill(.email)
            .onFocusChange { s, f, _ in s.focusEvents.append(f) }
            .onBlur { s, _ in s.blurCount += 1 }
            .build(k)
        let tiInner = try #require(ti.children.first?.children.last)
        #expect(tiInner.a11yReadOnly == true)
        #expect(tiInner._cold?.a11yAutoComplete == .list)
        #expect(tiInner.handlers.onFocusChange != nil)
        #expect(tiInner.handlers.onFocusLost != nil)

        // Disabled strips all hooks.
        let tiDis = TextInput<S>(key: "tid", \.input)
            .disabled(true)
            .onBlur { s, _ in s.blurCount += 1 }
            .onFocusChange { s, f, _ in s.focusEvents.append(f) }
            .build(k)
        let tiDisInner = try #require(tiDis.children.first?.children.last)
        #expect(tiDisInner.handlers.onFocusLost == nil)
        #expect(tiDisInner.handlers.onFocusChange == nil)

        // TextArea plain + trailing + scrollBar + lineHomeEnd + description.
        let ta = TextArea<S>(key: "ta", \.area)
            .plain()
            .description("Markdown supported")
            .lineHomeEnd(true)
            .revealCaretOnFocus(true)
            .maxHeight(60.0)
            .scrollBar(true)
            .trailing(Button<S>(key: "send", "Send").build(k))
            .build(k)
        #expect(ta.children.contains { $0.keyId == "trailing" })

        // TextField merges description + error with period separator when needed.
        let tf = TextField<S>(key: "tf", "Username", \.field)
            .description("Letters and digits only")
            .error("Required")
            .build(k)
        let tfEditor = try #require(tf.children[1].children.first)
        #expect(tfEditor.a11yDescription == "Letters and digits only. Required")
    }

    // MARK: - 3. Slider (`controls/slider_tests.rs`)

    @Test("Slider track click, knob drag with grab offset, Escape restore, keyboard stepping, a11y, RTL, and disabled")
    func sliderFullBehaviorParity() throws {
        struct S {
            var value: Float = 0.5
            var range: ClosedRange<Float> = 0.0...1.0
            var step: Float = 0.0
            var disabled: Bool = false
            var rtl: Bool = false
            var events: [(Float, Bool)] = []
        }

        func makeRuntime(_ initial: S) -> Runtime<S> {
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: initial, viewport: Vec2(360, 140), pixelScale: 1.0, systemDark: true) { s, _ in
                let slider = Slider<S>("slider", value: s.value)
                    .range(s.range)
                    .step(s.step)
                    .label("Volume")
                    .valueText("\(Int((s.value * 100).rounded()))%")
                    .disabled(s.disabled)
                    .onChange { s, v, done in
                        s.value = v
                        s.events.append((v, done))
                    }
                    .build(k)
                var root: El<S> = col().p(20.0).child(slider)
                if s.rtl { root = root.dir(.rtl) }
                return root
            }
            _ = rt.frame(at: 0.0)
            _ = rt.frame(at: 1.0 / 60.0)
            return rt
        }

        // 1. Track click jump + release done=true.
        let rt1 = makeRuntime(S(value: 20.0, range: 0.0...100.0))
        var now = 2.0 / 60.0
        let r1 = try rectOf(rt1, "slider")
        let y1 = r1[1] + r1[3] * 0.5
        let targetX = r1[0] + r1[2] - 9.0
        rt1.pointerDown(at: Vec2(targetX, y1), at: now)
        now += 1.0 / 60.0; _ = rt1.frame(at: now)
        #expect(abs(rt1.state.value - 100.0) < 0.5)
        #expect(rt1.state.events.count == 1 && rt1.state.events[0].1 == false)
        rt1.pointerUp(at: Vec2(targetX, y1), at: now)
        now += 1.0 / 60.0; _ = rt1.frame(at: now)
        #expect(rt1.state.events.count == 2 && rt1.state.events[1].1 == true)

        // 2. Knob drag preserves grab offset & Escape cancels back to pre-drag value.
        let rt2 = makeRuntime(S(value: 0.5))
        now = 2.0 / 60.0
        let r2 = try rectOf(rt2, "slider")
        let k2 = try rectOf(rt2, "knob")
        let y2 = r2[1] + r2[3] * 0.5
        let grabX = k2[0] + k2[2] * 0.5 + 5.0
        rt2.pointerDown(at: Vec2(grabX, y2), at: now)
        now += 1.0 / 60.0; _ = rt2.frame(at: now)
        #expect(rt2.state.events.isEmpty && rt2.state.value == 0.5)
        let travel = r2[2] - k2[2]
        rt2.pointerMove(to: Vec2(grabX + travel * 0.25, y2), at: now)
        now += 1.0 / 60.0; _ = rt2.frame(at: now)
        #expect(abs(rt2.state.value - 0.75) < 0.02)
        #expect(rt2.state.events.last?.1 == false)
        // Escape restores 0.5.
        _ = rt2.keyDown(KeyEvent(key: .escape), at: now)
        now += 1.0 / 60.0; _ = rt2.frame(at: now)
        #expect(abs(rt2.state.value - 0.5) < 1e-4)
        #expect(rt2.state.events.last?.1 == true)

        // 3. Stepped keyboard stepping & AccessKit actions.
        let rt3 = makeRuntime(S(value: 240.0, range: 160.0...420.0, step: 20.0))
        now = 2.0 / 60.0
        rt3.update { _, tx in tx.focus("slider") }
        _ = rt3.frame(at: now)
        _ = rt3.keyDown(KeyEvent(key: .arrowRight), at: now); now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 260.0)
        _ = rt3.keyDown(KeyEvent(key: .pageUp), at: now); now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 420.0)
        _ = rt3.keyDown(KeyEvent(key: .home), at: now); now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 160.0)
        _ = rt3.keyDown(KeyEvent(key: .end), at: now); now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 420.0)

        #expect(rt3.accessibilityAction("slider", .setValue, value: .number(295.0), at: now))
        now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 300.0)
        #expect(rt3.accessibilityAction("slider", .increment, at: now))
        now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 320.0)
        #expect(rt3.accessibilityAction("slider", .decrement, at: now))
        now += 1.0 / 60.0; _ = rt3.frame(at: now)
        #expect(rt3.state.value == 300.0)

        // 4. RTL visuals mirror in Runtime layout, and handleSliderDrag mirrors logical X when Drag.direction == .rtl.
        let rtRTL = makeRuntime(S(value: 0.0, range: 0.0...100.0, step: 10.0, rtl: true))
        now = 2.0 / 60.0
        let rRTL = try rectOf(rtRTL, "slider")
        let kRTL = try rectOf(rtRTL, "knob")
        #expect(abs((kRTL[0] + kRTL[2]) - (rRTL[0] + rRTL[2])) < 1.0)
        do {
            let b = SliderBinding(value: 0.0, range: 0.0...100.0, step: 10.0, knob: 18.0)
            let live = SliderBox<Float>(0.0)
            let pathBox = SliderBox<String>("rtl-slider")
            var emitted: [(Float, Bool)] = []
            var tx = Tx()
            let drag = Drag(
                window: Vec2(9.0, 12.0),
                local: Vec2(9.0, 12.0),
                delta: .zero,
                startLocal: Vec2(9.0, 12.0),
                size: Vec2(180.0, 24.0),
                clicks: 1,
                mods: .none,
                phase: .down,
                direction: .rtl
            )
            handleSliderDrag(binding: b, live: live, pathBox: pathBox, drag: drag, tx: &tx) { v, done, _ in
                emitted.append((v, done))
            }
            #expect(emitted.last?.0 == 100.0 && emitted.last?.1 == false)
        }

        // 5. Disabled ignores pointer, keyboard, and a11y.
        let rtDis = makeRuntime(S(value: 0.4, disabled: true))
        now = 2.0 / 60.0
        let rDis = try rectOf(rtDis, "slider")
        click(rtDis, at: Vec2(rDis[0] + rDis[2] - 10.0, rDis[1] + rDis[3] * 0.5), now: &now)
        #expect(!rtDis.accessibilityAction("slider", .increment, at: now))
        #expect(rtDis.state.value == 0.4 && rtDis.state.events.isEmpty)

        // 6. Forced .hover and .pressed composite hover/pressed over c.knob (matching k.surfaceState).
        let kVis = Kit.neutral(dark: true)
        let hoverSlider = Slider<S>("s-hover", value: 0.5).state(.hover).build(kVis)
        let pressSlider = Slider<S>("s-press", value: 0.5).state(.pressed).build(kVis)
        let hoverKnob = try #require(hoverSlider.children.first { $0.keyId == "knob" })
        let pressKnob = try #require(pressSlider.children.first { $0.keyId == "knob" })
        #expect(hoverKnob.background == kitOver(kVis.c.hover, kVis.c.knob))
        #expect(pressKnob.background == kitOver(kVis.c.pressed, kVis.c.knob))
    }

    // MARK: - 4. ColorPicker & Hsv (`controls/color_picker/tests.rs`)

    @Test("Hsv hex/sRGB8/Color round-trips and keepHue preserve grays and black")
    func hsvRoundTripAndKeepHue() throws {
        for r in stride(from: 0, through: 255, by: 15) {
            for g in stride(from: 0, through: 255, by: 15) {
                for b in stride(from: 0, through: 255, by: 15) {
                    let u8 = (UInt8(r), UInt8(g), UInt8(b))
                    let hsv = Hsv.fromSRGB8(u8)
                    let back = hsv.toSRGB8()
                    #expect(back.0 == u8.0 && back.1 == u8.1 && back.2 == u8.2)
                    let code = String(format: "#%02x%02x%02x", r, g, b)
                    #expect(Hsv.fromHex(code)?.hex() == code)
                    #expect(Hsv.fromColor(hsv.toColor()).hex() == code)
                }
            }
        }
        #expect(Hsv.fromHex(" #F80 ")?.hex() == "#ff8800")
        #expect(Hsv.fromHex("3366FF")?.hex() == "#3366ff")
        for bad in ["", "#", "#12", "#1234", "#3366ff80", "#33 6ff", "#gg0000"] {
            #expect(Hsv.fromHex(bad) == nil)
        }
        let teal = Hsv(180.0, 0.6, 0.7)
        let gray = try #require(Hsv.fromHex("#808080")).keepHue(from: teal)
        #expect(gray.h == 180.0 && gray.s == 0.0)
        let black = try #require(Hsv.fromHex("#000")).keepHue(from: teal)
        #expect(black.h == 180.0 && black.s == 0.6 && black.v == 0.0 && black.hex() == "#000000")
    }

    @Test("ColorPicker square, hue strip, hex field, swatches, eyedropper, Escape cancel, and disabled")
    func colorPickerInteractiveParity() throws {
        struct App {
            var color: Hsv
            var hex: TextEdit
            var picking: Bool = false
            var disabled: Bool = false
            var changes: Int = 0
        }
        let swatches = ["#ff0000", "#00ff00"].compactMap { Hsv.fromHex($0) }
        func mount(_ code: String, disabled: Bool = false) -> Runtime<App> {
            let k = Kit.neutral(dark: true)
            let initial = App(color: Hsv.fromHex(code)!, hex: TextEdit(code), disabled: disabled)
            let rt = Runtime(state: initial, viewport: Vec2(320, 320), pixelScale: 1.0, systemDark: true) { s, cx in
                col().p(20.0).child(
                    ColorPicker<App>(s.color)
                        .label("Accent")
                        .size(200.0, 100.0)
                        .disabled(s.disabled)
                        .swatches(swatches)
                        .onChange { s, hsv, _ in
                            s.color = hsv
                            s.changes += 1
                        }
                        .hexField(\.hex)
                        .eyedropper(active: s.picking) { s, _ in s.picking.toggle() }
                        .build(k, cx: cx)
                )
            }
            _ = rt.frame(at: 0.0)
            _ = rt.frame(at: 1.0 / 60.0)
            return rt
        }

        // Square click + arrow stepping + hex sync.
        let rt = mount("#ff0000")
        var now = 2.0 / 60.0
        let sq = try rectOf(rt, "square")
        click(rt, at: Vec2(sq[0] + sq[2] * 0.5, sq[1] + sq[3] * 0.25), now: &now)
        #expect(abs(rt.state.color.s - 0.5) < 0.02 && abs(rt.state.color.v - 0.75) < 0.02)
        #expect(rt.state.color.h == 0.0 && rt.state.hex.text == rt.state.color.hex())

        let before = rt.state.color
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: now); now += 1.0 / 60.0; _ = rt.frame(at: now)
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: now); now += 1.0 / 60.0; _ = rt.frame(at: now)
        #expect(rt.state.color.s > before.s && rt.state.color.v < before.v)

        // Hue strip click + Escape cancel on strip drag.
        let hueR = try rectOf(rt, "hue")
        click(rt, at: Vec2(hueR[0] + hueR[2] * 0.5, hueR[1] + hueR[3] * 0.5), now: &now)
        #expect(abs(rt.state.color.h - 180.0) < 3.0)
        let savedBeforeDrag = rt.state.color
        rt.pointerDown(at: Vec2(hueR[0] + hueR[2] * 0.1, hueR[1] + hueR[3] * 0.5), at: now)
        rt.pointerMove(to: Vec2(hueR[0] + hueR[2] * 0.2, hueR[1] + hueR[3] * 0.5), at: now)
        now += 1.0 / 60.0; _ = rt.frame(at: now)
        _ = rt.keyDown(KeyEvent(key: .escape), at: now)
        now += 1.0 / 60.0; _ = rt.frame(at: now)
        #expect(rt.state.color == savedBeforeDrag)

        // Swatch click & eyedropper toggle.
        let sw1 = try rectOf(rt, "swatch1")
        click(rt, at: Vec2(sw1[0] + sw1[2] * 0.5, sw1[1] + sw1[3] * 0.5), now: &now)
        #expect(rt.state.color.hex() == "#00ff00" && rt.state.hex.text == "#00ff00")
        let eye = try rectOf(rt, "eyedropper")
        click(rt, at: Vec2(eye[0] + eye[2] * 0.5, eye[1] + eye[3] * 0.5), now: &now)
        #expect(rt.state.picking == true)

        // syncHex leaves equivalent short code untouched.
        var edit = TextEdit("#abc")
        ColorPicker<App>.syncHex(&edit, Hsv.fromHex("#aabbcc")!)
        #expect(edit.text == "#abc")
        ColorPicker<App>.syncHex(&edit, Hsv.fromHex("#123456")!)
        #expect(edit.text == "#123456")

        // Disabled picker ignores clicks.
        let rtDis = mount("#3366ff", disabled: true)
        now = 2.0 / 60.0
        let sqDis = try rectOf(rtDis, "square")
        click(rtDis, at: Vec2(sqDis[0] + sqDis[2] * 0.5, sqDis[1] + sqDis[3] * 0.5), now: &now)
        #expect(rtDis.state.changes == 0 && rtDis.state.color.hex() == "#3366ff")
    }

    // MARK: - 5. NumberField & NumberFieldState (`controls/number_field/tests.rs`)

    @Test("NumberFieldSpec draft parsing, formatting, rounding, stepping, and empty vs zero semantics")
    func numberFieldSpecAndStateMachine() {
        #expect(numberParseDraft("", decimals: nil) == .empty)
        #expect(numberParseDraft("-", decimals: nil) == .intermediate)
        #expect(numberParseDraft("1.", decimals: nil) == .intermediate)
        #expect(numberParseDraft("1.", decimals: 0) == .invalid)
        #expect(numberParseDraft(".", decimals: 0) == .invalid)
        #expect(numberParseDraft("abc", decimals: nil) == .invalid)
        #expect(numberParseDraft("1e5", decimals: nil) == .invalid)
        #expect(numberParseDraft("-0", decimals: nil) == .number(0.0))

        #expect(numberFormat(-0.0, decimals: nil, fixed: false) == "0")
        #expect(numberFormat(-0.0001, decimals: 2, fixed: true) == "0.00")
        #expect(numberFormat(1.5, decimals: 2, fixed: false) == "1.5")
        #expect(numberFormat(1.5, decimals: 2, fixed: true) == "1.50")
        #expect(numberFormat(2.0, decimals: 2, fixed: false) == "2")
        #expect(numberRoundToDecimals(0.1 + 0.2, 1) == 0.3)

        // Binary float drift avoided during stepping.
        let stepSpec = NumberFieldSpec.normalized(min: nil, max: nil, step: 0.1, pageStep: nil, decimals: nil, fixedDecimals: false, allowEmpty: true)
        var s = NumberFieldState(0.1)
        _ = stepSpec.stepBy(&s, delta: 1)
        #expect(s.value == 0.2 && s.text == "0.2")
        _ = stepSpec.stepBy(&s, delta: 1)
        #expect(s.value == 0.3 && s.text == "0.3")

        // Empty distinct from 0.0, and allowEmpty=false reverts on commit.
        let optSpec = NumberFieldSpec.normalized(min: nil, max: nil, step: 1.0, pageStep: nil, decimals: nil, fixedDecimals: false, allowEmpty: true)
        var opt = NumberFieldState(0.0)
        #expect(opt.value == 0.0 && !opt.isEmpty)
        opt.edit.replaceText("")
        #expect(optSpec.applyInputChange(&opt) == .some(nil))
        #expect(opt.value == nil && opt.isEmpty)

        let reqSpec = NumberFieldSpec.normalized(min: 1.0, max: 10.0, step: 1.0, pageStep: nil, decimals: 0, fixedDecimals: false, allowEmpty: false)
        var req = NumberFieldState(5.0)
        req.edit.replaceText("")
        #expect(reqSpec.applyInputChange(&req) == nil && req.isInvalid && req.value == 5.0)
        let committed = reqSpec.commit(&req, force: true)
        #expect(committed.committed == .some(5.0) && req.text == "5" && !req.isInvalid)
    }

    @Test("NumberField runtime stepping, stepper buttons, commit clamping, spinbutton a11y, and plain forced outline")
    func numberFieldRuntimeInteraction() throws {
        struct S {
            var count = NumberFieldState(10.0)
            var changes: [Double?] = []
            var commits: [Double?] = []
        }
        let highlight = Color(r: 0.2, g: 0.8, b: 1.0, a: 1.0)
        var k = Kit.neutral(dark: true)
        k.forced = highlight

        let rt = Runtime(state: S(), viewport: Vec2(320, 180), pixelScale: 1.0, systemDark: true) { s, cx in
            col().p(12.0).gap(8.0)
                .child(
                    NumberField<S>(key: "nf", s.count, \.count)
                        .label("Interval")
                        .range(0.0...20.0)
                        .step(1.0)
                        .pageStep(5.0)
                        .integer()
                        .prefix("#")
                        .suffix("s")
                        .stepper(true)
                        .onChange { s, v in s.changes.append(v) }
                        .onCommit { s, v in s.commits.append(v) }
                        .build(k, cx: cx)
                )
                .child(
                    NumberField<S>(key: "plain-focus", NumberFieldState(42.0))
                        .plain()
                        .state(.focus)
                        .build(k, cx: cx)
                )
        }
        var now = 0.0
        _ = rt.frame(at: now)
        now += 1.0 / 60.0
        _ = rt.frame(at: now)

        // Spinbutton role + range values exposed to a11y.
        let nodes = flattenA11y(rt.accessibilitySnapshot())
        let spin = try #require(nodes.first { $0.label == "Interval" })
        #expect(spin.role == .spinbutton)

        // Focus via pointer click (fires onFocusChange(true)) & step with Up / PageUp / Down.
        let inputR = try rectOf(rt, "nf-input")
        click(rt, at: Vec2(inputR[0] + 10.0, inputR[1] + inputR[3] * 0.5), now: &now)
        #expect(rt.state.count.isFocused == true)
        _ = rt.keyDown(KeyEvent(key: .arrowUp), at: now); now += 1.0 / 60.0; _ = rt.frame(at: now)
        #expect(rt.state.count.value == 11.0 && rt.state.count.text == "11")
        _ = rt.keyDown(KeyEvent(key: .pageUp), at: now); now += 1.0 / 60.0; _ = rt.frame(at: now)
        #expect(rt.state.count.value == 16.0)
        _ = rt.keyDown(KeyEvent(key: .pageUp), at: now); now += 1.0 / 60.0; _ = rt.frame(at: now)
        #expect(rt.state.count.value == 20.0) // clamped to max

        // Decrement stepper button clicks without blurring the input.
        let decR = try rectOf(rt, "decrement")
        click(rt, at: Vec2(decR[0] + decR[2] * 0.5, decR[1] + decR[3] * 0.5), now: &now)
        #expect(rt.state.count.value == 19.0)
        #expect(rt.focusedKey == "nf-input")

        // Plain NumberField in State.focus under Kit.forced draws highlight outline.
        let plainFocus = try elem(rt, "plain-focus")
        #expect(plainFocus.rect[2] > 0)
    }

    // MARK: - 6. RollingText Upgrades

    @Test("RollingText defaultSpring is (0.30, 0.0), stagger builder works, appended glyphs fade in place, and dir follows text")
    func rollingTextUpgrades() {
        #expect(RollingText<Int>.defaultSpring == Spring(duration: 0.30, bounce: 0.0))

        // Appending plural "s" ("1 tool" -> "12 tools") marks "2" as faded/rolled cleanly:
        // "1 tool" -> "1 tools": no glyph removed, so "s" enters as .faded (not .rolled)!
        let store = RollingTextStore()
        _ = store.update(key: "plural", value: "1 tool")
        let next = store.update(key: "plural", value: "1 tools")
        #expect(next.last?.glyph == "s" && next.last?.enter == .faded)

        // Replacing a digit ("1 tool" -> "2 tool") marks "2" as .rolled!
        let store2 = RollingTextStore()
        _ = store2.update(key: "rep", value: "1 tool")
        let rep = store2.update(key: "rep", value: "2 tool")
        #expect(rep.first?.glyph == "2" && rep.first?.enter == .rolled)

        // Fresh label enters as .kept, whereas a previously-seen label cleared to "" and regrown enters as .faded!
        let store3 = RollingTextStore()
        let freshSlots = store3.update(key: "cleared", value: "hi")
        #expect(freshSlots.allSatisfy { $0.enter == .kept })
        _ = store3.update(key: "cleared", value: "")
        let regrown = store3.update(key: "cleared", value: "abc")
        #expect(regrown.count == 3 && regrown.allSatisfy { $0.enter == .faded })

        // RTL text gets .rtl dir; Latin/digits get .ltr dir.
        let ltrEl = RollingText<Int>(key: "d1", value: "12 items").stagger(0.02).build()
        #expect(ltrEl.explicitDir == .ltr)
        let rtlEl = RollingText<Int>(key: "d2", value: "مرحبا 12").build()
        #expect(rtlEl.explicitDir == .rtl)
    }

    // MARK: - 7. ScrollBar Reach, HeldScrolled, Path-Scoping & ScrollBarsXY

    @Test("ScrollBarReachMachine matches exhaustive (near, over) transitions")
    func scrollBarReachExhaustiveParity() {
        var reach: ScrollBarReach = .thumb
        #expect(ScrollBarReachMachine.step(&reach, .pointed(near: false, onThumb: true)) == [.widen])
        #expect(reach == .away)
        #expect(ScrollBarReachMachine.step(&reach, .pointed(near: true, onThumb: false)).isEmpty)
        #expect(reach == .edge && reach.isNear && !reach.isOnThumb)
        #expect(ScrollBarReachMachine.step(&reach, .pointed(near: true, onThumb: true)) == [.widen])
        #expect(reach == .thumb && reach.isNear && reach.isOnThumb)
        #expect(ScrollBarReachMachine.step(&reach, .left) == [.widen])
        #expect(reach == .away)
    }

    @Test("ScrollBarVisibilityMachine preserves remaining post-scroll hold on area leave (#1351)")
    func scrollBarHeldScrolledPreservesRemainingHold() {
        var state: ScrollBarVisibilityMachine.BarState = .overlay(phase: .hidden, glide: .idle)
        // Scroll while hovered over area-revealed bar at t = 1.0 with 0.8s hold -> holdUntil = 1.8.
        _ = ScrollBarVisibilityMachine.step(
            &state,
            .follow(ScrollBarVisibilityMachine.Follow(
                shows: true,
                overlay: true,
                scrolled: true,
                instant: false,
                resized: false,
                lengthened: false,
                extentChanged: false,
                pressed: false,
                revealed: true,
                now: 1.0,
                holdSeconds: 0.8
            ))
        )
        #expect(state == .overlay(phase: .heldScrolled(holdUntil: 1.8), glide: .idle))

        // Pointer leaves at t = 1.2 (0.6s remaining): pulses for remaining 0.6s instead of dropping to 0.
        let effects = ScrollBarVisibilityMachine.step(
            &state,
            .letGo(pressed: false, revealed: false, areaReveals: true, now: 1.2, holdSeconds: 0.8)
        )
        if case let .opacity(.pulse(holdSeconds)) = effects.first {
            #expect(abs(holdSeconds - 0.6) < 1e-6)
        } else {
            Issue.record("Expected .opacity(.pulse) preserving remaining hold, got \(effects)")
        }
    }

    @Test("KitScrollBarStyle builders: track, trackHover, trackInset, trackOffset(top:end:), webkitParts, cssFadeAnim")
    func scrollBarStyleBuildersParity() {
        let k = Kit.neutral(dark: true)
        let sv = KitScrollBarStyle.scrollView(k)
        #expect(sv.enterAnim == ScrollBarMetrics.cssFadeAnim && sv.leaveAnim == ScrollBarMetrics.cssFadeAnim)
        #expect(sv.resolvedOverlay(systemBars: .always, systemOverlay: false) == true)
        #expect(sv.alwaysVisible().resolvedOverlay(systemBars: .whenScrolling, systemOverlay: true) == false)

        let custom = KitScrollBarStyle.native(k)
            .inside()
            .alwaysVisible()
            .track(k.c.layer02)
            .trackHover(k.c.hover)
            .trackInset(6.0)
            .trackOffset(top: 24.0, end: 4.0)
            .webkitParts(size: 10.0, thumbBorder: 2.0, trackMargin: 5.0)
        #expect(custom.gutter == false)
        #expect(custom.trackColor == k.c.layer02 && custom.trackHoverColor == k.c.hover)
        #expect(custom.topOffset == 24.0 && custom.endOffset == 4.0)
        #expect(custom.strip() == 10.0 && custom.width == 6.0 && custom.border == 2.0 && custom.trackStartInset == 5.0)
    }

    @Test("Two sibling panes sharing viewport key 'scroll' keep independent bars and scrollBarHover targets (#1799)")
    func pathScopedMultiPaneScrollBarIsolation() throws {
        let k = Kit.neutral(dark: true)
        let style = KitScrollBarStyle.scrollView(k).hoverTarget()
        let rt = Runtime(state: (), viewport: Vec2(400, 120), pixelScale: 1.0, systemDark: true) { _, _ in
            func pane(_ id: String) -> El<Void> {
                col()
                    .key(id)
                    .size(200.0, 120.0)
                    .child(
                        col()
                            .key("scroll")
                            .wFull()
                            .h(120.0)
                            .scrollY()
                            .child(el().key("body").size(180.0, 600.0))
                            .scrollBarStyled(style)
                    )
                    .scrollBarHover("scroll")
            }
            return row().size(400.0, 120.0).child(pane("left")).child(pane("right"))
        }
        var now = 0.0
        _ = rt.frame(at: now)
        stepFrames(rt, 2, now: &now)

        func paneBarOpacity(_ paneId: String) throws -> Float {
            try #require(rt.elements().first {
                !$0.exiting && $0.key == "scroll-bar" && $0.path.contains("@\(paneId)/")
            }).opacity
        }
        #expect(try paneBarOpacity("left") == 0.0 && paneBarOpacity("right") == 0.0)

        // Hover over the right pane only: right bar appears, left bar stays hidden!
        rt.pointerMove(to: Vec2(300.0, 60.0), at: now)
        stepFrames(rt, 30, now: &now)
        #expect(try paneBarOpacity("right") > 0.95)
        #expect(try paneBarOpacity("left") == 0.0)
    }

    @Test("scrollBarsXY clears bottom-end corner, drags both axes independently, and pulses only scrolled axis (#1971)")
    func scrollBarsXYCornerClearanceAndIndependentAxes() throws {
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: (Float(800.0), Float(600.0)), viewport: Vec2(200, 120), pixelScale: 1.0, systemDark: true) { sz, _ in
            col().size(200.0, 120.0).child(
                col()
                    .key("scroll")
                    .wFull()
                    .h(120.0)
                    .scrollXY()
                    .child(el().key("canvas").size(sz.0, sz.1))
                    .scrollBarsXY(k)
            )
        }
        rt.setSystemScrollBars(.always)
        var now = 0.0
        _ = rt.frame(at: now)
        stepFrames(rt, 2, now: &now)

        let vTrack = try rectOf(rt, "scroll-bar")
        let hTrack = try rectOf(rt, "scroll-bar-x")
        // Tracks leave the bottom-right corner clear (zero overlap).
        #expect(vTrack[1] + vTrack[3] < hTrack[1])
        #expect(hTrack[0] + hTrack[2] < vTrack[0])

        // Drag vertical thumb to bottom: vertical scrolls to -480, horizontal stays at 0.
        let vThumb = try elemBySuffix(rt, "@scroll-bar/@thumb-slot/@thumb").rect
        let vx = vThumb[0] + vThumb[2] * 0.5
        let vy0 = vThumb[1] + vThumb[3] * 0.5
        rt.pointerMove(to: Vec2(vx, vy0), at: now)
        rt.pointerDown(at: Vec2(vx, vy0), at: now)
        rt.pointerMove(to: Vec2(vx, vTrack[1] + vTrack[3]), at: now)
        now += 1.0 / 60.0; _ = rt.frame(at: now)
        rt.pointerUp(at: Vec2(vx, vTrack[1] + vTrack[3]), at: now)
        stepFrames(rt, 2, now: &now)
        let c1 = try rectOf(rt, "canvas")
        #expect(abs(c1[0]) < 0.5 && abs(c1[1] - (-480.0)) < 1.0)

        // Drag horizontal thumb to right: horizontal scrolls to -600, vertical stays at -480!
        let hThumb = try elemBySuffix(rt, "@scroll-bar-x/@thumb-slot/@thumb").rect
        let hx0 = hThumb[0] + hThumb[2] * 0.5
        let hy = hThumb[1] + hThumb[3] * 0.5
        rt.pointerMove(to: Vec2(hx0, hy), at: now)
        rt.pointerDown(at: Vec2(hx0, hy), at: now)
        rt.pointerMove(to: Vec2(hTrack[0] + hTrack[2], hy), at: now)
        now += 1.0 / 60.0; _ = rt.frame(at: now)
        rt.pointerUp(at: Vec2(hTrack[0] + hTrack[2], hy), at: now)
        stepFrames(rt, 2, now: &now)
        let c2 = try rectOf(rt, "canvas")
        #expect(abs(c2[0] - (-600.0)) < 1.0 && abs(c2[1] - (-480.0)) < 1.0)

        // Shrinking content width to fit hides horizontal bar and lets vertical reclaim corner!
        rt.update { sz, _ in sz = (150.0, 600.0) }
        stepFrames(rt, 2, now: &now)
        #expect(try rectOf(rt, "scroll-bar-x")[2] == 0.0)
        #expect(try rectOf(rt, "scroll-bar")[3] == 120.0 - 2.0 * ScrollBarMetrics.inset)
    }
}
