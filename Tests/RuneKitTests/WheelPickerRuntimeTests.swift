#if !RuneKitCoreOnly || RuneKitWheelPicker
import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Wheel picker runtime")
struct WheelPickerRuntimeTests {
    private struct App {
        var wheel = WheelPickerState.at(0)
        var items = [10, 15, 20, 30, 45, 60].map { WheelOption($0, "\($0) min").disabled($0 == 20) }
        var value = 10
        var looping = false
        var haptics = true
        var role = WheelRole.spinButton
        var highContrast = false
        var changes: [Int] = []
        var live: [Int] = []
    }

    private static func wheel(_ s: App) -> El<App> {
        let k = Kit.neutral(dark: true)
        return WheelPicker(s.wheel, s.items, \App.wheel).key("w").value(s.value)
            .width(120).itemHeight(40).visibleCount(5).looping(s.looping)
            .haptics(s.haptics).role(s.role).label("Duration").description("Time to run")
            .indicator(.glass(6)).fadeSurface(.black)
            .onChange { app, value in app.value = value; app.changes.append(value) }
            .onLiveChange { app, value in app.live.append(value) }
            .build(s.highContrast ? k.increasedContrast() : k)
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        @MainActor init(_ app: App = App(), scroll: Bool = false) {
            rt = Runtime(state: app, viewport: Vec2(240, 260), pixelScale: 1, systemDark: true) { s, _ in
                let picker = WheelPickerRuntimeTests.wheel(s)
                if !scroll { return col().p(16).child(picker) }
                return col().key("page-scroll").size(220, 260).scroll(ScrollSpec())
                    .child(col().wFull().h(800).p(16).child(picker))
            }
            rt.frame(at: 0)
        }
        func tick() {
            time += 1.0 / 60
            rt.frame(at: time)
        }

        func info(_ key: String) throws -> ElementInfo {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing \(key)")
        }

        func point(_ key: String) throws -> Vec2 {
            let box = try info(key).rect
            return Vec2(box[0] + box[2] * 0.5, box[1] + box[3] * 0.5)
        }

        func click(_ key: String) throws {
            let p = try point(key)
            rt.pointerDown(at: p, at: time)
            rt.pointerUp(at: p, at: time)
            tick()
        }

        func key(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            tick()
        }

        var focused: String? { rt.elements().first { !$0.exiting && $0.focused }?.key }
        func tree(_ key: String) throws -> [String: Any] {
            let data = Data(rt.accessibilityJSON(pretty: false).utf8)
            let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let match = find(child) { return match }
                }
                return nil
            }
            return try #require(find(raw), "missing \(key)")
        }
    }

    @Test func keyboardTypeaheadClickWheelAndHaptics() throws {
        let d = Driver()
        let rt = d.rt
        try d.click("w-row-0")
        #expect(d.focused == "w")
        #expect(rt.takeHaptics().isEmpty)
        d.key(.arrowDown)
        #expect(rt.state.value == 15)
        #expect(rt.takeHaptics() == [.selection])
        for (key, value) in [(Key.arrowDown, 30), (.end, 60), (.home, 10), (.pageDown, 60),
                             (.pageUp, 10), (.text("4"), 45)] {
            d.key(key)
            #expect(rt.state.value == value)
        }
        d.time += 1
        d.key(.text("1"))
        d.key(.text("5"))
        #expect(rt.state.value == 15)
        try d.click("w-row-3")
        #expect(rt.state.value == 30)
        let center = try d.point("w")
        rt.wheel(WheelEvent(dy: -40, notch: true, ticks: -1), at: center, now: d.time)
        d.tick()
        #expect(rt.state.value == 45)
        rt.wheel(WheelEvent(dy: 40, precise: true, phase: .began), at: center, now: d.time)
        d.tick()
        rt.wheel(WheelEvent(dy: 0, precise: true, phase: .ended), at: center, now: d.time)
        d.tick()
        #expect(rt.state.value == 30)
        _ = rt.takeHaptics()
        rt.update { app, _ in app.haptics = false }
        d.tick()
        d.key(.arrowDown)
        #expect(rt.state.value == 45)
        #expect(rt.takeHaptics().isEmpty)
        #expect(!rt.state.changes.contains(20))
    }

    @Test func accessibilitySpinAndListBox() throws {
        let app = App(items: [WheelOption(1, "Alpha"), WheelOption(2, "Beta"), WheelOption(3, "Gamma")],
                      value: 1, looping: true, highContrast: true)
        let d = Driver(app)
        let rt = d.rt
        let spin = try d.tree("w")
        #expect(spin["role"] as? String == "spinbutton")
        #expect(spin["name"] as? String == "Duration")
        #expect(spin["value"] as? String == "Alpha")
        #expect(spin["orientation"] as? String == "vertical")
        #expect(rt.accessibilityAction("w", .increment, at: d.time))
        d.tick()
        #expect(rt.state.value == 2)
        #expect(rt.accessibilityAction("w", .setValue, value: .number(2), at: d.time))
        d.tick()
        #expect(rt.state.value == 3)
        #expect(rt.accessibilityAction("w", .increment, at: d.time))
        d.tick()
        #expect(rt.state.value == 1)
        #expect(rt.accessibilityAction("w", .decrement, at: d.time))
        d.tick()
        #expect(rt.state.value == 3)
        rt.update { app, _ in
            app.looping = false
            app.role = .listBox
            app.value = 2
            app.wheel.snapToIndex(1)
        }
        d.tick()
        let list = try d.tree("w")
        #expect(list["role"] as? String == "listbox")
        #expect(list["name"] as? String == "Duration")
        #expect(list["value"] as? String == "Beta")
        let option = try d.tree("w-row-1")
        #expect(option["role"] as? String == "option")
        #expect(option["name"] as? String == "Beta")
    }

    @Test func verticalTouchDragClaimsOverParent() throws {
        let d = Driver(App(items: (0..<10).map { WheelOption($0, String($0)) }, value: 0), scroll: true)
        let rt = d.rt
        let p = try d.point("w")
        let delta = Vec2(p.x, p.y - 80)
        rt.touchDown(id: 1, at: p, time: 0)
        rt.touchMove(id: 1, at: Vec2(p.x, p.y - 20), time: 0.05)
        rt.touchMove(id: 1, at: delta, time: 0.15)
        rt.touchUp(id: 1, at: delta, time: 0.35)
        rt.frame(at: 0.4)
        #expect(rt.state.value >= 2)
        #expect(!rt.state.live.isEmpty)
        let scroll = try d.info("page-scroll")
        #expect(abs(scroll.scrolled[1]) < 1)
    }

    @Test func customRowsShowUniqueOverscanSlotsInLoops() {
        let app = App(items: [WheelOption(1, "A"), WheelOption(2, "B").disabled()], value: 1)
        var looks: [RowLook] = []
        let rt = Runtime(state: app, viewport: Vec2(240, 260), pixelScale: 1, systemDark: true) { s, _ in
            WheelPicker(s.wheel, s.items, \App.wheel).looping().key("loop").visibleCount(5).tilt()
                .renderItem { item, look in
                    looks.append(look)
                    return text(item.label)
                }
                .build(.neutral(dark: true))
        }
        rt.frame(at: 0)
        let keys = rt.elements().compactMap(\.key).filter { $0.hasPrefix("loop-row-") }
        #expect(keys.count == 7)
        #expect(Set(keys).count == keys.count)
        #expect(looks.filter(\.selected).count == 1)
        #expect(looks.contains { $0.disabled && $0.verticalScale < 1 })
    }
}
#endif
