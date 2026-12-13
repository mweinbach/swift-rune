import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor @Suite("Browser native view responder protocol")
struct WebNativeViewSyncTests {
    @Test func packetsSuppressStableFramesAndPruneReleasedSlots() throws {
        var slot: NativeView? = NativeView()
        let draw = NativeViewDraw(id: NodeId(1), view: try #require(slot), rect: [20, 40, 100, 60])
        var wire = WebNativeViewSync()
        func packet(_ command: NativeResponderCommand? = nil) throws -> [String: Any]? {
            guard let data = wire.take([draw], scale: 2, documentOffset: 20, command: command) else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        let entries = try #require(try packet()?["slots"] as? [[String: Any]])
        #expect(entries.first?["c"] as? [Double] == [10, 40, 50, 30])
        #expect(try packet() == nil)
        let message = try #require(try packet(.enter(view: draw.viewId, dir: .backward, seq: 13)))
        #expect(message["slots"] == nil)
        let enter = try #require(message["command"] as? [String: Any])
        #expect(enter["kind"] as? String == "enter")
        #expect(enter["seq"] as? Int == 13)
        #expect(enter["backward"] as? Bool == true)
        #expect(enter["id"] as? String == String(draw.viewId.rawValue))
        let reclaim = try #require(try packet(.reclaim(view: nil))?["command"] as? [String: Any])
        #expect(reclaim["kind"] as? String == "reclaim" && reclaim["id"] == nil)
        slot = nil
        #expect(try (packet()?["slots"] as? [Any])?.isEmpty == true)
        #expect(try packet() == nil)
    }

    @Test func queuedTabOutSurvivesAConsumedWake() throws {
        let slot = NativeView()
        slot.updatePlacement(attached: true, occupied: true)
        let host = WebAppHost(spec: AppSpec(size: Vec2(300, 100), state: ()) { _, _ in
            row().sizeFull()
                .child(el().key("slot").size(100, 60).nativeView(slot))
                .child(el().key("next").size(60, 60).focusable())
        })
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        let rt = host.runtime
        rt.tabVisitsControls = true
        _ = try host.renderGPUFrame(at: 0)
        session.finishGPU(true)
        #expect(rt.advanceTabFocus(backward: false))
        _ = session.takeNativeViews()
        let state = try #require(rt.nativeViewState)
        #expect(state.inbox.isEmpty)
        _ = try host.renderGPUFrame(at: 0.1)
        session.finishGPU(true)

        slot.tabbedOut()
        host.appWakeGate.clear()
        #expect(!state.inbox.isEmpty)
        #expect(session.nextDelay(at: 0.2) == 0)
        _ = try host.renderGPUFrame(at: 0.2, allowCycle: true)
        session.finishGPU(true)
        #expect(state.inbox.isEmpty)
        #expect(rt.focusedKey == "next")
        #expect(rt.nativeViewState?.focus.owner == .rune)
    }

    @Test func focusValidationAndTabHandoff() throws {
        let slot = NativeView()
        slot.updatePlacement(attached: true, occupied: true)
        let app = App(title: "Native", size: Vec2(300, 100), state: 0) { _, _ in
            row().sizeFull()
                .child(el().key("slot").size(100, 60).nativeView(slot))
                .child(el().key("next").size(60, 60).focusable())
        }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        let rt = host.runtime
        rt.tabVisitsControls = true
        _ = rt.renderFrame(at: 0)
        #expect(rt.advanceTabFocus(backward: false))
        #expect(rt.focusedKey == "slot")
        let data = try #require(session.takeNativeViews())
        let packet = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let seq = try #require((packet["command"] as? [String: Any])?["seq"] as? Int)
        let id = String(slot.id.rawValue)
        func send(_ event: String, _ target: Any, _ number: Int? = nil) throws -> Bool {
            var value: [String: Any] = ["kind": "native_view_focus", "event": event, "id": target]
            value["seq"] = number
            return session.send(try JSONSerialization.data(withJSONObject: value), at: 0.1)
        }
        #expect(try !send("entered", id))
        #expect(try !send("entered", "0", seq))
        #expect(try !send("entered", id, seq + 1))
        #expect(try !send("clicked_in", "18446744073709551615"))
        _ = try send("entered", slot.id.rawValue, seq)
        #expect(rt.nativeViewState?.focus.owner == .hosted(view: slot.id, confirmed: true))
        #expect(try !send("blurred", "18446744073709551615"))
        #expect(try send("tabbed_out", id))
        #expect(rt.focusedKey == "next")
        #expect(rt.nativeViewState?.focus.owner == .rune)
        #expect(try send("clicked_in", id))
        #expect(rt.focusedKey == "slot")
        #expect(try send("blurred", id))
        #expect(rt.focusedPath == nil)
    }
}
