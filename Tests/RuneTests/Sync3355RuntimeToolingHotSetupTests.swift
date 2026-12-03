import Foundation
import Testing
@testable import Rune

/// `hot_tests.rs` (`fde24b224`): a live edit re-runs `setup` before the patched view recommits,
/// with the window's `TextSystem` lent and a working waker; normal frames never re-run it.
/// Swift's live edit is `Runtime.hotSwap` (the host's patch boundary).
@Suite("Sync3355RuntimeToolingHotSetupTests", .serialized)
struct Sync3355RuntimeToolingHotSetupTests {
    private final class Box: @unchecked Sendable {
        var setups = 0
        var lentWindowText = [Bool]()
        var seenInView = 0
        var wakes = 0
    }

    private struct S { var bumps = 0 }

    @Test("hot swap re-runs setup before the view, with the window TextSystem lent and a working waker")
    func hotPatchRerunsSetupBeforeViewWithWindowTextSystem() {
        let box = Box()
        let waker = Waker { box.wakes += 1 }
        let rt = Runtime<S>(state: S(), viewport: Vec2(240, 80), pixelScale: 1.0, waker: waker) { _, _ in
            el().key("setup-\(box.setups)").child(text("Hot setup text"))
        }
        let setup: (Waker) -> Void = { [weak rt] wake in
            box.setups += 1
            box.lentWindowText.append(ThreadTextMeasurer.current.lent === rt?.textSystem)
            if box.setups == 2 { wake.wake() }
        }
        // Startup: the host runs setup once and keeps it for live edits (`RuntimeHooks::setup`).
        rt.hotSetupHook = setup
        #expect(rt.hasHotSetup)
        TextMeasure.withLentSystem(rt.textSystem) { setup(rt.waker) }
        _ = rt.frame(at: 0.0)
        #expect(box.setups == 1, "a normal frame does not re-run setup")
        #expect(rt.elements().contains { $0.key == "setup-1" })

        // A live edit re-runs setup once, before the patched view commits.
        rt.hotSwap(at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(box.setups == 2, "hot swap re-runs setup once")
        #expect(rt.elements().contains { $0.key == "setup-2" }, "the patched view sees what setup did")
        #expect(box.lentWindowText.last == true, "setup measures with the window's TextSystem")
        #expect(box.wakes >= 1, "setup keeps a working waker on re-run")

        // Later frames without another swap must not re-run setup.
        rt.update { s, _ in s.bumps += 1 }
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(box.setups == 2, "later frames do not re-run setup until the next live edit")

        // A second swap re-runs it again.
        rt.hotSwap(at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(box.setups == 3)
    }

    @Test("a swap that brings a new setup runs the new body, and no setup means nothing re-runs")
    func swapReplacesSetupBody() {
        let box = Box()
        let rt = Runtime<S>(state: S(), viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in
            el().size(20, 20)
        }
        #expect(!rt.hasHotSetup)
        rt.hotSwap(at: 0.0)
        #expect(box.setups == 0)

        rt.hotSetupHook = { _ in box.setups += 1 }
        rt.hotSwap(setup: .some({ _ in box.setups += 10 }), at: 1.0 / 60.0)
        #expect(box.setups == 10, "the swapped-in setup runs, not the startup one")
        rt.hotSwap(at: 2.0 / 60.0)
        #expect(box.setups == 20, "it stays the setup for later swaps")
    }

    @Test("scene hover and focus recorded by a re-run setup apply after the commit")
    func hotSetupSceneSetupMerges() {
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 100), pixelScale: 1.0) { _, _ in
            row().child(el().key("a").size(40, 40).focusable()).child(el().key("b").size(40, 40).focusable())
        }
        _ = rt.frame(at: 0.0)
        rt.hotSetupHook = { _ in sceneFocus("b", ring: true) }
        rt.hotSwap(at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.focusedKey == "b", "setup's sceneFocus lands like a scene's")
    }
}
