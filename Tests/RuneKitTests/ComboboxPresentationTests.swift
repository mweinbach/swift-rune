import Rune
import RuneKit
import Testing

@MainActor
@Suite("Styled combobox presentation")
struct ComboboxPresentationTests {
    private final class Counts {
        var triggers = 0
        var rows: [String] = []
    }
    private struct State {
        var combo = ComboboxState(phase: .open(highlight: "opt-0"))
        var selected = "opt-0"
        var label: String?
        var host: Float = 500
        var width: Float?
        var fixed: Float?
        var minimum: Float?
        var fill = false
        var match = false
        var reverse = false
        var inRow = false
        var split = false
        var detach = false
        var custom: Float?
        var detail = false
        var disabled = false
        var external = false
        var ranked = false
        var queries: [String] = []
        var chosen: [String] = []
    }

    private final class Driver {
        let rt: Runtime<State>
        let counts: Counts
        var time = 0.0
        init(_ configure: (inout State) -> Void = { _ in }) {
            var app = State()
            configure(&app)
            let counts = Counts()
            self.counts = counts
            rt = Runtime(state: app, viewport: Vec2(800, 480)) { state, cx in
                let k = Kit.neutral(dark: true)
                let options = (0..<25).map {
                    ComboboxItem("opt-\($0)", "Option \($0)").disabled($0 == 2)
                }
                var picker = Combobox<State>("pick", state: \State.combo, options: options)
                    .label("Model").current(state.selected).currentLabel(state.label)
                    .placeholder("Choose").disabled(state.disabled)
                    .onSearchChange { app, query, _ in app.queries.append(query) }
                    .onChoose { app, id, _ in
                        app.chosen.append("\(id)-\(app.combo.isOpen)")
                        app.selected = id
                    }
                    .externalFilter(state.external)
                if state.ranked { picker = picker.filterWith { _, _ in [3, 1, 3, 200, 2, -1] } }
                if state.detail {
                    picker = picker.showCheck(false)
                        .renderOption { option, chosen in
                            counts.rows.append(option.id)
                            return text(option.label).key(chosen ? "checked" : "label-\(option.id)")
                        }
                        .optionLeading { option in el().key("before-\(option.id)").size(4, 4) }
                        .optionTrailing { option, _ in el().key("after-\(option.id)").size(6, 6) }
                        .footer(row().key("footer-chip").size(100, 30))
                }
                if state.reverse {
                    if let fixed = state.fixed { picker = picker.menuWidth(fixed) }
                    picker = picker.fill(state.fill)
                }
                if let width = state.width { picker = picker.width(width) }
                picker = picker.matchTriggerWidth(state.match)
                if let min = state.minimum { picker = picker.menuMinWidth(min) }
                if !state.reverse {
                    if let fixed = state.fixed { picker = picker.menuWidth(fixed) }
                    picker = picker.fill(state.fill)
                }

                let withTrigger: Combobox<State>
                if let custom = state.custom {
                    withTrigger = picker.trigger(row().size(custom, 30).key("custom-picker").focusable(true))
                } else {
                    withTrigger = picker
                }
                var layer: [El<State>] = []
                let trigger: El<State>?
                if state.split {
                    trigger = state.detach ? nil : memo("trigger", state.combo.isOpen) {
                        counts.triggers += 1
                        return col().wFull().clipSoft(0).child(withTrigger.buildTrigger(state, kit: k))
                    }
                    picker.buildOverlay(state, kit: k, layer: &layer, cx: cx)
                } else {
                    trigger = withTrigger.build(state, kit: k, layer: &layer, cx: cx)
                }
                var host: El<State> = state.inRow
                    ? row().gap(12).itemsCenter().child(text("Model").w(80).shrink(0))
                    : col()
                if let trigger { host = host.child(trigger) }
                return root(col().sizeFull().p(16).child(host.key("host").w(state.host).h(60)), layer)
            }
            settle()
        }
        func settle() {
            for _ in 0..<5 {
                rt.frame(at: time)
                rt.settleAll()
                time += 1.0 / 60
            }
            rt.frame(at: time)
        }
        func update(_ change: (inout State) -> Void) {
            rt.update(at: time) { state, _ in change(&state) }
            settle()
        }
        func find(_ key: String) throws -> ElementInfo {
            try #require(rt.elements().first { $0.key == key && !$0.exiting }, "Missing \(key)")
        }
        func width(_ key: String = "pick-content") throws -> Float {
            return try find(key).target[2]
        }
        func point(_ key: String) throws -> Vec2 {
            let rect = try find(key).rect
            return Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        }
        func click(_ key: String) throws {
            let point = try point(key)
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time)
            settle()
        }
        func press(_ key: Key) {
            _ = rt.keyDown(.init(key: key), at: time)
            settle()
        }
    }

    @Test func allOptionsInsideTheInitialBufferMountOnOpen() throws {
        let rt = Runtime(state: State(), viewport: Vec2(620, 640)) { state, cx in
            let options = (0..<12).map { ComboboxItem("opt-\($0)", "Option \($0)") }
            var layer: [El<State>] = []
            let trigger = Combobox<State>("pick", state: \State.combo, options: options)
                .label("Model").width(220).build(state, kit: Kit.neutral(dark: true), layer: &layer, cx: cx)
            return root(col().child(trigger), layer)
        }
        rt.frame(at: 0)
        let last = try #require(rt.element(byKey: "pick-option-opt-11"))
        let viewport = try #require(rt.element(byKey: "pick-viewport"))
        #expect(last.target[1] >= viewport.target[1] + viewport.target[3])
    }

    @Test func openTriggerAndSearchUseFieldPresentation() throws {
        let d = Driver()
        let k = Kit.neutral(dark: true)
        let trigger = try d.find("pick-value-trigger")
        #expect(trigger.expanded == true)
        #expect(trigger.fill == k.c.bgBase)
        let header = try d.find("header").target
        let search = try d.find("search").target
        #expect(search == [header[0] + 4, header[1], header[2] - 8, k.textSize(36)])
        let editor = try d.find("pick-search")
        #expect(editor.focused)
        #expect(editor.target[0] == search[0] + k.fieldMetrics().paddingX + k.textSize(16) + 6)
        d.press(.text("1"))
        #expect(d.rt.state.combo.search.text == "1")
        #expect(try d.find("pick-search").focused)
    }

    @Test func triggerRespectsRowAlignment() throws {
        let d = Driver { $0.inRow = true }
        for split in [false, true] {
            for fill in [false, true] {
                for open in [true, false] {
                    d.update {
                        $0.split = split
                        $0.fill = fill
                        $0.combo = open ? ComboboxState(phase: .open(highlight: "opt-0")) : ComboboxState()
                    }
                    let host = try d.find("host").target
                    let anchor = try d.find("pick-trigger").target
                    let trigger = try d.find("pick-value-trigger").target
                    #expect(anchor[1] == host[1] + (host[3] - anchor[3]) / 2)
                    #expect(trigger[1] == anchor[1])
                }
            }
        }
    }

    @Test func fixedAndStretchWidths() throws {
        let d = Driver()
        #expect(try d.width() == 280)
        #expect(try d.width("pick-value-trigger") == 280)
        #expect(try d.width("pick-trigger") == d.width("host"))
        d.update { $0.width = 320 }
        #expect(try d.width() == 320)
        #expect(try d.width("pick-value-trigger") == 320)
        d.update { $0.fill = true; $0.match = true; $0.host = 120 }
        #expect(try d.width() == 120)
        #expect(try d.width("pick-value-trigger") == 120)
        d.update { $0.host = 460 }
        #expect(try d.width() == 460)
        for reverse in [false, true] {
            d.update { $0.host = 410; $0.width = 180; $0.reverse = reverse }
            #expect(try d.width() == 410)
            #expect(try d.width("pick-value-trigger") == 410)
        }
        d.update { $0.inRow = true; $0.host = 360 }
        #expect(try d.width() == 268)
        #expect(try d.width("pick-value-trigger") == 268)
        d.update { $0.inRow = false; $0.fill = false; $0.width = 220 }
        #expect(try d.width() == 220)
        d.update { $0.custom = 350 }
        #expect(try d.width() == 350)
    }

    @Test func widthOverridesAndMissingAnchor() throws {
        let d = Driver { $0.fill = true; $0.match = true; $0.host = 120; $0.minimum = 200 }
        #expect(try d.width() == 200)
        d.update { $0.host = 350 }
        #expect(try d.width() == 350)
        for reverse in [false, true] {
            d.update { $0.fixed = 130; $0.reverse = reverse }
            #expect(try d.width() == 130)
        }
        d.update { $0.host = 330; $0.fixed = .infinity; $0.minimum = .nan }
        #expect(try d.width() == 330)
        d.update { $0.host = 120; $0.fixed = nil; $0.minimum = -10 }
        #expect(try d.width() == 120)
        d.update { $0.match = false; $0.minimum = 340 }
        #expect(try d.width() == 340)
        let zero = Driver { $0.width = 0; $0.custom = 0; $0.match = true }
        #expect(try zero.width() == 280)
        zero.update { $0.minimum = 340 }
        #expect(try zero.width() == 340)
        let absent = Driver { $0.split = true; $0.detach = true; $0.match = true; $0.fill = true }
        #expect(try absent.find("pick-content").rect == [0, 0, 0, 0])
        #expect(try absent.find("pick-content").opacity == 0)
        absent.update { $0.detach = false; $0.host = 460 }
        #expect(try absent.width() == 460)
    }

    @Test func splitMemoizedTriggerReusesOnQueryAndSizeChange() throws {
        let d = Driver { $0.fill = true; $0.split = true; $0.match = true; $0.host = 420; $0.minimum = 180 }
        #expect(try d.width() == 420)
        let builds = d.counts.triggers
        d.press(.text("Option 20"))
        #expect(d.rt.state.queries == ["Option 20"])
        _ = try d.find("pick-option-opt-20")
        d.update { $0.host = 120 }
        #expect(try d.width() == 180)
        d.update { $0.host = 360 }
        #expect(try d.width() == 360)
        #expect(d.counts.triggers == builds)
        let custom = Driver { $0.split = true; $0.custom = 350; $0.match = true }
        #expect(try custom.width() == 350)
    }

    @Test func rankedAndExternalDataAndCustomSlots() throws {
        let d = Driver { $0.ranked = true; $0.label = "A value"; $0.detail = true }
        #expect(try d.find("pick-value-trigger").a11yValue == "A value")
        #expect(Set(d.counts.rows) == ["opt-3", "opt-1", "opt-2"])
        #expect(try d.find("pick-option-opt-2").disabled)
        _ = try d.find("before-opt-3")
        _ = try d.find("after-opt-3")
        _ = try d.find("label-opt-1")
        _ = try d.find("footer-divider")
        _ = try d.find("footer-chip")
        d.press(.arrowDown)
        #expect(d.rt.state.combo.active == "opt-1")
        d.press(.enter)
        #expect(d.rt.state.chosen == ["opt-1-false"])
        let external = Driver { $0.external = true }
        external.press(.text("no match"))
        #expect(external.rt.state.queries == ["no match"])
        _ = try external.find("pick-option-opt-3")
        external.press(.escape)
        try external.click("pick-value-trigger")
        #expect(external.rt.state.queries == ["no match", ""])
        try external.click("pick-option-opt-3")
        #expect(external.rt.state.chosen == ["opt-3-false"])
    }

    @Test func pointerDoesNotHijackSearchHighlight() throws {
        let d = Driver()
        let point = try d.point("pick-option-opt-4")
        d.rt.pointerMove(to: point, at: d.time)
        d.settle()
        #expect(d.rt.state.combo.active == "opt-0")
        d.press(.arrowDown)
        #expect(d.rt.state.combo.active == "opt-1")
        d.press(.arrowDown)
        #expect(d.rt.state.combo.active == "opt-3")
        d.press(.end)
        #expect(d.rt.state.combo.active == "opt-24")
        d.press(.home)
        #expect(d.rt.state.combo.active == "opt-0")
        d.press(.text("Option 20"))
        #expect(d.rt.state.combo.active == nil)
        #expect(d.rt.accessibilityJSON(pretty: false).contains("\"activeDescendant\":\"pick-option-opt-20\""))
        d.press(.enter)
        #expect(d.rt.state.chosen == ["opt-20-false"])
    }
}
