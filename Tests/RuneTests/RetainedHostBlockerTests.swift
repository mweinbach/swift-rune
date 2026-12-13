import Testing
@testable import Rune

@Suite("Retained presenter host ordering and lifecycle regressions")
struct RetainedHostBlockerTests {
    private struct Clicks {
        var retained = 0
        var overlay = 0
    }

    @Test func overflowKeepsTheTopmostPopoverAndRejectsUnderlyingRetainedHits() throws {
        let rt = Runtime(state: Clicks(), viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            var root: El<Clicks> = el().sizeFull().bg(.white)
                .child(el().key("ret").absolute(x: 20, y: 20).size(120, 80).bg(.black)
                    .onPress { clicks, _ in clicks.retained += 1 }
                    .retainedLayer(RetainedLayerSpec(id: 50)))
            for i in 0..<600 {
                let x = 200 + Float(i % 30) * 4
                let y = 10 + Float(i / 30) * 4
                root = root.child(el().key("cover-\(i)").absolute(x: x, y: y).size(3, 3).hit())
            }
            return root.child(el().key("popup").absolute(x: 10, y: 10).size(140, 100).bg(.white)
                .onPress { clicks, _ in clicks.overlay += 1 })
        }
        _ = rt.renderFrame(at: 0)
        let content = try #require(rt.presentLayerContent(50))
        #expect(content.occludersOverflowed)
        #expect(content.overlayOccluders.count == 512)
        let point = Vec2(60, 50)
        guard case .miss = rt.presentHitTest(.press(point, eventTimeS: 0)) else {
            Issue.record("An incomplete occluder list must fail closed")
            return
        }
        rt.pointerDown(at: point, at: 0)
        rt.pointerUp(at: point, at: 0)
        _ = rt.renderFrame(at: 0)
        #expect(rt.state.overlay == 1)
        #expect(rt.state.retained == 0)
    }

    @Test func retainedHelpMovesWithTheLayerAndIgnoresItsClickableAncestor() throws {
        let rt = Runtime(state: false, viewport: Vec2(360, 200), pixelScale: 1) { covered, _ in
            var parent: El<Bool> = el().key("card").absolute(x: 10, y: 10).size(150, 80).bg(.white)
                .onPress { _, _ in }
                .child(el().key("child").absolute(x: 10, y: 10).size(80, 30)
                    .bg(.black).help("Child help").helpDelay(0.1))
            if covered {
                parent = parent.child(el().key("blocker").absolute(x: 10, y: 10).size(80, 30)
                    .bg(.white).onPress { _, _ in })
            }
            let spec = RetainedLayerSpec(id: 120).withTranslation(Vec2(100, 30))
            return el().sizeFull().bg(.white).child(parent.retainedLayer(spec))
        }
        _ = rt.renderFrame(at: 0)
        let content = try #require(rt.presentLayerContent(120))
        #expect(!content.helpTargets.isEmpty)
        let base = Vec2(50, 32), moved = Vec2(150, 65)
        rt.pointerMove(to: base, at: 0)
        #expect(!rt.helpTargetChanges(at: base))
        rt.pointerMove(to: moved, at: 0)
        #expect(rt.helpTargetChanges(at: moved))
        _ = rt.renderFrame(at: 0.01)
        _ = rt.renderFrame(at: 0.25)
        #expect(rt.helpTooltip()?.text == "Child help")
        rt.update(at: 0.26) { covered, tx in covered = true; tx.instant() }
        _ = rt.renderFrame(at: 0.26)
        _ = rt.renderFrame(at: 1.26)
        #expect(rt.helpTooltip() == nil)
    }

    @Test func stationaryPointerTracksRetainedHelpOnPropertyUpdates() throws {
        let rt = Runtime(state: (), viewport: Vec2(360, 200), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
                .child(el().key("help").absolute(x: 10, y: 10).size(80, 35)
                    .bg(.black).help("Moved").helpDelay(0.1).retainedLayer(RetainedLayerSpec(id: 7)))
        }
        _ = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(180, 65), at: 0)
        _ = rt.renderFrame(at: 0)
        #expect(!rt.isTooltipWaiting)
        _ = try #require(rt.presentSendProperty(.setTranslation(id: 7, target: Vec2(140, 40), spring: nil)))
        _ = rt.renderFrame(at: 0.01)
        #expect(rt.isTooltipWaiting)
        _ = rt.renderFrame(at: 0.25)
        let visible = rt.renderFrame(at: 0.5)
        #expect(rt.helpTooltip()?.text == "Moved")
        #expect(visible.instances.contains { $0.params.y == KIND_GLYPH })
        #expect(visible.marks.count == visible.instances.count)
        _ = try #require(rt.presentSendProperty(.setTranslation(id: 7, target: .zero, spring: nil)))
        _ = rt.renderFrame(at: 0.55)
        _ = rt.renderFrame(at: 1)
        #expect(rt.helpTooltip() == nil)
    }

    @Test func repeatedDrawableSubmissionsKeepFirstTargetAndFirstConfirmation() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
                .child(el().key("card").absolute(x: 20, y: 10).size(80, 50).bg(.black)
                    .retainedLayer(RetainedLayerSpec(id: 4)))
        }
        _ = rt.renderFrame(at: 0)
        let frame = try #require(rt.presentLatestFrame()?.frameId)
        let bridge = try #require(rt.presentBridge)
        let epoch = bridge.epoch
        bridge.noteHostFrameEncoded(frameSeq: 1, drawableSeq: 201, presentsAt: epoch + 0.008)
        bridge.noteHostFrameEncoded(frameSeq: 2, drawableSeq: 202, presentsAt: epoch + 0.016)
        let target = try #require(rt.presentFrameTiming(frame)?.targetPresentS)
        #expect(abs(target - 0.008) < 0.0001)
        #expect(!bridge.applyDrawableOutcome(201, outcome: .discarded))
        #expect(rt.presentFrameStatus(frame) == .submitted)
        #expect(bridge.applyDrawableOutcome(202, outcome: .presented(epoch + 0.012)))
        #expect(rt.presentFrameStatus(frame) == .confirmed)
        let count = rt.presentStats()?.confirmedFrames
        #expect(!rt.presentConfirmFrame(frame, actualPresentS: 0.024))
        let actual = try #require(rt.presentFrameTiming(frame)?.confirmedPresentS)
        #expect(abs(actual - 0.012) < 0.0001)
        #expect(rt.presentStats()?.confirmedFrames == count)
    }

    @Test func churnPrunesRetiredGenerationsAndReinsertionAdvancesPastTheFloor() throws {
        let rt = Runtime(state: UInt64(1), viewport: Vec2(240, 120), pixelScale: 1) { base, _ in
            var root: El<UInt64> = el().sizeFull()
            for i in 0..<8 {
                let id = base + UInt64(i)
                root = root.child(el().key("row-\(id)").absolute(x: 0, y: Float(i * 10)).size(80, 8)
                    .bg(.black).onPress { _, _ in }.retainedLayer(RetainedLayerSpec(id: RetainedLayerId(id))))
            }
            return root
        }
        _ = rt.renderFrame(at: 0)
        let first = try #require(rt.presentLatestFrame()?.layer(1)?.generation)
        for batch in 1...80 {
            rt.update(at: 0) { base, tx in base = UInt64(1 + batch * 8); tx.instant() }
            _ = rt.renderFrame(at: 0)
        }
        let before = try #require(rt.presentBridge?.genTableLens)
        #expect(before.layers <= 520)
        #expect(before.targets <= 4104)
        rt.rest()
        let rested = try #require(rt.presentBridge?.genTableLens)
        #expect(rested.layers == 8)
        #expect(rested.targets == 8)
        rt.update { base, tx in base = 1; tx.instant() }
        _ = rt.renderFrame(at: rt.currentTime)
        let reinserted = try #require(rt.presentLatestFrame()?.layer(1)?.generation)
        #expect(reinserted > first)
    }
}
