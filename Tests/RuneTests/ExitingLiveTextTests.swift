import Testing
import RuneMotion
@testable import Rune

@Suite("Exiting live text survives layout compaction")
struct ExitingLiveTextTests {
    private final class State {
        var show = true
        let plain = LiveText("Idle")
        let reflow = LiveText("Idle")
        let wrapped = LiveText("Idle")
        let inline = LiveText("Idle ")
    }

    @Test(arguments: [false, true])
    func updatedDuringExitWithoutStaleLayoutSlots(native: Bool) throws {
        let state = State()
        let rt = Runtime(state: state, viewport: Vec2(400, 600), pixelScale: 1) { s, _ in
            var root: El<State> = col().sizeFull().itemsStart()
            guard s.show else { return root }
            for i in 0..<400 { root = root.child(el().key("f\(i)").size(4, 1)) }
            func exit(_ value: El<State>) -> El<State> {
                value.transition(.opacity).transitionMotion(.instant, Anim(curve: .linear(0.4)))
            }
            root = root.child(exit(text("Idle").key("plain").liveText(s.plain)))
            root = root.child(exit(text("Idle").key("reflow").liveTextReflow(s.reflow)))
            root = root.child(exit(text("Idle").key("wrapped").w(95).wrap().liveTextReflow(s.wrapped)))
            root = root.child(exit(text("Idle ").key("inline")
                .inline(at: 4, slot: InlineBox(width: 14, height: 14), child: el().key("chip").bg(.black))
                .liveText(s.inline)))
            return root
        }
        func frame(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) }
            else { _ = rt.frame(at: time) }
        }
        rt.checkLiveOnly(true)
        frame(0)
        frame(0.016)
        let keys = ["plain", "reflow", "wrapped", "inline"]
        let ids = try keys.map { key in
            try #require(rt.flatNodes.first { $0.key == key }?.nodeId)
        }
        rt.update(at: 0.025) { s, tx in s.show = false; tx.animated() }
        frame(0.03)
        #expect(rt.flatNodes.count == 1)
        #if !BaselineTaffy
        #expect(rt.retainedLayout.storageStats.slotCapacity < 400)
        #endif
        for id in ids {
            #expect(rt.exitingSnapshots[id] != nil)
            #expect(rt.nodeTextLayouts[id] == nil)
        }
        state.plain.set("Busy")
        state.reflow.set("Busy longer")
        state.wrapped.setInstant("Wrapped update during exit")
        state.inline.set("Done now")
        frame(0.046)
        rt.update(at: 0.05) { s, tx in
            s.reflow.setInstant("Still fading")
            tx.liveOnly()
        }
        frame(0.06)
        for (id, value) in zip(ids, ["Busy", "Still fading", "Wrapped update during exit", "Done now"]) {
            let node = try #require(rt.exitingSnapshots[id])
            #expect(node.el.plainText == value)
            #expect(rt.exitingTextLayouts[id]?.box.authText == value)
        }
        for i in 1...12 { frame(0.06 + Double(i) / 16) }
        for id in ids {
            #expect(rt.exitingSnapshots[id] == nil)
            #expect(rt.exitingTextLayouts[id] == nil)
        }
    }
}
