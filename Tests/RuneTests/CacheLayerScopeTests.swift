import Testing
import RuneMotion
@testable import Rune

@Suite("Cache validity follows the painted subtree")
@MainActor
struct CacheLayerScopeTests {
    private func id<State>(_ key: String, in rt: Runtime<State>) throws -> NodeId {
        try #require(rt.flatNodes.first { $0.key == key }?.nodeId)
    }

    private func paintPair(
        _ frame: RenderFrame, _ fresh: RenderFrame, with painter: CpuPainter,
        into target: inout CpuBootTarget, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
        let reference = CpuBootScene(frame: fresh)
        var pixels = CpuBootTarget(width: reference.size.0, height: reference.size.1)
        // Cache misses and hits both composite an intermediate RGBA8
        // bitmap. Compare those paths exactly, including fractional alpha.
        _ = try CpuPainter(threads: 1).paint(reference, into: &pixels)
        let equal = pixels.pixels == target.pixels
        #expect(equal, "reused and freshly painted pixels differ", sourceLocation: sourceLocation)

        // The uncached path keeps full precision until the final store.
        // The extra quantization is only allowed on a cacheable layer.
        _ = try CpuBoot.paint(reference, into: &pixels, threads: 1)
        let cached = fresh.instances.contains { $0.params.y == KIND_LAYER && $0.params.w == 1 }
        let worst = zip(target.pixels, pixels.pixels).reduce(0) {
            max($0, abs(Int($1.0) - Int($1.1)))
        }
        #expect(worst <= (cached ? 1 : 0), sourceLocation: sourceLocation)
    }

    @Test func aResidentTextLayerStaysLiveUntilTheLastWordLands() throws {
        func make() -> Runtime<String> {
            Runtime(state: "one", viewport: Vec2(240, 72), pixelScale: 1) { content, _ in
                el().sizeFull().bg(.black).child(
                    col().key("card").size(224, 56).p(4).cache()
                        .child(text(content).key("words").wFull().color(.white).reveal(wordFade: 0.20))
                )
            }
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 240, height: 72)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        var samples = Set<UInt64>()
        var midFade = 0
        for i in 0...24 {
            let now = Double(i) / 30
            if i == 2 {
                for stream in [rt, fresh] {
                    stream.update(at: now) { content, _ in content += " two three four" }
                }
            }
            let frame = rt.renderFrame(at: now)
            try paintPair(frame, fresh.renderFrame(at: now), with: painter, into: &target)
            let words = try id("words", in: rt)
            let fading = rt.wordRevealStore.phases[words]?.isFading == true
            if fading {
                midFade += 1
                #expect(frame.elidedLayers.isEmpty)
                #expect(!frame.instances.contains { $0.params.y == KIND_LAYER && $0.params.w == 1 })
                samples.insert(target.pixels.reduce(0) { $0 &+ UInt64($1) })
            }
            if i == 1 || i == 24 {
                #expect(!fading)
                #expect(!frame.elidedLayers.isEmpty)
            }
        }
        #expect(midFade >= 4)
        #expect(samples.count >= 3)
    }

    @Test func unrelatedFocusKeepsTheRasterButTheNamedRingChangesIt() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(160, 140), pixelScale: 1) { _, _ in
            col().sizeFull().gap(4).p(8)
                .child(el().key("card").size(116, 28).cache().bg(.black)
                    .child(el().key("ring").size(64, 18).focusRingFor("owner", 2, 1, .white)))
                .child(el().key("a").size(100, 20).focusable())
                .child(el().key("b").size(100, 20).focusable())
                .child(el().key("owner").size(100, 20).focusable())
        }
        _ = rt.renderFrame(at: 0)
        let card = try id("card", in: rt)
        let baseline = try #require(rt.elSliceRenderState.nodeCaches[card])
        for (step, key) in ["a", "b", "owner", "a"].enumerated() {
            let path = try #require(rt.flatNodes.first { $0.key == key }?.path)
            let t = Double(step + 1) / 30
            rt.setFocus(path: path, keyboard: true, at: t)
            let output = rt.stepToFrameOutput(at: t)
            _ = rt.buildRenderFrame(frameOut: output, now: t)
            let entry = try #require(rt.elSliceRenderState.nodeCaches[card])
            #expect((entry.paintHash == baseline.paintHash) == (key != "owner"))
            #expect((entry.signature == baseline.signature) == (key != "owner"))
        }
    }

    @Test func viewportDependentChildrenAndProtectedInputsStayLive() throws {
        for caseName in ["sticky", "anchor", "raised", "clip", "blur", "webImage", "secure", "plain"] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(160, 100), pixelScale: 1) { _, _ in
                var child: El<Void> = el().key("item").size(32, 24).bg(.white)
                switch caseName {
                case "sticky": child = child.stickyTop()
                case "anchor": child = child.above("anchor")
                case "raised": child = child.raise()
                case "clip": child = child.clipRounded(6).clipInScroll()
                case "blur": child = child.backdropBlur(3)
                case "webImage": child = child.webImage("data:image/png;base64,")
                case "secure": child = text("secret").size(80, 24).secure()
                default: break
                }
                return col().sizeFull()
                    .child(el().key("anchor").size(18, 16))
                    .child(el().key("card").size(96, 48).cache().child(child))
            }
            _ = rt.renderFrame(at: 0)
            let card = try id("card", in: rt)
            #expect((rt.elSliceRenderState.nodeCaches[card] != nil) == (caseName == "plain"), "\(caseName)")
        }
    }

    @Test func fallbackMaterialsSurviveElisionAndFollowTheOuterTransform() throws {
        let pan = Live<Vec2>(.zero), alpha = Live<Float>(1)
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(200, 110), pixelScale: 1) { _, _ in
                el().sizeFull().bg(.black).child(
                    el().size(80, 60).liveOffset(pan).liveOpacity(alpha).child(
                        col().key("card").size(72, 52).cache().p(4)
                            .child(el().key("material").size(40, 30).systemMaterial(.glass))
                            .child(el().size(20, 10).bg(.white))
                    )
                )
            }
        }
        let rt = make(), reference = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 200, height: 110)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        for i in 0...3 {
            pan.set(Vec2(Float(i * 13), Float(i * 6)))
            alpha.set(i == 2 ? 0.5 : 1)
            let time = Double(i) / 60
            let frame = rt.renderFrame(at: time)
            let fresh = reference.renderFrame(at: time)
            try paintPair(frame, fresh, with: painter, into: &target)
            #expect(frame.materials.count == 1)
            #expect(rt.systemMaterials().count == 1)
            let mat = try #require(frame.materials.first)
            #expect(mat.rect.left == Float(4 + i * 13))
            #expect(mat.rect.top == Float(4 + i * 6))
            #expect(mat.opacity == (i == 2 ? 0.5 : 1))
            #expect(frame.elidedLayers.isEmpty == (i == 0))
        }
        rt.nativeMaterials = true
        let native = rt.renderFrame(at: 1)
        #expect(native.materials.count == 1)
        #expect(native.elidedLayers.isEmpty)
        #expect(!native.instances.contains { $0.params.y == KIND_LAYER && $0.params.w == 1 })
    }
}

extension CacheLayerScopeTests {
    /// Force a real scene walk on each sample, even if the host could re-present a whole frame.
    private func walk<State>(_ rt: Runtime<State>, at time: Double) -> RenderFrame {
        let sample = rt.stepToFrameOutput(at: time)
        return rt.buildRenderFrame(frameOut: sample, now: time, publishHitGeometry: true, fromMountedScene: true)
    }

    @Test func ancestorScrollMovesAResidentCardAndItsHitGeometryWithoutChangingItsContent() throws {
        func make() -> Runtime<Void> {
            let rt = Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
                col().key("outer").sizeFull().scroll().child(
                    el().size(200, 500).shrink(0).child(
                        el().key("card").absolute(x: 10, y: 60).size(80, 32).cache().bg(.black)
                            .child(el().key("button").size(30, 16).bg(.white).focusable())
                    )
                )
            }
            rt.setWheelGlide(false)
            return rt
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 200, height: 120)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let card = try id("card", in: rt)
        let button = try #require(rt.flatNodes.first { $0.key == "button" })
        let baseline = try #require(rt.elSliceRenderState.nodeCaches[card])
        let y = try #require(rt.presentedRectByPath[button.path]?.top)
        let commits = rt.commitCount
        for host in [rt, fresh] {
            host.wheel(WheelEvent(dy: -30), at: Vec2(100, 60), now: 0.01)
        }
        let frame = walk(rt, at: 0.02)
        try paintPair(frame, walk(fresh, at: 0.02), with: painter, into: &target)
        #expect(rt.commitCount == commits)
        let after = try #require(rt.presentedRectByPath[button.path]?.top)
        #expect(abs(after - (y - 30)) < 0.001)
        let entry = try #require(rt.elSliceRenderState.nodeCaches[card])
        #expect(entry.paintHash == baseline.paintHash)
        #expect(frame.elidedLayers.contains { $0.node == card.rawValue && $0.signature == baseline.signature })
    }

    @Test func focusFillFollowsItsOwnerAndStopsAtNestedControls() throws {
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(200, 90), pixelScale: 1) { _, _ in
                row().sizeFull().p(8).gap(8)
                    .child(col().key("owner").size(84, 70).focusable().noFocusRing()
                        .child(el().key("part").size(60, 20).bg(.black).focusFill(.white).cache())
                        .child(el().key("nested").size(60, 20).bg(.black).focusable().noFocusRing()
                            .focusFill(.white).cache()))
                    .child(el().key("sibling").size(70, 30).focusable())
            }
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 200, height: 90)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let part = try id("part", in: rt), nested = try id("nested", in: rt)
        let partBaseline = try #require(rt.elSliceRenderState.nodeCaches[part])
        let nestedBaseline = try #require(rt.elSliceRenderState.nodeCaches[nested])
        for (index, key) in ["sibling", "owner", "nested", "sibling"].enumerated() {
            let time = Double(index + 1) * 0.03
            for host in [rt, fresh] {
                let path = try #require(host.flatNodes.first { $0.key == key }?.path)
                host.setFocus(path: path, keyboard: true, at: time)
            }
            let frame = walk(rt, at: time)
            try paintPair(frame, walk(fresh, at: time), with: painter, into: &target)
            let ownerPart = try #require(rt.elSliceRenderState.nodeCaches[part])
            let nestedPart = try #require(rt.elSliceRenderState.nodeCaches[nested])
            #expect((ownerPart.paintHash != partBaseline.paintHash) == (key == "owner"))
            #expect((ownerPart.signature != partBaseline.signature) == (key == "owner"))
            #expect((nestedPart.signature != nestedBaseline.signature) == (key == "nested"))
            if index == 0 {
                #expect(frame.elidedLayers.contains { $0.node == part.rawValue })
            }
        }
    }
}

extension CacheLayerScopeTests {
    @Test func tallTextIncludesLinesInitiallyOutsideTheClip() throws {
        func make() -> Runtime<Void> {
            let lines = (1...16).map { "Line \($0) content" }.joined(separator: "\n")
            let rt = Runtime<Void>(state: (), viewport: Vec2(160, 100), pixelScale: 1) { _, _ in
                col().key("scroller").sizeFull().scroll().child(
                    col().size(160, 320).shrink(0).child(
                        text(lines).key("lines").size(160, 320).bg(.black)
                            .font(TextStyle(size: 14, weight: 400).lh(20)).color(.white).cache()
                    )
                )
            }
            rt.setWheelGlide(false)
            return rt
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 160, height: 100)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let lines = try id("lines", in: rt)
        let baseline = try #require(rt.elSliceRenderState.nodeCaches[lines])
        let scroller = try #require(rt.flatNodes.first { $0.key == "scroller" })
        for host in [rt, fresh] {
            host.wheel(WheelEvent(dy: -180), at: Vec2(80, 50), now: 0.01)
        }
        let frame = walk(rt, at: 0.02)
        try paintPair(frame, walk(fresh, at: 0.02), with: painter, into: &target)
        #expect((rt.scrollOffsets[scroller.path]?.y ?? 0) >= 179)
        #expect(rt.elSliceRenderState.nodeCaches[lines]?.paintHash == baseline.paintHash)
        #expect(frame.elidedLayers.contains { $0.node == lines.rawValue })
        #expect(painter.layerCacheStats().hits == 1)
        #expect(painter.layerCacheStats().misses == 1)
        let white = stride(from: 0, to: target.pixels.count, by: 4).filter { i in
            target.pixels[i] > 200 && target.pixels[i + 1] > 200 && target.pixels[i + 2] > 200
        }
        #expect(white.count > 50)
    }

    @Test func liveGeometryThemeAndScaleInvalidateAResidentSubtree() throws {
        let width = Live<Float>(100)
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 60), pixelScale: 1) { _, _ in
            row().sizeFull().child(col().size(100, 48).liveWidth(width).child(
                el().key("card").sizeFull().cache().systemMaterial(.popover)
            ))
        }
        let painter = CpuPainter(threads: 1)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        var hashes = Set<UInt64>()
        for i in 0...3 {
            if i == 1 { width.set(160) }
            if i == 2 { rt.systemDark.toggle() }
            if i == 3 { rt.setViewport(Vec2(240, 60), pixelScale: 2) }
            var time = Double(i) * 0.1
            var frame = walk(rt, at: time)
            let card = try id("card", in: rt)
            if i == 3 {
                // A committed scale change stays live until the new scale settles.
                #expect(rt.elSliceRenderState.nodeCaches[card]?.isLivePhase == true)
                #expect(frame.elidedLayers.isEmpty)
                #expect(!frame.instances.contains { $0.params.y == KIND_LAYER && $0.params.w == 1 })
                time += ElSliceRenderConstants.staticScaleSettle + 0.01
                frame = walk(rt, at: time)
            }
            let entry = try #require(rt.elSliceRenderState.nodeCaches[card])
            #expect(!entry.isLivePhase)
            #expect(entry.envScale == rt.pixelScale)
            #expect(!frame.elidedLayers.contains { $0.node == card.rawValue })
            hashes.insert(entry.paintHash)
            let scene = CpuBootScene(frame: frame)
            var target = CpuBootTarget(width: scene.size.0, height: scene.size.1)
            _ = try painter.paint(scene, into: &target)
            let resident = walk(rt, at: time + 0.01)
            #expect(resident.elidedLayers.contains { $0.node == card.rawValue })
        }
        #expect(hashes.count == 4)
    }
}

extension CacheLayerScopeTests {
    @Test func onlyTheSelectedCardRepaintsThroughMarkAndWindowFocusChanges() throws {
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
                col().sizeFull().itemsStart().gap(4)
                    .child(el().key("card").size(220, 36).cache().bg(.black)
                        .child(text("selectable cached text").key("label").size(210, 30).color(.white)
                            .selectable().selectionStyle(.chromium)))
                    .child(el().key("sibling").size(220, 36).cache().bg(.white))
            }
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 240, height: 100)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let card = try id("card", in: rt), sibling = try id("sibling", in: rt)
        let commits = rt.commitCount
        let path = try #require(rt.flatNodes.first { $0.key == "label" }?.path)
        var previous = target.pixels
        for step in 0..<6 {
            let t = Double(step + 1) / 30
            for host in [rt, fresh] {
                switch step {
                case 0:
                    let accepted = host.applySelectTextRequest("label", range: 0..<6,
                        snaps: { host.selectableSnapshots() }, unmounted: false)
                    #expect(accepted)
                case 1: host.windowFocus(false, at: t)
                case 2:
                    host.windowFocus(true, at: t)
                    host.selectionState.coordinator.phase.clear()
                case 3, 4:
                    // A stale mark with the same path and range must not
                    // keep painting after its byte check fails.
                    host.selectionState.lastCommittedMarkedTexts = [
                        SelectionMark(path: path, range: 11..<17, text: step == 3 ? "cached" : "absent")
                    ]
                default: host.selectionState.lastCommittedMarkedTexts = []
                }
            }
            let frame = walk(rt, at: t)
            try paintPair(frame, walk(fresh, at: t), with: painter, into: &target)
            if step == 0 { #expect(rt.commitCount == commits) }
            #expect(frame.elidedLayers.contains { $0.node == sibling.rawValue })
            let elided = frame.elidedLayers.contains { $0.node == card.rawValue }
            #expect(elided == (step == 5), "step \(step)")
            let changed = previous != target.pixels
            #expect(changed == (step != 5), "step \(step)")
            previous = target.pixels
        }
    }
}

extension CacheLayerScopeTests {
    @Test func innerScrollOnEachAxisRepaintsWhileASiblingScrollDoesNot() throws {
        func make() -> Runtime<Void> {
            let host = Runtime<Void>(state: (), viewport: Vec2(280, 80), pixelScale: 1) { _, _ in
                let v: El<Void> = col().key("v").size(80, 80).scroll()
                    .child(col().size(80, 160).shrink(0)
                        .child(el().size(80, 40).bg(.white))
                        .child(el().size(80, 120).bg(.black)))
                let h: El<Void> = row().key("h").size(80, 80).scrollX()
                    .child(row().size(160, 80).shrink(0)
                        .child(el().size(40, 80).bg(.black))
                        .child(el().size(120, 80).bg(.white)))
                return row().sizeFull().child(row().key("card").size(180, 80).cache().child(v).child(h))
                    .child(col().key("other").size(80, 80).scroll()
                        .child(el().size(80, 200).shrink(0).bg(.black)))
            }
            host.setWheelGlide(false)
            return host
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        var target = CpuBootTarget(width: 280, height: 80)
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let card = try id("card", in: rt)
        let commits = rt.commitCount
        var previous = target.pixels
        var lastHash = try #require(rt.elSliceRenderState.nodeCaches[card]?.paintHash)
        for (step, key) in ["v", "h", "other"].enumerated() {
            let time = Double(step + 1) * 0.1
            for host in [rt, fresh] {
                host.wheelEnded(at: time - 0.02)
                let event = key == "h" ? WheelEvent(dx: -35, dy: 0) : WheelEvent(dy: -35)
                let x: Float = key == "v" ? 40 : key == "h" ? 120 : 220
                host.wheel(event, at: Vec2(x, 40), now: time - 0.01)
            }
            let frame = walk(rt, at: time)
            try paintPair(frame, walk(fresh, at: time), with: painter, into: &target)
            let path = try #require(rt.flatNodes.first { $0.key == key }?.path)
            let offset = try #require(rt.scrollOffsets[path])
            #expect((key == "h" ? offset.x : offset.y) == 35)
            #expect(rt.commitCount == commits)
            let hash = try #require(rt.elSliceRenderState.nodeCaches[card]?.paintHash)
            #expect((hash == lastHash) == (key == "other"))
            let elided = frame.elidedLayers.contains { $0.node == card.rawValue }
            #expect(elided == (key == "other"))
            let changed = previous != target.pixels
            #expect(changed == (key != "other"))
            previous = target.pixels
            lastHash = hash
        }
    }
}

extension CacheLayerScopeTests {
    @Test func aPressTintOutsideTheCacheReachesOnlyItsOwnLabel() throws {
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(200, 60), pixelScale: 1) { _, _ in
                let instant = Anim<Float>.instant
                let control: El<Void> = el().key("button").size(80, 40).bg(.black)
                    .hoverFill(.srgb(0, 1, 0)).pressFill(.srgb(1, 0, 0))
                    .hoverMotion(instant, instant).pressMotion(instant, instant)
                    .onPress { _, tx in tx.liveOnly() }
                let outer: El<Void> = el().key("owner").size(100, 60)
                    .pressColor(.srgb(1, 0, 1)).pressMotion(instant, instant)
                    .onPress { _, tx in tx.liveOnly() }
                    .child(el().key("labelCard").size(90, 40).cache()
                        .child(text("nested").color(.white).size(84, 30)))
                return row().sizeFull().child(el().key("card").size(100, 60).cache().child(control))
                    .child(outer)
            }
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 200, height: 60)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let card = try id("card", in: rt), label = try id("labelCard", in: rt)
        let commits = rt.commitCount
        var previous = target.pixels
        for i in 0...5 {
            let t = Double(i + 1) / 15
            let p = Vec2(i < 3 ? 30 : 130, 20)
            for host in [rt, fresh] {
                switch i % 3 {
                case 0: host.pointerMove(to: p, at: t - 0.01)
                case 1: host.pointerDown(at: p, at: t - 0.01)
                default: host.pointerUp(at: p, at: t - 0.01)
                }
            }
            let frame = walk(rt, at: t)
            try paintPair(frame, walk(fresh, at: t), with: painter, into: &target)
            let elided = Set(frame.elidedLayers.map(\.node))
            if i < 2 || i == 4 { #expect(rt.commitCount == commits) }
            #expect(elided.contains(card.rawValue) == (i >= 4), "step \(i)")
            #expect(elided.contains(label.rawValue) == (i < 4), "step \(i)")
            let changed = previous != target.pixels
            #expect(changed, "step \(i)")
            previous = target.pixels
        }
    }
}

extension CacheLayerScopeTests {
    @Test func cachedBrowsingCaretBlinksAndRearmsWithoutDisturbingItsNeighbor() throws {
        func make() -> Runtime<Void> {
            let host = Runtime(state: (), viewport: Vec2(220, 72), pixelScale: 1) { _, _ in
                col().sizeFull().itemsStart()
                    .child(el().key("card").size(200, 32).cache().bg(.black)
                        .child(text("browse here").key("text").size(180, 28).selectable()
                            .caretBrowsing().caretBlink(true).color(.white).caret(.srgb(1, 0, 0))))
                    .child(el().key("sibling").size(200, 32).cache().bg(.white))
            }
            host.setLiveVisible(true, at: 0)
            host.setSystemCaretBlink((0.5, 0.5))
            host.dispatchFocus(true, at: 0)
            return host
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 220, height: 72)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let path = try #require(rt.flatNodes.first { $0.key == "text" }?.path)
        let sibling = try id("sibling", in: rt)
        for host in [rt, fresh] { host.setCaretBrowse(path: path, byteOffset: 4) }
        var time = 0.01
        for trial in 0..<2 {
            if trial == 1 {
                for host in [rt, fresh] { host.dispatchFocus(true, at: time) }
            }
            let visible = walk(rt, at: time)
            try paintPair(visible, walk(fresh, at: time), with: painter, into: &target)
            #expect(rt.caretBlinkMachine.isVisible)
            let on = target.pixels
            let commits = rt.commitCount
            for shown in [false, true] {
                time = try #require(rt.caretBlinkWakeDeadline()) + 0.01
                let frame = walk(rt, at: time)
                try paintPair(frame, walk(fresh, at: time), with: painter, into: &target)
                #expect(rt.caretBlinkMachine.isVisible == shown)
                #expect(rt.commitCount == commits)
                #expect(frame.elidedLayers.contains { $0.node == sibling.rawValue })
                let same = target.pixels == on
                #expect(same == shown)
            }
            time += 0.01
            for host in [rt, fresh] { host.dispatchFocus(false, at: time) }
            for _ in 0..<2 {
                try paintPair(walk(rt, at: time), walk(fresh, at: time), with: painter, into: &target)
                #expect(rt.caretBlinkWakeDeadline() == nil)
                time += 0.01
            }
        }
    }
}

extension CacheLayerScopeTests {
    /// One resident card has an internal focus ring, a named target, and
    /// a chip driven by the focus of its parent's other child.
    @Test func focusOwnersInsideAndAcrossAResidentLayer() throws {
        func make() -> Runtime<Void> {
            let rt = Runtime<Void>(state: (), viewport: Vec2(260, 160), pixelScale: 1) { _, _ in
                let panel = Color.srgb(0.2, 0.3, 0.5), gold = Color.srgb(1, 0.8, 0.3)
                let button: El<Void> = el().key("inside").size(80, 22).focusable().focusOnPress()
                    .bg(.srgb(0.2, 0.4, 1)).focusBorder(.white).border(1, .black)
                let card: El<Void> = col().key("card").size(140, 96).p(6).gap(4).bg(panel)
                    .focusWithinRing(2, 0, gold).focusWithinFlat().hoverGroupFocus()
                    .hoverMotion(.instant, .instant)
                    .child(button)
                    .child(el().key("badge").size(60, 14).bg(.black)
                        .groupFill(.srgb(0, 1, 0)).groupOpacity(0.2, 1))
                    .child(el().key("ring").size(60, 14).bg(.black)
                        .focusRingFor("outside", 2, 0, .srgb(1, 0, 0)))
                    .child(el().key("chip").size(60, 14).bg(.black).groupFill(gold).groupFocusWithin("split"))
                    .cache()
                let split: El<Void> = row().key("split").hoverGroupPointer().size(220, 96).child(card)
                    .child(el().key("sibling").size(60, 24).focusable().bg(panel))
                return col().sizeFull().bg(.black).gap(8).child(split)
                    .child(row().gap(6)
                        .child(el().key("outside").size(60, 24).focusable().bg(panel))
                        .child(el().key("a").size(60, 24).focusable().bg(panel))
                        .child(el().key("b").size(60, 24).focusable().bg(panel)))
            }
            rt.setFullKeyboardAccess(true)
            return rt
        }
        let rt = make(), fresh = make(), painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 260, height: 160)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        try paintPair(walk(rt, at: 0), walk(fresh, at: 0), with: painter, into: &target)
        let card = try id("card", in: rt), commits = rt.commitCount
        for (i, key) in ["inside", "inside", "a", "sibling", "a", "outside", "a", "b"].enumerated() {
            let time = Double(i + 1) / 60
            for host in [rt, fresh] {
                let path = try #require(host.flatNodes.first { $0.key == key }?.path)
                host.setFocus(path: path, keyboard: i != 0, at: time)
            }
            let frame = walk(rt, at: time)
            try paintPair(frame, walk(fresh, at: time), with: painter, into: &target)
            #expect(rt.commitCount == commits, "step \(i) at \(key)")
            let reused = frame.elidedLayers.contains { $0.node == card.rawValue }
            #expect(reused == (key == "b"), "step \(i) at \(key)")
        }
    }
}

extension CacheLayerScopeTests {
    @Test func emptyAndOversizedContentEvictThePreviousRaster() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(160, 100), pixelScale: 1) { state, _ in
            var card: El<Int> = el().key("card").size(60, 40).cache()
            if state != 1 {
                card = card.child(el().size(state == 2 ? 5500 : 60, 40).shrink(0).bg(.white))
            }
            return col().sizeFull().child(card)
        }
        // A GPU can retain this width across tiles. CPU layers have one bitmap.
        rt.setRendererKind(.cpu)
        _ = walk(rt, at: 0)
        let card = try id("card", in: rt)
        for (i, next) in [1, 0, 2].enumerated() {
            if next != 0 {
                let entry = try #require(rt.elSliceRenderState.nodeCaches[card])
                rt.residentCacheTracker.markResident(nodeId: card.rawValue, signature: entry.signature)
            }
            let time = Double(i + 1) / 60
            rt.update(at: time) { state, tx in state = next; tx.commit(); tx.instant() }
            let frame = walk(rt, at: time)
            if next != 0 {
                #expect(rt.elSliceRenderState.nodeCaches[card] == nil)
                #expect(rt.residentCacheTracker.isEmpty)
                #expect(frame.elidedLayers.isEmpty)
                #expect(!frame.instances.contains { $0.params.y == KIND_LAYER && $0.params.w == 1 })
                if next == 1 { #expect(frame.instances.isEmpty) }
            }
        }
    }
}
