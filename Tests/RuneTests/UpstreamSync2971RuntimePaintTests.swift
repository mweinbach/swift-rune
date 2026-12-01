import Foundation
import Testing
@testable import Rune
@testable import RuneMotion
@testable import RuneRef

/// Upstream sync parity tests for Wave B commits (`17fec8d01`, `64e388254`, `d9adc6b68`, `419e0c3a5`):
/// - `17fec8d01`: `TxCommit.settleKeepScroll` / `pinsBottom`, `PendingSettle`, `Runtime.settleReveal()`,
///   and preserving scrolled-up `stickBottom` viewports across window reveal / uncover settles.
/// - `64e388254`: memo-reused `scale` track retention, `RetainedLabelDraws` margin/lead/complete/empty
///   guards and zero-crossing parity, `PaintState` scratch rest cleanup, and `holdPress` hover dirtiness.
/// - `d9adc6b68`: unquantized `El.pixelSnap(false)` coords for `exactRect` and standalone icons.
/// - `419e0c3a5`: once-logged over-limit inline layer fallback and `PixelCheckArmCoordinator` damage-lock release.
@Suite("Upstream Sync 2971 Runtime & Paint Parity", .serialized)
struct UpstreamSync2971RuntimePaintTests {

    // MARK: - 17fec8d01: TxCommit.settleKeepScroll, PendingSettle, and Runtime.settleReveal()

    @Test("TxCommit.settleKeepScroll snaps and lands without pinning stick-to-bottom viewports (17fec8d01)")
    func txCommitSettleKeepScrollSemantics() {
        #expect(TxCommit.settleKeepScroll.snaps)
        #expect(TxCommit.settleKeepScroll.lands)
        #expect(!TxCommit.settleKeepScroll.pinsBottom)

        #expect(TxCommit.settle.pinsBottom)
        #expect(TxCommit.settleAnimated.pinsBottom)
        #expect(!TxCommit.animate.pinsBottom)
        #expect(!TxCommit.instant.pinsBottom)
        #expect(!TxCommit.unprompted.pinsBottom)

        // `snap(true)` preserves `.settleKeepScroll` instead of upgrading to `.settle`.
        #expect(TxCommit.settleKeepScroll.snap(true) == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.instant() == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.withoutInput() == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.snap(false) == .settleAnimated)

        // Merge rules: only a pinning commit upgrades `.settleKeepScroll` to `.settle`.
        #expect(TxCommit.settleKeepScroll.merge(.animate) == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.merge(.instant) == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.merge(.unprompted) == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.merge(.settleKeepScroll) == .settleKeepScroll)
        #expect(TxCommit.settleKeepScroll.merge(.settle) == .settle)
        #expect(TxCommit.settleKeepScroll.merge(.settleAnimated) == .settle)
        #expect(TxCommit.settle.merge(.settleKeepScroll) == .settle)
    }

    @Test("PendingSettle: settleReveal never downgrades an explicit settleAll (17fec8d01)")
    func pendingSettlePriority() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in
            el().size(100, 100)
        }
        _ = rt.frame(at: 0.0)
        #expect(rt.pendingSettle == .none)

        rt.settleReveal()
        #expect(rt.pendingSettle == .keepScroll)

        rt.settleAll()
        #expect(rt.pendingSettle == .pinBottom)

        // Subsequent reveal settle must not downgrade `.pinBottom` back to `.keepScroll`.
        rt.settleReveal()
        #expect(rt.pendingSettle == .pinBottom)
    }

    @Test("uncovering_a_window_preserves_scrolled_up_stick_bottom_position (17fec8d01)")
    func uncoveringAWindowPreservesScrolledUpStickBottomPosition() throws {
        func listView(_ rows: Int, _: inout Cx<Int>) -> El<Int> {
            var stack: El<Int> = col().key("stack").wFull().growth(GrowthSpec()).virtualize(40.0)
            for i in 0..<rows {
                stack = stack.child(el().key("r\(i)").wFull().h(40.0))
            }
            return col()
                .key("scroll")
                .size(200.0, 200.0)
                .scroll(ScrollSpec(stickBottom: true))
                .child(stack)
        }

        let rt = Runtime(state: 60, viewport: Vec2(200, 200), pixelScale: 1.0, systemDark: true, view: listView)
        var t = 0.0
        _ = rt.frame(at: t)
        t += 1.0 / 120.0
        _ = rt.frame(at: t)
        #expect(rt.scrollAtBottom(forKey: "scroll") == true)

        // Scroll up into the middle of the list and let the wheel settle.
        for _ in 0..<5 {
            t += 1.0 / 120.0
            rt.wheel(WheelEvent(dy: 240.0), at: Vec2(100, 100), now: t)
            _ = rt.frame(at: t)
        }
        for _ in 0..<60 {
            t += 1.0 / 120.0
            _ = rt.frame(at: t)
        }

        func scrollY() throws -> Float {
            let node = try #require(rt.flatNodes.first { $0.key == "scroll" })
            return rt.scrollOffsets[node.path]?.y ?? 0
        }

        #expect(rt.scrollAtBottom(forKey: "scroll") == false)
        let beforeOffset = try scrollY()
        #expect(beforeOffset > 0.0 && beforeOffset < 2000.0, "scrolled up: \(beforeOffset)")

        // Window becomes covered (e.g. macOS WindowEvent::Occluded(true)) while new rows arrive.
        rt.setLiveVisible(false, at: t)
        rt.update(at: t) { rows, _ in rows = 65 }
        _ = rt.coveredWake(at: t)

        // Window uncovers (WindowEvent::Occluded(false)) and also receives focus on the same frame.
        t += 1.0 / 120.0
        rt.setLiveVisible(true, at: t)
        rt.settleReveal()
        rt.windowFocus(true, at: t)
        _ = rt.frame(at: t)

        #expect(rt.scrollAtBottom(forKey: "scroll") == false, "uncover must not re-pin a scrolled-up viewport")
        let afterOffset = try scrollY()
        #expect(abs(afterOffset - beforeOffset) < 0.5, "scroll position drifted across uncover: \(beforeOffset) -> \(afterOffset)")

        // Explicit `settleAll()` still re-pins a scrolled-up `stickBottom` viewport.
        t += 1.0 / 120.0
        rt.settleAll()
        _ = rt.frame(at: t)
        #expect(rt.scrollAtBottom(forKey: "scroll") == true, "explicit settleAll still pins stickBottom viewports")

        // Now test the pinned case: a reader already at the bottom stays pinned across uncover.
        t += 1.0 / 120.0
        rt.update(at: t) { _, tx in tx.scrollToBottomInstant("scroll") }
        _ = rt.frame(at: t)
        #expect(rt.scrollAtBottom(forKey: "scroll") == true)

        rt.setLiveVisible(false, at: t)
        rt.update(at: t) { rows, _ in rows = 75 }
        _ = rt.coveredWake(at: t)

        t += 1.0 / 120.0
        rt.setLiveVisible(true, at: t)
        rt.settleReveal()
        _ = rt.frame(at: t)

        #expect(rt.scrollAtBottom(forKey: "scroll") == true, "an already-pinned viewport still lands at the bottom on uncover")
        #expect(!rt.isAnimating, "uncovering lands growth without leftover motion")
    }

    @Test("CoveredWindowDriver uncover uses settleReveal and preserves scrolled-up stickBottom (17fec8d01)")
    func coveredWindowDriverUncoverPreservesScrolledUpStickBottom() throws {
        let rt = Runtime<Int>(state: 40, viewport: Vec2(200, 200), pixelScale: 1.0) { rows, _ in
            var stack: El<Int> = col().key("stack").wFull()
            for i in 0..<rows {
                stack = stack.child(el().key("r\(i)").wFull().h(40.0))
            }
            return col().key("scroll").size(200, 200).scroll(ScrollSpec(stickBottom: true)).child(stack)
        }
        var t = 0.0
        _ = rt.frame(at: t)
        t += 1.0 / 120.0
        _ = rt.frame(at: t)
        #expect(rt.scrollAtBottom(forKey: "scroll") == true)

        for _ in 0..<4 {
            t += 1.0 / 120.0
            rt.wheel(WheelEvent(dy: 200.0), at: Vec2(100, 100), now: t)
            _ = rt.frame(at: t)
        }
        for _ in 0..<40 {
            t += 1.0 / 120.0
            _ = rt.frame(at: t)
        }
        let scrollPath = try #require(rt.flatNodes.first { $0.key == "scroll" }).path
        let before = rt.scrollOffsets[scrollPath]?.y ?? 0
        #expect(rt.scrollAtBottom(forKey: "scroll") == false)

        var driver = CoveredWindowDriver()
        #expect(driver.setOccluded(true, runtime: rt, at: t) == .rest)
        rt.update(at: t) { rows, _ in rows = 45 }
        _ = driver.step(rt, at: t)
        t += 1.0 / 120.0
        #expect(driver.setOccluded(false, runtime: rt, at: t) == .redraw)
        #expect(rt.pendingSettle == .keepScroll)
        _ = rt.frame(at: t)

        #expect(rt.scrollAtBottom(forKey: "scroll") == false)
        let after = rt.scrollOffsets[scrollPath]?.y ?? 0
        #expect(abs(after - before) < 0.5)
    }

    @Test("WebAppHost.handleVisibility settles reveal without pinning scroll (17fec8d01)")
    @MainActor
    func webAppHostVisibilitySetsRevealSettle() {
        let spec = AppSpec<Int>(title: "Vis", size: Vec2(200, 200), state: 0) { _, _ in
            el().size(200, 200)
        }
        let host = WebAppHost(spec: spec)
        _ = host.runtime.frame(at: 0.0)
        #expect(host.handleVisibility(visible: false, focused: false, at: 0.1) == .hide)
        #expect(host.handleVisibility(visible: true, focused: true, at: 0.2) == .show)
        #expect(host.runtime.pendingSettle == .keepScroll)
    }

    // MARK: - 64e388254: scale track reuse, RetainedLabelDraws, scratch rest, and holdPress

    @Test("memo_reused_node_mid_scale_spring_back_to_one_keeps_scale_track (64e388254)")
    func memoReusedNodeMidScaleSpringBackToOneKeepsScaleTrack() throws {
        struct S {
            var useMemo: Bool
            var zoomed: Bool
            var tick: UInt32
        }
        func view(_ s: S, _: inout Cx<S>) -> El<S> {
            let k: Float = s.zoomed ? 1.25 : 1.0
            let badge: El<S> = s.useMemo
                ? memo("badge", s.zoomed) {
                    el().key("badge").size(80.0, 32.0).bg(.white).scale(k)
                }
                : el().key("badge").size(80.0, 32.0).bg(.white).scale(k)
            return col().wFull().hFull().gap(8.0).children([
                text("t=\(s.tick)").key("hdr"),
                badge,
            ])
        }

        let memoRt = Runtime(state: S(useMemo: true, zoomed: true, tick: 0), viewport: Vec2(240, 160), pixelScale: 1.0, systemDark: true, view: view)
        let freshRt = Runtime(state: S(useMemo: false, zoomed: true, tick: 0), viewport: Vec2(240, 160), pixelScale: 1.0, systemDark: true, view: view)
        var t = 0.0

        func stepBoth(_ dt: Double, _ label: String, _ mutate: (Runtime<S>) -> Void) throws {
            t += dt
            for rt in [memoRt, freshRt] {
                mutate(rt)
                _ = rt.frame(at: t)
            }
            let a = try #require(memoRt.elements().first { $0.key == "badge" })
            let b = try #require(freshRt.elements().first { $0.key == "badge" })
            #expect(abs(a.scale - b.scale) < 1e-3, "\(label): memo scale \(a.scale) != fresh scale \(b.scale)")
        }

        try stepBoth(0.0, "mount-1.25") { _ in }
        try stepBoth(1.0 / 60.0, "spring-to-1.0-start") { rt in
            rt.update(at: t) { s, tx in
                s.zoomed = false
                tx.animated()
            }
        }
        try stepBoth(1.0 / 60.0, "mid-spring") { _ in }
        let mid = try #require(memoRt.elements().first { $0.key == "badge" }).scale
        #expect(mid > 1.02 && mid < 1.24, "expected mid-spring scale, got \(mid)")

        try stepBoth(1.0 / 60.0, "memo-reused-mid-spring") { rt in
            rt.update(at: t) { s, tx in
                s.tick += 1
                tx.instant()
            }
        }
        let after = try #require(memoRt.elements().first { $0.key == "badge" }).scale
        #expect(after > 1.01, "memo reuse mid-spring must keep P_SCALE instead of popping to 1.0: \(after)")

        for f in 0..<45 {
            try stepBoth(1.0 / 60.0, "settle-\(f)") { _ in }
        }
    }

    @Test("underscore zero-crossing at 2x and centered wrap overflow match uncached bit-for-bit (64e388254)")
    func underscoreZeroCrossingAt2xAndCenteredWrapOverflowMatchUncached() throws {
        func yView(_ y: Float, _: inout Cx<Float>) -> El<Float> {
            let style = TextStyle(size: 62.5, weight: 400.0, lineHeight: 80.0, family: .monospace)
            return col().wFull().hFull().child(
                El<Float>().mt(y).child(text("___\n___").font(style).key("u"))
            )
        }

        let probe = Runtime(state: Float(0.0), viewport: Vec2(240, 240), pixelScale: 2.0, systemDark: true, view: yView)
        probe.fontSmoothing = .off
        _ = probe.renderFrame(at: 0.0)
        let uNode = try #require(probe.flatNodes.first { $0.key == "u" })
        let uBox = try #require(probe.nodeTextLayouts[uNode.nodeId])
        let baseline = try #require(uBox.box.shaped.lineBaselinesPx.first)
        let y0Pt = (0.5 - baseline) * 0.5
        let y1Pt = (-0.5 - baseline) * 0.5

        let cached = Runtime(state: y0Pt, viewport: Vec2(240, 240), pixelScale: 2.0, systemDark: true, view: yView)
        let uncached = Runtime(state: y0Pt, viewport: Vec2(240, 240), pixelScale: 2.0, systemDark: true, view: yView)
        cached.fontSmoothing = .off
        uncached.fontSmoothing = .off
        let f0a = cached.renderFrame(at: 0.0)
        uncached.labelDraws.removeAll()
        let f0b = uncached.renderFrame(at: 0.0)
        #expect(f0a.instances == f0b.instances)

        for rt in [cached, uncached] {
            rt.update(at: 1.0 / 120.0) { y, tx in
                y = y1Pt
                tx.instant()
            }
        }
        uncached.labelDraws.removeAll()
        let f1a = cached.renderFrame(at: 1.0 / 120.0)
        let f1b = uncached.renderFrame(at: 1.0 / 120.0)
        #expect(f1a.instances == f1b.instances, "underscore 2x baseline zero-crossing must match uncached bit-for-bit")

        func xView(_ x: Float, _: inout Cx<Float>) -> El<Float> {
            col().wFull().hFull().pl(x).pt(12.0).child(
                text("unbreakableoverflowword")
                    .w(20.0)
                    .wrap(.wrap)
                    .textAlign(.center)
                    .font(TextStyle(size: 14.0, weight: 400.0))
                    .key("cx")
            )
        }

        let cxCached = Runtime(state: Float(60.25), viewport: Vec2(300, 120), pixelScale: 2.0, systemDark: true, view: xView)
        let cxUncached = Runtime(state: Float(60.25), viewport: Vec2(300, 120), pixelScale: 2.0, systemDark: true, view: xView)
        cxCached.fontSmoothing = .off
        cxUncached.fontSmoothing = .off
        let x0a = cxCached.renderFrame(at: 0.0)
        cxUncached.labelDraws.removeAll()
        let x0b = cxUncached.renderFrame(at: 0.0)
        #expect(x0a.instances == x0b.instances)

        var time = 0.0
        for step in 1...120 {
            let nx: Float = 60.25 - Float(step) * 0.5
            time += 1.0 / 120.0
            for rt in [cxCached, cxUncached] {
                rt.update(at: time) { x, tx in
                    x = nx
                    tx.instant()
                }
            }
            cxUncached.labelDraws.removeAll()
            let xa = cxCached.renderFrame(at: time)
            let xb = cxUncached.renderFrame(at: time)
            #expect(xa.instances == xb.instances, "step=\(step) nx=\(nx): wrapped centered overflow x-shift must match uncached bit-for-bit")
        }
    }

    @Test("incomplete or empty RetainedLabelDraws entries never serve translated hits (64e388254)")
    func incompleteOrEmptyTextQuadsEntriesNeverServeTranslatedHits() throws {
        let rt = Runtime(state: (), viewport: Vec2(120, 60), pixelScale: 2.0, systemDark: true) { _, _ in
            text("seed").key("s")
        }
        rt.fontSmoothing = .off
        let frame = rt.renderFrame(at: 0.0)
        let node = try #require(rt.flatNodes.first { $0.key == "s" })
        let shaped = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped)
        let sampleInst = try #require(frame.instances.first { $0.params.y == KIND_GLYPH })
        let sample = RetainedLabelDraws.Draw(instance: sampleInst, page: 0)
        let clip = SIMD4<Float>(0, 0, 240, 120)
        let bounds = SIMD4<Float>(
            sampleInst.rect.x,
            sampleInst.rect.y,
            sampleInst.rect.x + sampleInst.rect.z,
            sampleInst.rect.y + sampleInst.rect.w
        )
        let ink = sampleInst.fill
        let resets = rt.textSystem.glyphAtlas.resets

        func makeEntry(complete: Bool, draws: [RetainedLabelDraws.Draw]) -> RetainedLabelDraws {
            RetainedLabelDraws(
                source: .init(shaped, spans: nil),
                origin: SIMD2(20, 30),
                bounds: bounds,
                margin: 40.0,
                lead: .zero,
                ltrUnindented: true,
                complete: complete,
                ink: ink,
                opacity: 1.0,
                baseline: shaped.lineBaselinesPx.first,
                scale: 2.0,
                smoothing: .off,
                srgb: rt.srgbBlend,
                pages: draws.isEmpty ? [] : [0],
                resets: resets,
                draws: draws
            )
        }

        var outInst: [RenderInstance] = []
        var outMarks: [UInt32] = []
        var outFixups: [GlyphUVFixup] = []

        // Incomplete entry: never hits at same or translated origin.
        let incomplete = makeEntry(complete: false, draws: [sample])
        #expect(!incomplete.replay(
            shaped: shaped, spans: nil, at: SIMD2(20, 30), clip: clip, fade: .zero, visible: clip,
            ink: ink, opacity: 1.0, baseline: shaped.lineBaselinesPx.first, scale: 2.0, smoothing: .off,
            srgb: rt.srgbBlend, atlas: rt.textSystem.glyphAtlas, into: &outInst, marks: &outMarks, fixups: &outFixups
        ))
        #expect(!incomplete.replay(
            shaped: shaped, spans: nil, at: SIMD2(20, 34), clip: clip, fade: .zero, visible: clip,
            ink: ink, opacity: 1.0, baseline: shaped.lineBaselinesPx.first, scale: 2.0, smoothing: .off,
            srgb: rt.srgbBlend, atlas: rt.textSystem.glyphAtlas, into: &outInst, marks: &outMarks, fixups: &outFixups
        ))

        // Complete entry: hits at both same and integer-translated origins.
        let complete = makeEntry(complete: true, draws: [sample])
        #expect(complete.replay(
            shaped: shaped, spans: nil, at: SIMD2(20, 30), clip: clip, fade: .zero, visible: clip,
            ink: ink, opacity: 1.0, baseline: shaped.lineBaselinesPx.first, scale: 2.0, smoothing: .off,
            srgb: rt.srgbBlend, atlas: rt.textSystem.glyphAtlas, into: &outInst, marks: &outMarks, fixups: &outFixups
        ))
        #expect(RetainedLabelDraws.translationDelta(
            from: SIMD2(20, 30), to: SIMD2(20, 34), bounds: bounds, margin: 40.0, lead: .zero,
            ltrUnindented: true, draws: [sample], visible: clip
        ) == SIMD2<Float>(0, 4))

        // Empty-instances entry: matches exact recorded origin only, never translated or zoomed.
        let empty = makeEntry(complete: true, draws: [])
        #expect(empty.replay(
            shaped: shaped, spans: nil, at: SIMD2(20, 30), clip: clip, fade: .zero, visible: clip,
            ink: ink, opacity: 1.0, baseline: shaped.lineBaselinesPx.first, scale: 2.0, smoothing: .off,
            srgb: rt.srgbBlend, atlas: rt.textSystem.glyphAtlas, into: &outInst, marks: &outMarks, fixups: &outFixups
        ))
        #expect(!empty.replay(
            shaped: shaped, spans: nil, at: SIMD2(20, 34), clip: clip, fade: .zero, visible: clip,
            ink: ink, opacity: 1.0, baseline: shaped.lineBaselinesPx.first, scale: 2.0, smoothing: .off,
            srgb: rt.srgbBlend, atlas: rt.textSystem.glyphAtlas, into: &outInst, marks: &outMarks, fixups: &outFixups
        ))
        #expect(!empty.replay(
            shaped: shaped, spans: nil, at: SIMD2(20.5, 30), clip: clip, fade: .zero, visible: clip,
            ink: ink, opacity: 1.0, baseline: shaped.lineBaselinesPx.first, scale: 2.0, smoothing: .off,
            srgb: rt.srgbBlend, atlas: rt.textSystem.glyphAtlas, tk: 1.25, raster: 1.0,
            into: &outInst, marks: &outMarks, fixups: &outFixups
        ))
    }

    @Test("Runtime.rest() clears and shrinks retained label/paint scratch after switching to a textless view (64e388254)")
    func paintStateRestClearsAndShrinksLeafScratchBuffers() {
        func view(_ showText: Bool, _: inout Cx<Bool>) -> El<Bool> {
            if showText {
                let body = String(repeating: "clipped paragraph words ", count: 40)
                return col().wFull().hFull().child(
                    col()
                        .w(620.0)
                        .h(48.0)
                        .scroll(ScrollSpec(stickBottom: false))
                        .child(text(body).w(600.0).wrap(.wrap).font(TextStyle(size: 13.0, weight: 400.0)).key("big"))
                )
            } else {
                return col().wFull().hFull()
            }
        }

        let rt = Runtime(state: true, viewport: Vec2(680, 120), pixelScale: 2.0, systemDark: true, view: view)
        _ = rt.renderFrame(at: 0.0)
        rt.update(at: 1.0 / 60.0) { s, tx in
            s = false
            tx.instant()
        }
        _ = rt.renderFrame(at: 1.0 / 60.0)
        rt.rest(at: 2.0 / 60.0)
        #expect(rt.labelDraws.isEmpty)
        #expect(rt.labelDraws.capacity == 0)
        #expect(rt.elSliceRenderState.pressRestingHitByPath.isEmpty)
    }

    @Test("holdPress and holdSecondaryPress mark hover state dirty (64e388254)")
    func holdPressMarksHoverDirty() {
        let rt = Runtime(state: 0, viewport: Vec2(120, 60), pixelScale: 1.0) { _, _ in
            el().key("btn").size(80, 30).onClick { _ in }.onSecondaryClick { _, _, _ in }
        }
        _ = rt.frame(at: 0.0)
        #expect(!rt.hoverHold.hoverDirty)
        rt.holdPress(path: "/@btn", key: "btn", button: .primary, touch: false)
        #expect(rt.hoverHold.hoverDirty)
        rt.hoverHold.hoverDirty = false
        rt.holdSecondaryPress(path: "/@btn", link: nil, left: false)
        #expect(rt.hoverHold.hoverDirty)
    }

    // MARK: - 419e0c3a5: Over-limit inline layer fallback log-once & pixel_check damage lock release

    @Test("LayerPlanner logs over-limit inline layer fallback exactly once (419e0c3a5)")
    func layerPlannerLogsOverLimitInlineFallbackOnce() {
        final class LogBox: @unchecked Sendable {
            var messages: [String] = []
        }
        let box = LogBox()
        LayerPlannerConstants.resetOverLimitFallbackLogForTesting { msg in
            box.messages.append(msg)
        }
        defer { LayerPlannerConstants.resetOverLimitFallbackLogForTesting(sink: nil) }

        var planner = LayerPlanner()
        let huge = LayerPlanScope(
            begin: 0,
            end: 2,
            parent: nil,
            edges: SIMD4(0, 0, 5000, 200),
            vis: SIMD4(0, 0, 5000, 200),
            opacity: 0.5
        )
        let pools = LayerPoolSnapshot<LayerHeld>(slots: [nil], retained: [], spare: [])
        // Plan twice with bucket exceeding maxTarget=4096: both fall back to .inline, log emits once.
        planner.decide(plan: [huge], pools: pools, budget: 64 * 1024 * 1024, isolate: true, maxDim: 8192, maxTarget: 4096)
        #expect(planner.dispositions == [.inline])
        planner.decide(plan: [huge], pools: pools, budget: 64 * 1024 * 1024, isolate: true, maxDim: 8192, maxTarget: 4096)
        #expect(planner.dispositions == [.inline])

        #expect(box.messages.count == 1)
        let logged = box.messages.first ?? ""
        #expect(logged.contains("exceeds device max_texture_dimension_2d (4096)"))
        #expect(logged.contains("drawing inline without layer isolation"))
    }

    @Test("PixelCheckArmCoordinator releases damage lock during resolve, create, and dispose (419e0c3a5)")
    func pixelCheckArmReleasesDamageLockDuringResolveCreateAndDispose() {
        final class FakeCheck: @unchecked Sendable {
            let id: Int
            init(_ id: Int) { self.id = id }
        }

        let coord = PixelCheckArmCoordinator<FakeCheck>()
        let specA = PixelCheckArmCoordinator<FakeCheck>.Spec(width: 640, height: 480, format: 80)
        let specB = PixelCheckArmCoordinator<FakeCheck>.Spec(width: 800, height: 600, format: 80)

        var createLocksUnlocked: [Bool] = []
        var resolveLocksUnlocked: [Bool] = []
        var disposeLocksUnlocked: [Bool] = []
        var disposedIds: [Int] = []
        var nextId = 0

        // 1. Initial arm creates target outside damageLock.
        coord.arm(
            spec: specA,
            resolve: { _ in resolveLocksUnlocked.append(coord.tryAcquireDamageLockForTesting()) },
            create: { _ in
                createLocksUnlocked.append(coord.tryAcquireDamageLockForTesting())
                nextId += 1
                return FakeCheck(nextId)
            },
            dispose: { check in
                disposeLocksUnlocked.append(coord.tryAcquireDamageLockForTesting())
                disposedIds.append(check.id)
            }
        )
        #expect(coord.isLooped)
        #expect(coord.installedSpec == specA)
        #expect(createLocksUnlocked == [true])
        #expect(resolveLocksUnlocked.isEmpty)
        #expect(disposeLocksUnlocked.isEmpty)

        // 2. Re-arming same spec resolves existing check outside damageLock without recreating.
        coord.arm(
            spec: specA,
            resolve: { _ in resolveLocksUnlocked.append(coord.tryAcquireDamageLockForTesting()) },
            create: { _ in
                createLocksUnlocked.append(coord.tryAcquireDamageLockForTesting())
                nextId += 1
                return FakeCheck(nextId)
            },
            dispose: { check in
                disposeLocksUnlocked.append(coord.tryAcquireDamageLockForTesting())
                disposedIds.append(check.id)
            }
        )
        #expect(resolveLocksUnlocked == [true])
        #expect(createLocksUnlocked == [true])
        #expect(disposeLocksUnlocked.isEmpty)
        #expect(coord.installedSpec == specA)

        // 3. Re-arming changed spec resolves old, disposes old, and creates new all outside damageLock.
        coord.arm(
            spec: specB,
            resolve: { _ in resolveLocksUnlocked.append(coord.tryAcquireDamageLockForTesting()) },
            create: { _ in
                createLocksUnlocked.append(coord.tryAcquireDamageLockForTesting())
                nextId += 1
                return FakeCheck(nextId)
            },
            dispose: { check in
                disposeLocksUnlocked.append(coord.tryAcquireDamageLockForTesting())
                disposedIds.append(check.id)
            }
        )
        #expect(resolveLocksUnlocked == [true, true])
        #expect(createLocksUnlocked == [true, true])
        #expect(disposeLocksUnlocked == [true])
        #expect(disposedIds == [1])
        #expect(coord.installedSpec == specB)
    }
}
