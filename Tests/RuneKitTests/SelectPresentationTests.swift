import Rune
import RuneKit
import Testing

@MainActor
@Suite("Styled select presentation and portal geometry")
struct SelectPresentationTests {
    private struct State {
        var popup = SelectState(open: true)
        var key = "id.b"
        var label: String?
        var disabled = false
        var size: ControlSize?
        var appearance: SelectAppearance = .field
        var width: Float = 260
        var minimum: Float?
        var fixed: Float?
        var match = false
        var leading = false
        var split = false
        var detached = false
        var featured = false
        var scale: Float = 1
        var pressed: [String] = []
    }

    private final class Driver {
        let rt: Runtime<State>
        var time = 0.0
        init(_ configure: (inout State) -> Void = { _ in }) {
            var app = State()
            configure(&app)
            rt = Runtime(state: app, viewport: Vec2(800, 480)) { state, cx in
                let k = Kit.neutral(dark: true).withTextScale(state.scale)
                let options = [
                    SelectOption("id.a", "First").group("A").detail("First tier"),
                    SelectOption("id.b", "Second").group("A"),
                    SelectOption("id.c", "Third").group("B").disabled(),
                    SelectOption("id.d", state.featured ? String(repeating: "Wide ", count: 40) : "Fourth")
                ]
                var select = Select<State>.options("choices", options)
                    .current(state.key).currentLabel(state.label).placeholder("Choose")
                    .label("Level").appearance(state.appearance).fill()
                    .disabled(state.disabled).openState(state.popup, \State.popup)
                    .onChoose { app, id, _ in
                        app.pressed.append("\(id):\(app.popup.isOpen)")
                        app.key = id
                    }
                if let size = state.size { select = select.controlSize(size) }
                if state.leading {
                    select = select.leading(el().size(7, 8)).trailing(el().size(9, 8)).icon(KitIcons.plus)
                }
                if let fixed = state.fixed { select = select.menuWidth(fixed) }
                if state.match { select = select.matchTriggerWidth() }
                if let minimum = state.minimum { select = select.menuMinWidth(minimum) }
                var layer: [El<State>] = []
                var body: El<State> = col().key("wrap").w(state.width).h(42)
                if state.split {
                    body = body.clipSoft(0)
                    if !state.detached { body = body.child(select.buildTrigger(k)) }
                    let overlay: El<State> = memo("options", state.popup) {
                        var mounted: [El<State>] = []
                        select.buildOverlay(k, &mounted)
                        return col().sizeFull().children(mounted)
                    }
                    layer.append(overlay.absolute(x: 0, y: 0))
                } else {
                    body = body.child(select.build(kit: k, layer: &layer, cx: cx))
                }
                return root(col().sizeFull().p(20).child(body), layer)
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
        func width(_ key: String = "choices-content") throws -> Float { try find(key).rect[2] }
        func click(_ key: String) throws {
            let rect = try find(key).rect
            let point = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time)
            settle()
        }
    }

    @Test func matchedWidthsCrossDefaultBoundsAndHonorAPositiveFloorOrAnExplicitOverride() throws {
        let d = Driver { $0.match = true; $0.width = 110 }
        #expect(try d.width() == 110)
        d.update { $0.width = 460 }
        #expect(try d.width() == 460)
        d.update { $0.width = 110; $0.minimum = 200 }
        #expect(try d.width() == 200)
        d.update { $0.fixed = 94 }
        #expect(try d.width() == 94)
        d.update { $0.fixed = .nan; $0.minimum = -20; $0.featured = true }
        #expect(try d.width() == 110)
        d.update { $0.match = false; $0.minimum = nil }
        #expect(try d.width() == 368)
        d.update { $0.featured = false }
        #expect(try d.width() == 160)
    }

    @Test func splitMemoTracksOnlyTheLiveTriggerWidth() throws {
        let d = Driver { $0.match = true; $0.split = true }
        #expect(try d.width() == 260)
        d.update { $0.width = 180 }
        #expect(try d.width() == 180)
        d.update { $0.width = 0 }
        #expect(try d.width() >= 160)
        d.update { $0.width = 305 }
        #expect(try d.width() == 305)
        try d.click("choices-option-id.a")
        #expect(d.rt.state.key == "id.a" && !d.rt.state.popup.isOpen)
    }

    @Test func slotsAndControlSizesMatchSemanticScaleAndKeepChevronBounds() throws {
        let d = Driver {
            $0.leading = true
            $0.popup.close()
        }
        for appearance: SelectAppearance in [.field, .inline] {
            d.update { $0.appearance = appearance; $0.size = nil }
            #expect(try d.find("choices-trigger").rect[3] == (appearance == .field ? 28 : 24))
            let k = Kit.neutral(dark: true)
            for (size, icon, chevronLimit): (ControlSize, Float, Float) in [
                (.mini, 10, 12), (.small, 12, 14), (.regular, 14, 100), (.large, 14, 100), (.extraLarge, 16, 100)
            ] {
                d.update { $0.size = size }
                #expect(try d.find("choices-trigger").rect[3] == k.buttonMetrics(size).height)
                #expect(try d.width("icon") == icon)
                #expect(try d.width("chevron") == min(k.selectMetrics().chevron, chevronLimit))
                #expect(try d.width("leading") == 7)
                #expect(try d.width("trailing") == 9)
            }
        }
        d.update { $0.scale = 1.5; $0.size = .mini }
        let scaled = Kit.neutral(dark: true).withTextScale(1.5)
        #expect(try d.width("icon") == 15)
        #expect(try d.find("choices-trigger").rect[3] == scaled.buttonMetrics(.mini).height)
    }

    @Test func disabledOptionIsDimmedAndIgnoresChoiceWhileAccessibleValueUsesTheResolvedLabel() throws {
        let d = Driver()
        #expect(try d.find("choices-trigger").a11yValue == "Second")
        #expect(try d.find("choices-option-id.a").a11yDescription == "First tier")
        let disabled = try d.find("choices-option-id.c")
        #expect(disabled.disabled && !disabled.focusable && disabled.layerOpacity == 0.5)
        try d.click("choices-option-id.c")
        #expect(d.rt.state.key == "id.b" && d.rt.state.popup.isOpen && d.rt.state.pressed.isEmpty)
        try d.click("choices-option-id.d")
        #expect(d.rt.state.key == "id.d" && d.rt.state.pressed == ["id.d:false"])
        d.update { $0.key = "absent"; $0.label = "Archived" }
        #expect(try d.find("choices-trigger").a11yValue == "Archived")
        d.update { $0.label = nil }
        #expect(try d.find("choices-trigger").a11yValue == nil)
        #expect(d.rt.elements().contains { $0.text == "Choose" && !$0.exiting })
    }

    @Test func keyboardNavigationSkipsUnavailableItemsAndReturnsToTheTrigger() throws {
        let d = Driver { $0.popup.close() }
        func press(_ key: Key) {
            _ = d.rt.keyDown(.init(key: key), at: d.time)
            d.settle()
        }
        press(.tab)
        press(.arrowDown)
        #expect(try d.find("choices-option-id.b").focused)
        press(.arrowDown)
        #expect(try d.find("choices-option-id.d").focused)
        press(.enter)
        #expect(d.rt.state.key == "id.d" && !d.rt.state.popup.isOpen)
        #expect(try d.find("choices-trigger").focused)
    }
}

extension SelectPresentationTests {
    @Test func missingAnchorSuppressesTheLayerUntilItIsMounted() throws {
        let d = Driver { $0.width = 460; $0.match = true; $0.split = true; $0.detached = true }
        let hidden = try d.find("choices-content")
        #expect(hidden.rect == [0, 0, 0, 0] && hidden.opacity == 0)
        d.update { $0.detached = false }
        #expect(try d.width() == 460)
    }

    @Test func longLabelsTruncateWithoutMovingTrailingIndicatorsInEitherDirection() throws {
        for rtl in [false, true] {
            for long in [false, true] {
                let label = long ? String(repeating: "Workspace ", count: 22) : "Workspace configuration profile"
                let rt = Runtime(state: (), viewport: Vec2(800, 400)) { _, _ in
                    var layer: [El<Void>] = []
                    let pick = Select<Void>("pick", options: ["A", label]).current("A").label("Workspace")
                        .open().onClose { _ in }.build(kit: Kit.neutral(dark: true), layer: &layer)
                    let mounted = root(col().sizeFull().p(24).child(pick), layer)
                    return rtl ? mounted.dir(.rtl) : mounted
                }
                for i in 0..<4 {
                    rt.frame(at: Double(i) / 60)
                    rt.settleAll()
                }
                let entries = rt.elements()
                let panel = try #require(entries.first { $0.key == "pick-content" })
                let marks = entries.filter { $0.key == "indicator" }
                let labels = entries.filter { $0.key == "label" }
                try #require(marks.count == 2 && labels.count == 2)
                #expect(abs(marks[0].rect[0] - marks[1].rect[0]) < 0.5)
                #expect(marks.allSatisfy { $0.rect[2] == 16 && $0.rect[3] == 16 })
                #expect(!labels[0].textCut && labels[1].textCut == long)
                #expect(panel.rect[2] > 160 && panel.rect[2] <= 368)
                if long { #expect(panel.rect[2] == 368) }
                let labelRect = labels[1].rect
                let markRect = marks[1].rect
                if rtl { #expect(markRect[0] + 16 <= labelRect[0] + 0.5) }
                else { #expect(labelRect[0] + labelRect[2] <= markRect[0] + 0.5) }
            }
        }
    }
}
