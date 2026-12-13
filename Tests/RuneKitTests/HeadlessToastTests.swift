import Foundation
import Rune
import RuneKit
import Testing

@MainActor
struct HeadlessToastTests {
    @Test func liveStatusAlertOverrideAndRelations() throws {
        let rt = Runtime(state: (), viewport: Vec2(640, 480)) { _, _ in
            let saved = Headless.Toast<Void>("saved").label("Saved").description("3 files written")
                .content(col().size(240, 48).child(text("Saved").a11yHidden())).build()
            let failed = Headless.Toast<Void>.alert("failed").label("Export failed").description("Disk full")
                .content(col().size(240, 48)).build()
            let muted = Headless.Toast<Void>.alert("muted").liveRegion(.off).label("Silent alert")
                .content(col().size(240, 48)).build()
            let blank = Headless.Toast<Void>("blank").role("   ")
                .labelledBy("blank-title").describedBy("blank-detail")
                .content(col().size(240, 48).child(text("Sync complete").key("blank-title"))
                    .child(text("Up to date").key("blank-detail"))).build()
            return col().wFull().hFull().child(Headless.ToastRegion<Void>().pin(nil, nil, 24, 24)
                .key(" ").label(" ").gap(10).toasts([saved, failed, muted, blank]).build())
        }
        _ = rt.frame(at: 0)
        let data = Data(rt.accessibilityJSON(pretty: false).utf8)
        var nodes: [String: [String: Any]] = [:]
        func visit(_ node: Any) {
            guard let values = node as? [String: Any] else { return }
            if let key = values["key"] as? String { nodes[key] = values }
            (values["children"] as? [Any])?.forEach(visit)
        }
        visit(try JSONSerialization.jsonObject(with: data))
        func states(_ key: String) -> [String] { nodes[key]?["states"] as? [String] ?? [] }
        #expect(nodes["toast-region"]?["role"] as? String == "region")
        #expect(nodes["toast-region"]?["name"] as? String == "Notifications")
        #expect(nodes["saved"]?["role"] as? String == "status")
        #expect(nodes["saved"]?["name"] as? String == "Saved")
        #expect(nodes["saved"]?["description"] as? String == "3 files written")
        #expect(states("saved").contains("live-polite"))
        #expect(nodes["failed"]?["role"] as? String == "alert")
        #expect(states("failed").contains("live-assertive"))
        #expect(!states("failed").contains("live-polite"))
        #expect(!states("muted").contains("live-assertive"))
        #expect(!states("muted").contains("live-polite"))
        #expect(nodes["blank"]?["role"] as? String == "status")
        #expect(nodes["blank"]?["name"] as? String == "Sync complete")
        #expect(nodes["blank"]?["description"] as? String == "Up to date")
        #expect(states("blank").contains("live-polite"))
    }

    @Test func callbacksReachToastAndRegion() throws {
        struct Model {
            var hovered = false, focused = false
            var overRegion = false, regionFocused = false
            var escapes = 0
        }
        let rt = Runtime(state: Model(), viewport: Vec2(480, 320)) { _, _ in
            let toast = Headless.Toast<Model>("job").label("Running")
                .onHoverChange { state, hovered, _ in state.hovered = hovered }
                .onFocusWithinChange { state, focused, _ in state.focused = focused }
                .onEscape { state, _ in state.escapes += 1 }
                .content(col().size(240, 56).child(el().key("undo").label("Undo")
                    .role(.button).focusable().size(60, 24))).build()
            let region = Headless.ToastRegion<Model>().key("custom-region").label("Alerts")
                .onHoverChangeHandler(.fromErased { access, inside, _ in
                    access.downcast(Model.self) { $0.overRegion = inside }
                })
                .onFocusWithinChangeHandler(.fromErased { access, focused, _ in
                    access.downcast(Model.self) { $0.regionFocused = focused }
                })
                .pin(left: 16, top: 16, right: .nan, bottom: .infinity).gap(-1).toast(toast).build()
            return col().wFull().hFull().child(region)
        }
        _ = rt.frame(at: 0)
        let info = try #require(rt.elements().first { $0.key == "custom-region" })
        #expect(info.label == "Alerts")
        #expect(info.target[0] == 16 && info.target[1] == 16)
        rt.pointerMove(to: Vec2(36, 26), at: 0.1)
        _ = rt.frame(at: 0.2)
        #expect(rt.state.hovered && rt.state.overRegion)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.3)
        _ = rt.frame(at: 0.4)
        #expect(rt.state.focused && rt.state.regionFocused)
        rt.pointerMove(to: Vec2(270, 120), at: 0.5)
        _ = rt.frame(at: 0.6)
        #expect(!rt.state.hovered && !rt.state.overRegion)
        #expect(rt.state.focused && rt.state.regionFocused)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.7)
        _ = rt.frame(at: 0.8)
        #expect(rt.state.escapes == 1)
    }

    @Test func promotionAndTimerPolicyPreserveFrontIdentity() throws {
        var stack = Headless.ToastStack<String>()
        #expect(stack.step(.shown(key: "a", options: "A", secs: 4, now: 0)) == [.wakeAt(4)])
        #expect(stack.step(.shown(key: "a", options: "A+", secs: 5, now: 1)) == [.pulse(1), .wakeAt(6)])
        #expect(stack.step(.shown(key: "b", options: "B", secs: 3, now: 1)) == [.wakeAt(4)])
        #expect(stack.step(.shown(key: "a", options: "A++", secs: 4, now: 1)) == [.wakeAt(4)])
        #expect(stack.entries.map(\.id) == [2, 3])
        #expect(stack.step(.pointerOver(now: 2)).isEmpty)
        #expect(stack.stack.expanded() && stack.nextDue == nil)
        #expect(stack.front?.timer == .paused(left: 3))
        #expect(stack.step(.pressed(now: 2)).isEmpty)
        #expect(stack.step(.pointerLeft(now: 2)).isEmpty)
        #expect(stack.stack == .held(left: true))
        #expect(stack.step(.page(.hidden, now: 3)).isEmpty)
        #expect(stack.step(.released(now: 4)).isEmpty)
        #expect(stack.stack == .collapsed && stack.nextDue == nil)
        #expect(stack.step(.page(.shown, now: 10)) == [.wakeAt(12)])
        #expect(stack.step(.hotkey(now: 11)).isEmpty)
        #expect(stack.step(.escape(now: 14)) == [.wakeAt(15)])
        #expect(stack.step(.tick(now: 14.9995)) == [.closed(2), .wakeAt(16)])
        #expect(stack.step(.dismissed(id: nil, now: 16)).isEmpty)
        #expect(stack.entries.isEmpty)
    }

    @Test func collapsedAndExpandedGeometry() throws {
        var stack = ToastStack<Int>()
        for i in 1...4 { stack.step(.shown(key: "\(i)", options: i, secs: nil, now: 0)) }
        func height(_ id: UInt64) -> Float { 30 + Float(id) * 10 }
        #expect(stack.place(id: 9, height: height) == nil)
        #expect(stack.place(id: 4, height: height) ==
            ToastSlotPlacement(lift: 0, scale: 1, height: 70, content: true, visible: true, index: 0))
        let fourth = try #require(stack.place(id: 1, height: height))
        #expect(!fourth.visible && fourth.lift == 36 && fourth.height == 70)
        stack.step(.pointerOver(now: 1))
        #expect(stack.place(id: 2, height: height) ==
            ToastSlotPlacement(lift: 154, scale: 1, height: 50, content: true, visible: true, index: 2))
        stack.entriesMut { $0.swapAt(0, 3) }
        #expect(stack.front?.id == 1)
    }
}
