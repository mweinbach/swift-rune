// crates/rune/src/runtime/rest_cold_trim_tests.rs
import Testing
@testable import Rune

@Suite("Post-close reclamation")
struct RuntimeColdTrimTests {
    private struct Cache {
        var rests = 0
        var trims = 0
    }
    private final class Probe {
        weak var slot: RuntimeSlot<Cache>?
    }

    @Test func requestAfterClosingAHeavyViewKeepsTheMountedHeaderAndDoesNotCommit() throws {
        let probe = Probe()
        let runtime = Runtime<Bool>(state: true, viewport: Vec2(800, 600)) { open, _ in
            let slot = runtimeSlotWithTrim(
                Cache.init, rest: { slot, _ in slot.rests += 1 }, trim: { slot, _ in slot.trims += 1 })
            probe.slot = slot
            var root: El<Bool> = col().key("root").size(800, 600)
                .child(memo("mounted-header", deps: 1) {
                    el().key("hdr").h(24).child(text("Mounted workspace header").key("hdr_text"))
                })
                .child(el().key("close_btn").size(80, 28).onPress { state, tx in
                    state = false
                    tx.instant()
                    tx.requestColdTrim()
                })
            if open {
                var heavy: El<Bool> = col().key("heavy_view").size(780, 500).scrollY()
                for i in 0..<240 {
                    heavy = heavy.child(memo("heavy-row-\(i)", deps: i) {
                        el().key("hr\(i)").h(20)
                            .child(text("Code review line \(i), loading workspace assets"))
                    })
                }
                root = root.child(heavy)
            }
            return root
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.memo.len >= 241)
        let system = runtime.textSystem
        let desktop = ParagraphState.keepsWarmLayouts
        let target: UInt64 = desktop ? 1_700_000 : 160 << 10
        let body = String(repeating: "let value = compute_diff_hunk(line_index, &source_buffer, &target_buffer) ", count: 4)
        for i in 0..<1_024 {
            if system.cachedLayoutBytes >= target { break }
            _ = system.layoutKeyed(text: "line \(i) " + body, style: TextStyle(size: 14),
                                   maxWidth: 600, pixelScale: 1, emitGlyphs: false)
        }
        system.endCommit()
        try runtime.tryClick("close_btn")
        _ = runtime.frame(at: 1.0 / 60)
        #expect(!runtime.state && runtime.flatNodes.count < 16)
        let before = system.cachedLayoutBytes
        let memos = runtime.memo.len
        #expect(memos >= 100)
        if desktop {
            #expect(before >= target && before <= 2 << 20)
            runtime.trimUnused()
            #expect(system.cachedLayoutBytes == before)
            #expect(runtime.memo.len == memos)
        }
        let companion = try #require(probe.slot)
        let trims = companion.value.trims
        let commits = runtime.commitCount
        let builds = runtime.memo.builds
        #expect(runtime.applyPendingColdTrim())
        #expect(!runtime.applyPendingColdTrim())
        #expect(system.cachedLayoutBytes <= (512 << 10) + (64 << 10))
        #expect(runtime.memo.len == 1 && runtime.memo.coldBytes == 0)
        #expect(companion.value.trims == trims + 1)
        #expect(companion.value.rests == 0)
        #expect(!runtime.needsCommit && runtime.commitCount == commits)
        _ = runtime.frame(at: 2.0 / 60)
        #expect(runtime.commitCount == commits)
        #expect(runtime.memo.len == 1 && runtime.memo.builds == builds)
    }

    @Test func aClosedLabelCannotRetireAMountedOrAnimatingCopy() throws {
        let runtime = Runtime(state: true, viewport: Vec2(300, 200), pixelScale: 1) { open, _ in
            var root: El<Bool> = col().sizeFull()
                .child(text("Shared heading").key("keep").size(200, 24))
            if open {
                root = root
                    .child(text("Shared heading").key("close").size(200, 24).transition(.none))
                    .child(text("Exiting label").key("fade").size(200, 24).transition(.opacity))
                    .child(text("Exiting label").key("close-copy").size(200, 24).transition(.none))
                    .child(text("Now closed").key("gone").size(200, 24).transition(.none))
            }
            return root
        }
        _ = runtime.frame(at: 0)
        let system = runtime.textSystem
        func box(_ key: String) throws -> TextLayoutBox {
            let node = try #require(runtime.flatNodes.first { $0.key == key })
            return try #require(runtime.nodeTextLayouts[node.nodeId]?.box.cachedGeometry)
        }
        let heading = try box("keep")
        let fading = try box("fade")
        let closed = try box("gone")
        let fadeID = try #require(runtime.flatNodes.first { $0.key == "fade" }?.nodeId)
        _ = runtime.frame(at: 1)
        runtime.update(at: 1.1) { open, tx in
            open = false
            tx.requestColdTrim()
        }
        _ = runtime.frame(at: 1.1)
        try #require(runtime.exitingTextLayouts[fadeID] != nil)
        #expect(runtime.applyPendingColdTrim())
        #expect(heading.lastUsedCommit == fading.lastUsedCommit)
        #expect(closed.lastUsedCommit < heading.lastUsedCommit)
        #expect(system.cachedLayoutBox(for: heading.shapeKey)?.cachedGeometry === heading)
        #expect(system.cachedLayoutBox(for: fading.shapeKey)?.cachedGeometry === fading)
        // This test also holds a caller-owned reference to the settled row.
        #expect(system.cachedLayoutBox(for: closed.shapeKey)?.cachedGeometry === closed)
    }

    @Test func producerTurnWaitsForCommitAndTrimsTheRendererExactlyOnce() {
        let runtime = Runtime(state: false, viewport: Vec2(40, 40)) { state, _ in
            text(state ? "Open" : "Closed")
        }
        _ = runtime.frame(at: 0)
        runtime.update { value, tx in
            value = true
            tx.requestColdTrim()
        }
        var calls = 0
        runtime.finishWindowColdTrim(framed: false) { calls += 1 }
        #expect(calls == 0)
        _ = runtime.frame(at: 0.1)
        runtime.finishWindowColdTrim(framed: true) {
            calls += 1
            #expect(!runtime.takeColdTrim())
        }
        runtime.finishWindowColdTrim(framed: true) { calls += 1 }
        #expect(calls == 1)
        runtime.companions.requestColdTrim()
        runtime.finishWindowColdTrim(framed: false) { calls += 1 }
        #expect(calls == 2)
    }

    @Test func mergedTransactionsCoalesceWithoutAffectingOtherWindows() {
        let a = Runtime(state: (), viewport: Vec2(40, 40)) { _, _ in el() }
        let b = Runtime(state: (), viewport: Vec2(40, 40)) { _, _ in el() }
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)
        var separate = Tx()
        separate.requestColdTrim()
        a.update { _, tx in
            tx.merge(separate)
            tx.merge(Tx())
            tx.requestColdTrim()
        }
        #expect(!b.takeColdTrim())
        #expect(a.takeColdTrim())
        #expect(!a.takeColdTrim())
        #expect(!a.applyPendingColdTrim())
    }
}
