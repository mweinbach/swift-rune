// Recovery boundaries from runtime/frame/drain.rs and runtime/panic_recovery.rs.
import Testing
@testable import Rune

@Suite("A failed action ends its dispatch batch")
struct PanicActionBatchTests {
    private struct Model {
        var seen: [String] = []
    }

    @Test(arguments: [false, true])
    func noSemanticActionAfterFailureInTheSameBatch(_ restart: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 140), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("fail").size(100, 36).onPress { state, tx in
                    state.seen.append("fail")
                    tx.quit()
                    tx.reportPanic("failed press")
                })
                .child(el().key("next").size(100, 36).onPress { state, _ in
                    state.seen.append("next")
                })
        }
        rt.onPanic { state, report, tx in
            state.seen.append(report.details)
            if restart { tx.recoverPanic() }
        }
        let link = AccessibilityLink()
        link.activate()
        link.receive(runtime: rt)
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "fail")?.path)
        let details = "[handler] failed press (element=\(path))"
        try rt.enqueueSemanticAction(.init(id: "fail", action: .press, value: nil, fence: .unfenced))
        try rt.enqueueSemanticAction(.init(id: "next", action: .press, value: nil, fence: .unfenced))
        _ = rt.frame(at: 0.01)
        #expect(rt.state.seen == ["fail", details])
        #expect(rt.isPanicked == !restart)
        #expect(!rt.quitRequested && !rt.accessibilityActivity.hasPendingActions)
        if !restart { rt.recoverPanic(at: 0.02) }
        _ = rt.frame(at: 0.02)
        #expect(rt.state.seen == ["fail", details])
        try rt.enqueueSemanticAction(.init(id: "next", action: .press, value: nil, fence: .unfenced))
        _ = rt.frame(at: 0.03)
        #expect(rt.state.seen == ["fail", details, "next"])
        withExtendedLifetime(link) {}
    }

    @Test(arguments: [false, true])
    func aFailedTouchCannotReinstallItsCaptureAfterCleanup(_ restart: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            el().key("pad").size(200, 100).onTouch { state, event, tx in
                state.seen.append(String(event.id))
                if event.id == 1 { tx.reportPanic("failed touch") }
                return true
            }
        }
        rt.onPanic { state, report, tx in
            state.seen.append(report.details)
            if restart { tx.recoverPanic() }
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "pad")?.path)
        let details = "[handler] failed touch (element=\(path))"
        for id: UInt64 in [1, 2] {
            rt.touch(id: id, phase: .started, at: Vec2(10, 10), time: 0.01)
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.state.seen == ["1", details])
        #expect(rt.touchCaptures.isEmpty && rt.pendingTouches.isEmpty && !rt.touching())
        if !restart { rt.recoverPanic(at: 0.03) }
        _ = rt.frame(at: 0.03)
        rt.touch(id: 3, phase: .started, at: Vec2(12, 12), time: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.seen == ["1", details, "3"])
        #expect(rt.touchCaptures.count == 1 && rt.touchCaptures[3] != nil)
    }

    @Test(arguments: [false, true])
    func cancellationDeliversEveryTerminalSampleUnlessAHandlerFails(_ fail: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            el().size(200, 100).onTouch { state, event, tx in
                if event.phase == .cancelled {
                    state.seen.append(String(event.id))
                    if fail { tx.reportPanic("cancel") } else { tx.cancelPointer() }
                }
                return true
            }
        }
        rt.onPanic { _, _, tx in tx.recoverPanic() }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        for id: UInt64 in [1, 2, 3] {
            rt.touch(id: id, phase: .started, at: Vec2(10, 10), time: 0.01)
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.touchCaptures.count == 3)
        #expect(rt.cancelTouchCaptures(at: 0.03))
        #expect(rt.state.seen == (fail ? ["1"] : ["1", "2", "3"]))
        #expect(rt.touchCaptures.isEmpty && !rt.touching())
    }
}
