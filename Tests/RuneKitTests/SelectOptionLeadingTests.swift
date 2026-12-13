import Rune
import RuneKit
import Testing

@MainActor
struct SelectOptionLeadingTests {
    private struct State {
        var popup = SelectState(open: true)
        var split = false
        var current = "ocean"
        var selected: [String] = []
    }

    private final class Inspector {
        var seen: [String: SelectOptionState] = [:]
        let longLabel = String(repeating: "Blue ", count: 40)
    }

    private func build(_ inspector: Inspector, split: Bool, slots: Bool? = true, open: Bool = true) -> Runtime<State> {
        let rt = Runtime(state: State(popup: SelectState(open: open), split: split), viewport: Vec2(490, 360)) { state, _ in
            let kit = Kit.neutral(dark: true)
            var layers: [El<State>] = []
            let options = [
                SelectOption("ocean", inspector.longLabel).group("Theme").detail("Blue"),
                SelectOption("solar", "Sun").group("Theme"),
                SelectOption("legacy", "Legacy").disabled(),
                SelectOption("plain", "Plain")
            ]
            var select = Select<State>.options("theme", options)
                .label("Theme").openState(state.popup, \.popup)
                .current(state.current).highlighted("solar")
                .details(["Override", nil, nil, nil]).menuWidth(152)
                .onChoose { state, id, _ in
                    state.selected.append(id)
                    state.current = id
                }
            if let slots {
                select = select.optionLeading { item in
                    inspector.seen[item.id] = item
                    if !slots { return nil }
                    switch item.id {
                    case "ocean": return text("Decoration").key("swatch").size(10, 10)
                    case "solar": return icon(KitIcons.plus, size: 14).key("symbol")
                    case "legacy": return el().key("disabled").size(12, 12)
                    default: return nil
                    }
                }
            }
            let trigger: El<State>
            if state.split {
                trigger = select.buildTrigger(kit)
                select.buildOverlay(kit, &layers)
            } else {
                trigger = select.build(kit: kit, layer: &layers)
            }
            return root(col().sizeFull().p(20).child(trigger), layers)
        }
        for i in 0..<4 {
            _ = rt.frame(at: Double(i) / 60)
            rt.settleAll()
        }
        return rt
    }

    private func under(_ rt: Runtime<State>, _ option: String, _ key: String? = nil) throws -> ElementInfo {
        let records = rt.elements().filter { !$0.exiting }
        let parent = try #require(records.first { $0.key == "theme-option-\(option)" })
        guard let key else { return parent }
        return try #require(records.first { $0.path.hasPrefix(parent.path + "/") && $0.key == key })
    }

    @Test func lazySplitBuilderKeepsGroupAndSelectionContext() throws {
        let spy = Inspector()
        let rt = build(spy, split: true, open: false)
        #expect(spy.seen.isEmpty)
        rt.update(at: 0.5) { state, _ in state.popup = SelectState(open: true) }
        _ = rt.frame(at: 0.5)
        #expect(spy.seen.count == 4)
        let first = try #require(spy.seen["ocean"])
        #expect(first.selected && !first.disabled && first.afterGroupHeader)
        #expect(first.index == 0 && first.group == "Theme" && first.detail == "Override")
        let next = try #require(spy.seen["solar"])
        #expect(next.highlighted && !next.afterGroupHeader && !next.selected)
        #expect(spy.seen["legacy"]?.disabled == true)
    }

    @Test func decorativeSlotsPrecedeTruncatedLabelsAndKeepOptionDispatch() throws {
        let spy = Inspector()
        let rt = build(spy, split: false)
        for (id, art, width) in [("ocean", "swatch", Float(10)), ("solar", "symbol", 14), ("legacy", "disabled", 12)] {
            let option = try under(rt, id).rect
            let leading = try under(rt, id, "leading").rect
            let label = try under(rt, id, "label").rect
            let indicator = try under(rt, id, "indicator").rect
            #expect(abs(leading[0] - option[0] - 12) < 0.5)
            #expect(abs(leading[1] + leading[3] / 2 - option[1] - option[3] / 2) < 0.5)
            #expect(abs(label[0] - leading[0] - leading[2] - 8) < 0.5)
            #expect(label[0] + label[2] <= indicator[0] + 0.5)
            #expect(try abs(under(rt, id, art).rect[2] - width) < 0.5)
        }
        let plain = try under(rt, "plain").rect
        #expect(try abs(under(rt, "plain", "label").rect[0] - plain[0] - 12) < 0.5)
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(!tree.contains("Decoration") && tree.contains(spy.longLabel))
        for (i, id) in ["legacy", "solar"].enumerated() {
            let rect = try under(rt, id, "leading").rect
            let point = Vec2(rect[0] + 3, rect[1] + rect[3] / 2)
            let now = Double(i) + 0.5
            rt.pointerDown(at: point, at: now)
            rt.pointerUp(at: point, at: now + 0.01)
            _ = rt.frame(at: now + 0.02)
            if i == 0 { #expect(rt.state.popup.isOpen && rt.state.selected.isEmpty) }
        }
        #expect(!rt.state.popup.isOpen && rt.state.selected == ["solar"])
    }

    @Test func allNilClosuresPreserveDefaultGeometry() throws {
        let plain = build(Inspector(), split: false, slots: nil)
        let empty = build(Inspector(), split: true, slots: false)
        for id in ["ocean", "solar", "legacy", "plain"] {
            #expect(try under(plain, id).rect == under(empty, id).rect)
            #expect(try under(plain, id, "label").rect == under(empty, id, "label").rect)
        }
    }
}
