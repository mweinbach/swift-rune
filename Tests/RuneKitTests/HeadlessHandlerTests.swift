// crates/rune-headless/src/erased_tests.rs
import Testing
import Rune
import RuneKit

@MainActor
@Suite("Reusable headless handlers and lenses")
struct HeadlessHandlerTests {
    private final class Driver<S> {
        let rt: Runtime<S>
        var time = 0.0

        init(_ state: S, _ view: @escaping (S) -> El<S>) {
            rt = Runtime(state: state, viewport: Vec2(640, 920), reducedMotion: true) { app, _ in view(app) }
            frame()
        }

        func step() -> Double { time += 1.0 / 60.0; return time }
        func frame() { _ = rt.frame(at: step()) }
        func focus(_ key: String) {
            rt.update(at: step()) { _, tx in tx.focus(key, ring: true) }
            frame()
        }
        func press(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: step())
            _ = rt.keyUp(KeyEvent(key: key), at: step())
            frame()
        }
        func click(_ key: String) throws {
            let point = try rt.findClickPoint(key)
            rt.pointerDown(at: point, at: step())
            rt.pointerUp(at: point, at: step())
            frame()
        }
    }

    private struct Controls {
        var hits: [String] = []
        var combo = ComboboxState()
        var shortcut = ShortcutRecorderState()
        var zoom = ZoomPan.unbounded()
    }
    private struct AppB { var slot = Controls() }

    /// Share the same lens and callbacks across unrelated owners. The first
    /// app uses the controls directly, the second nests them under a slot.
    private struct Hooks {
        let controls = Headless.Lens<Controls>.fromErased(get: { state in
            state.cast(Controls.self) { $0 } ?? state.downcast(AppB.self) { $0.slot }
        }, set: { state, value in
            if state.cast(Controls.self, { $0 = value }) == nil {
                state.downcast(AppB.self) { $0.slot = value }
            }
        })

        func log(_ tag: String) -> TxHandler {
            .fromErased { owner, _ in controls.call(&owner) { $0.hits.append(tag) } }
        }

        func build<S>(_ value: Controls) -> El<S> {
            var layer: [El<S>] = []
            var actions = Acts<S>()
            actions.pressHandler(log("acts"))
            func box(_ key: String) -> El<S> { el().key(key).size(90, 24).label(key) }
            let picker = Headless.ColorPicker<S>(Hsv.fromSRGB8(255, 0, 0))
                .onCommitHandler(.fromErased { owner, _, _ in controls.call(&owner) { $0.hits.append("commit") } })
            let swatch = picker.wireSwatch(box("swatch"), Hsv.fromSRGB8(0, 255, 0), index: 0, count: 1)
            let recorder = Headless.ErasedShortcutRecorder<S>(
                "rec", value.shortcut, row().size(100, 28), controls.appending(\.shortcut)
            ).onChangeHandler(.fromErased { owner, chord, _ in
                controls.call(&owner) { $0.hits.append("chord:\(chord?.key ?? "")") }
                return .success(())
            }).build()
            let options = [ComboboxItem("alpha", "Alpha"), ComboboxItem("beta", "Beta")]
            let combo = Headless.ErasedCombobox<S>(
                "cb", state: value.combo, options: options, lens: controls.appending(\.combo)
            ).label("Choose").trigger(box("cb-btn")).surface(col().w(150))
                .renderOption { _ in row().size(150, 24) }
                .onChooseHandler(.fromErased { owner, id, _ in
                    controls.call(&owner) { $0.hits.append("choose:\(id)") }
                }).build(&layer)
            let canvas = bindCanvas(box("canvas").focusable(true), lens: controls.appending(\.zoom), focusKey: "canvas")
            var root: El<S> = col().wFull()
            root = root.child(Headless.Button(box("btn")).onPress(log("btn")).build())
                .child(Headless.Button(box("btn-acts")).withActs(actions).build())
                .child(Headless.Toggle(false, box("tog")).onToggleHandler(log("tog")).build())
                .child(Headless.Switch(false, box("sw")).onToggleHandler(log("sw")).build())
                .child(Headless.Checkbox(false, box("chk")).onToggleHandler(log("chk")).build())
            root = root.child(Headless.Disclosure<S>("disc", open: false).trigger(el().size(90, 24).label("Details"))
                .onToggleHandler(log("disc")).build())
                .child(swatch).child(recorder).child(combo).child(canvas)
            for node in layer { root = root.child(node) }
            return root
        }
    }

    @Test func sharedCallbacksAndLensesDispatchToTheCurrentOwner() throws {
        let controls = Hooks()
        let a = Driver(Controls()) { controls.build($0) }
        let b = Driver(AppB()) { controls.build($0.slot) }
        for id in ["btn", "btn-acts", "swatch"] { try a.click(id) }
        for id in ["btn", "tog", "sw", "chk", "disc-trigger"] { try b.click(id) }
        #expect(a.rt.state.hits == ["btn", "acts", "commit"])
        #expect(b.rt.state.slot.hits == ["btn", "tog", "sw", "chk", "disc"])
        try a.click("cb-btn")
        #expect(a.rt.state.combo.isOpen)
        try a.click("cb-option-beta")
        #expect(!a.rt.state.combo.isOpen)
        #expect(a.rt.state.hits.last == "choose:beta")
        try b.click("rec")
        #expect(b.rt.state.slot.shortcut.isRecording)
        _ = b.rt.physicalInput(.key(key: .keyK, mods: Mods(ctrl: true), pressed: true, repeat: false), at: b.step())
        b.frame()
        #expect(b.rt.state.slot.shortcut.shortcut == ShortcutChord(key: "k", modifiers: .control))
        #expect(b.rt.state.slot.hits.last == "chord:k")
        a.focus("canvas")
        a.press(.text("+"))
        b.focus("canvas")
        b.press(.text("+"))
        #expect(a.rt.state.zoom.scale > 1)
        #expect(b.rt.state.slot.zoom.scale > 1)
    }

    @Test func hardAndAriaDisabledControlsDiscardPrebuiltActions() throws {
        let bump = TxHandler.fromErased { state, _ in state.downcast(Int.self) { $0 += 1 } }
        let d = Driver(0) { _ in
            func box(_ key: String) -> El<Int> { el().key(key).size(50, 20).label(key) }
            var root: El<Int> = col().child(Headless.Button(box("hard")).disabled(true).onPress(bump).build())
                .child(Headless.Button(box("aria")).ariaDisabled(true).onPress(bump).build())
                .child(Headless.Toggle(false, box("toggle")).disabled(true).onToggleHandler(bump).build())
                .child(Headless.Switch(false, box("switch")).disabled(true).onToggleHandler(bump).build())
                .child(Headless.Checkbox(false, box("check")).disabled(true).onToggleHandler(bump).build())
            root = root.child(Headless.Disclosure<Int>("disc", open: false).disabled(true)
                .trigger(el().size(50, 20)).onToggleHandler(bump).build())
            root = root.child(Headless.RadioItem("x", "X").disabled(true).visual(box("radio"))
                .onSelectHandler(bump).build())
            return root.child(Headless.Segmented<Int>("seg")
                .item(Headless.SegmentedItem("x", "X").disabled(true).visual(box("item"))
                    .onSelectHandler(bump)).build())
        }
        for id in ["hard", "aria", "toggle", "switch", "check", "disc-trigger", "radio", "item"] {
            try d.click(id)
        }
        #expect(d.rt.state == 0)
        d.focus("aria")
        #expect(d.rt.focusedKey == "aria")
        d.press(.text(" "))
        #expect(d.rt.state == 0)
    }

    private struct Events {
        var focus: [Bool] = []
        var keys = 0
        var order: [String] = []
    }
    @Test func lenslessNumberFieldAndPressOrdering() throws {
        let d = Driver(Events()) { _ in
            func item(_ tag: String) -> TxHandler {
                .fromErased { owner, _ in owner.downcast(Events.self) { $0.order.append(tag) } }
            }
            func group(_ tag: String) -> Headless.ItemHandler {
                .fromErased { owner, _, _, _ in owner.downcast(Events.self) { $0.order.append(tag) } }
            }
            let field = Headless.NumberField<Events>(NumberFieldState()).label("Amount")
                .onFocusChangeHandler(.fromErased { owner, focused, _ in
                    owner.downcast(Events.self) { $0.focus.append(focused) }
                }).onKeyHandler(.fromErased { owner, event, _ in
                    guard event.key == .text("x") else { return false }
                    owner.downcast(Events.self) { $0.keys += 1 }
                    return true
                }).build().focusable(true).size(90, 24)
            let tabs = Headless.Tabs<Events>("t")
                .tab(Headless.TabItem("a", "A").trigger(el().size(50, 20).onPress(item("tab-item"))))
                .onSelectHandler(group("tab-group")).buildTablist()
            let list = Headless.Listbox<Events>("l")
                .item(Headless.ListboxItem("a", "A").visual(el().size(50, 20).onPress(item("list-item"))))
                .onChooseHandler(group("list-group")).build()
            let seg = Headless.Segmented<Events>("s").asTabs()
                .item(Headless.SegmentedItem("a", "A").visual(el().size(50, 20)).onSelectHandler(item("seg-item")))
                .onSelectHandler(group("seg-group")).build()
            let mixed = Headless.Listbox<Events>("m")
                .item(Headless.ListboxItem("ok", "OK").visual(el().size(50, 20)))
                .onActiveHandler(.init { (_: inout String, _, _) in })
                .onChooseHandler(.init { (state: inout Events, _, id, _) in state.order.append(id) }).build()
            return col().child(field).child(tabs).child(list).child(seg).child(mixed)
        }
        d.focus("input")
        d.press(.text("x"))
        #expect(d.rt.state.focus == [true])
        #expect(d.rt.state.keys == 1)
        for id in ["t-tab-0", "l-item-a", "s-item-0", "m-item-ok"] { try d.click(id) }
        #expect(d.rt.state.order == ["tab-item", "tab-group", "list-item", "list-group", "seg-item", "seg-group", "ok"])
    }

    @Test func buttonAcceptsAllPressHandlerForms() throws {
        final class Counter { var hits = 0 }
        let counter = Counter()
        let handler = TxHandler.fromErased { state, _ in state.downcast([String].self) { $0.append("erased") } }
        let d = Driver([String]()) { _ in
            func button(_ key: String) -> Headless.Button<[String]> { .init(el().key(key).size(50, 20).label(key)) }
            return col()
                .child(button("state").onPress { $0.append("state") }.build())
                .child(button("tx").onPress { state, _ in state.append("state-tx") }.build())
                .child(button("any").onPress(TxHandler.any { tx in counter.hits += 1; tx.liveOnly() }).build())
                .child(button("erased").onPress(handler).build())
        }
        for key in ["state", "tx", "any", "erased"] { try d.click(key) }
        #expect(d.rt.state == ["state", "state-tx", "erased"])
        #expect(counter.hits == 1)
    }
}

extension HeadlessHandlerTests {
    @Test func rovingFocusAndActivationWithOnlyErasedHandlers() {
        struct App {
            var picks: [String: Int] = [:]
            var active: [Int] = []
            var activeIDs: [String] = []
            var choices: [String] = []
            var escaped: [String] = []
            var menu = false
            var selected = "first"
        }
        let d = Driver(App()) { app in
            var layer: [El<App>] = []
            func pick(_ key: String) -> Headless.ItemHandler {
                .fromErased { owner, i, _, _ in owner.downcast(App.self) { $0.picks[key] = i } }
            }
            func escape(_ key: String) -> TxHandler {
                .fromErased { owner, _ in owner.downcast(App.self) { state in
                    state.escaped.append(key)
                    state.menu = false
                } }
            }
            let values = ["first", "middle", "last"]
            let items = values.enumerated().map { i, id in
                Headless.RadioItem<App>(id, id).disabled(i == 1).visual(el().size(50, 24))
            }
            let radio = Headless.RadioGroup<App>("radio").items(items).selected(0).onSelectHandler(pick("radio"))
            var root = col().child(radio.build())
            for (key, mode) in [("seg", Headless.SegmentedMode.radio), ("tabs", .tabs), ("toggle", .toggle)] {
                let segments = values.enumerated().map { i, id in
                    Headless.SegmentedItem<App>(id, id).disabled(i == 1).visual(el().size(50, 24))
                }
                let value = Headless.Segmented<App>(key).items(segments).mode(mode).selected(0)
                    .onSelectHandler(pick(key)).build()
                root = root.child(value)
            }
            for manual in [true, false] {
                let key = manual ? "manual" : "auto"
                let tabs = Headless.Tabs<App>(key).orientation(manual ? .vertical : .horizontal)
                    .activation(manual ? .manual : .automatic).selected(0)
                    .tab(Headless.TabItem("first", "First"))
                    .tab(Headless.TabItem("middle", "Middle").disabled(!manual))
                    .tab(Headless.TabItem("last", "Last")).renderTab { _ in row().size(60, 24) }
                    .onSelectHandler(pick(key)).buildTablist()
                root = root.child(tabs)
            }
            let rows = values.enumerated().map { i, id in
                Headless.ListboxItem<App>(id, id).disabled(i == 1).visual(el().size(50, 24))
            }
            root = root.child(Headless.Listbox<App>("l").items(rows)
                .onActiveHandler(.fromErased { owner, index, _ in
                    owner.downcast(App.self) { $0.active.append(index) }
                }).onActiveIDHandler(.fromErased { owner, id, _ in
                    owner.downcast(App.self) { $0.activeIDs.append(id) }
                }).onChooseHandler(.fromErased { owner, _, id, _ in
                    owner.downcast(App.self) { $0.choices.append(id) }
                }).onEscapeHandler(escape("list")).build())
                .child(Headless.Listbox<App>("bare").items(rows).wrap(false).build())
                .child(Headless.Menu<App>("inline").items(rows).onEscapeHandler(escape("inline")).build())
            let menu = Headless.Menu<App>("floating").items(rows).open(app.menu).trigger(el().size(70, 24))
                .onCloseHandler(escape("floating")).buildAnchored(layer: &layer)
            let select = Headless.Select<App>("sel")
                .options(values.enumerated().map { i, id in SelectOption(id, id).disabled(i == 1) })
                .current(app.selected).stepClosed().label("Choose").trigger(row().size(140, 28))
                .onChooseHandler(.fromErased { owner, id, _ in owner.downcast(App.self) { $0.selected = id } })
                .build(&layer)
            return RuneKit.root(root.child(menu).child(select), layer)
        }
        for key in ["radio", "seg", "tabs", "toggle"] {
            d.focus("\(key)-item-0")
            d.press(key == "radio" ? .arrowDown : .arrowRight)
            #expect(d.rt.focusedKey == "\(key)-item-2")
            if key == "toggle" {
                #expect(d.rt.state.picks[key] == nil)
                d.press(.text(" "))
            }
            #expect(d.rt.state.picks[key] == 2)
        }
        d.focus("auto-tab-0")
        d.press(.arrowRight)
        #expect(d.rt.state.picks["auto"] == 2)
        d.focus("manual-tab-0")
        d.press(.arrowDown)
        #expect(d.rt.focusedKey == "manual-tab-1")
        #expect(d.rt.state.picks["manual"] == nil)
        d.press(.enter)
        #expect(d.rt.state.picks["manual"] == 1)
        d.focus("l-item-first")
        d.press(.arrowDown)
        #expect(d.rt.focusedKey == "l-item-last")
        #expect(d.rt.state.active == [2])
        #expect(d.rt.state.activeIDs == ["last"])
        d.press(.enter)
        d.press(.escape)
        #expect(d.rt.state.choices == ["last"])
        #expect(d.rt.state.escaped == ["list"])
        d.focus("bare-item-first")
        d.press(.arrowDown)
        d.press(.arrowDown)
        #expect(d.rt.focusedKey == "bare-item-last")
        d.focus("inline-menu-item-first")
        d.press(.escape)
        d.rt.update(at: d.step()) { state, _ in state.menu = true }
        d.frame()
        d.press(.escape)
        #expect(d.rt.state.escaped == ["list", "inline", "floating"])
        d.focus("sel-trigger")
        d.press(.arrowDown)
        #expect(d.rt.state.selected == "last")
        d.press(.arrowUp)
        #expect(d.rt.state.selected == "first")
    }

    @Test func erasedCalendarLensesStepPickAndClose() throws {
        struct App {
            var date: DateFieldState
            var time: TimeFieldState
            var combined: DateTimeFieldState
            var picker: DatePickerState?
            var changes: [String] = []
            var selected: [DateValue] = []
            var escaped = 0
        }
        let day = try #require(DateValue(2026, 6, 15))
        let next = try #require(DateValue(2026, 6, 16))
        let hour = try #require(TimeValue.hm(10, 30))
        let app = App(date: DateFieldState(day), time: TimeFieldState(hour),
                      combined: DateTimeFieldState(DateTimeValue(day, hour)), picker: DatePickerState(day))
        func lens<Value>(_ path: WritableKeyPath<App, Value>) -> Headless.Lens<Value> {
            .fromErased(get: { $0.downcast(App.self) { $0[keyPath: path] } },
                        set: { owner, value in owner.downcast(App.self) { $0[keyPath: path] = value } })
        }
        let (_, erased) = Headless.DateField<App>(app.date).onEditLens(lens(\.date)).buildParts()
        let (_, typed) = Headless.DateField(app.date, \App.date).buildParts()
        #expect(erased?.closeTxHandler != nil)
        #expect(erased?.dismiss("scrim", escape: true) != nil)
        #expect(erased?.closeHandler == nil)
        #expect(typed?.closeTxHandler != nil)
        #expect(typed?.closeHandler != nil)
        let d = Driver(app) { model in
            var layer: [El<App>] = []
            func change<V>(_ name: String) -> Headless.Notify<V> {
                .fromErased { owner, _, _ in owner.downcast(App.self) { $0.changes.append(name) } }
            }
            let date = Headless.DateField<App>(model.date).key("date").onEditLens(lens(\.date))
                .onCommitHandler(change("date")).build(layer: &layer)
            let time = Headless.TimeField<App>(model.time).key("time").onEditLens(lens(\.time))
                .onCommitHandler(change("time")).build()
            let combined = Headless.DateTimeField<App>(model.combined).key("combo")
                .onEditLens(lens(\.combined)).onCommitHandler(change("combo")).build()
            let picker = Headless.DatePicker<App>(model.picker!).key("pick").onEditOptLens(lens(\.picker))
                .onSelectHandler(.fromErased { owner, value, _ in owner.downcast(App.self) { $0.selected.append(value) } })
                .onEscapeHandler(.fromErased { owner, _ in owner.downcast(App.self) { $0.escaped += 1 } }).build()
            return RuneKit.root(col().child(date).child(time).child(combined).child(picker), layer)
        }
        d.focus("date-day")
        d.press(.arrowUp)
        #expect(d.rt.state.date.value == next)
        #expect(d.rt.state.changes == ["date"])
        // Moving to another field also commits the one that lost focus.
        d.focus("time-minute")
        d.press(.arrowUp)
        #expect(d.rt.state.time.value == TimeValue.hm(10, 31))
        #expect(d.rt.state.changes == ["date", "date", "time"])
        d.focus("combo-hour")
        d.press(.arrowUp)
        let later = try #require(TimeValue.hm(11, 30))
        #expect(d.rt.state.combined.value == DateTimeValue(day, later))
        #expect(d.rt.state.changes == ["date", "date", "time", "time", "combo"])
        d.focus(dayKey("pick", day))
        #expect(d.rt.state.changes == ["date", "date", "time", "time", "combo", "combo"])
        d.press(.arrowRight)
        d.press(.enter)
        d.press(.escape)
        #expect(d.rt.state.selected == [next])
        #expect(d.rt.state.escaped == 1)
    }
}
