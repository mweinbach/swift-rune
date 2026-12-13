import Testing
@testable import Rune

@Suite("Retained damage culling")
struct DamageCullTests {
    typealias Edges = SIMD4<Int32>
    private let size: DamageCull.Size = (200, 100)

    private func rect(_ x: Float, y: Float = 10, width: Float = 8) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, y, width, 8), fill: SIMD4(repeating: 1),
                       params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)
    }

    @Test func patchBoundsAcrossTheInlineLimitKeepStableOrderAndConsumeOnlyOnce() {
        for count in [1, 8, 9, 63, 64, 65, 80, 151] {
            var remaining = count
            var expected: [Edges] = []
            for i in 0..<count {
                let x = Int32(i % 24 * 30 + 5), y = Int32(i / 24 * 30 + 5)
                expected.append(Edges(x - 2, y - 2, x + 4, y + 4))
            }
            let bounds = (0..<count).lazy.map { i in
                remaining -= 1
                let x = Int32(i % 24 * 30 + 5), y = Int32(i / 24 * 30 + 5)
                return Edges(x, y, x + 2, y + 2)
            }
            let result = DamageCull.gather(bounds, size: (800, 300))
            DamageCull.mergeMinWaste(&expected, limit: FrameDamage.maxRects)
            #expect(result == expected)
            #expect(remaining == 0)
        }
    }

    @Test func layerAndOverflowAreOneUnitWithAClippedPatchFootprint() throws {
        let layer = RenderInstance.beginLayer(bounds: SIMD4(10, 10, 16, 16), clip: NO_CLIP,
                                              spec: LayerSpec(opacity: 0.5))
        var scene = [layer, rect(10), rect(10, width: 60), .endLayer(), rect(181)]
        let patch = DamageCull.patchedBounds(scene, at: 0, size: size)
        #expect(patch.x <= 10 && patch.y <= 10 && patch.z >= 70 && patch.w >= 26)
        var scratch = DamageCullScratch()
        let runs = try scratch.cull(scene, size: size, rects: [Edges(68, 11, 70, 12)])
        #expect(runs.layersReached && runs.runs == [[0..<4]])
        #expect(scratch.units.map { $0.range } == [0..<4, 4..<5])
        scene[0].clip = SIMD4(12, 12, 44, 24)
        #expect(DamageCull.patchedBounds(scene, at: 0, size: size) == Edges(12, 12, 44, 24))
        let after = try scratch.cull(scene, size: size, rects: [Edges(179, 0, 200, 100)])
        #expect(!after.layersReached && after.runs == [[4..<5]])
        #expect(runs.runs == [[0..<4]])
        #expect(throws: LoopDamageDecline("open layer")) {
            try scratch.sync([layer, rect(12)], size: size)
        }
        #expect(scratch.units.isEmpty)
        scratch.clear()
        #expect(scratch.storageBytes == 0)
    }

    @Test func gapBridgeStopsAtEffectsAndHonorsForcedIndices() throws {
        var scratch = DamageCullScratch()
        var items = [rect(10)] + Array(repeating: rect(130), count: 16) + [rect(10)]
        let damage = [Edges(8, 8, 22, 22)]
        let bridged = try scratch.cull(items, size: size, rects: damage)
        #expect(bridged.runs == [[0..<18]])
        items.insert(rect(130), at: 1)
        let long = try scratch.cull(items, size: size, rects: damage)
        #expect(long.runs == [[0..<1, 18..<19]])
        let forced = try scratch.cull(items, size: size, rects: damage, always: [10])
        #expect(forced.runs == [[0..<19]])
        for kind in [KIND_BACKDROP_BLUR, KIND_EFFECT] {
            items[1].params.y = kind
            let runs = try scratch.cull(items, size: size, rects: damage, always: [10])
            #expect(runs.runs == [[0..<1, 10..<19]])
        }
        #expect(bridged.runs == [[0..<18]])
    }

    @Test func sparseGeometryChangesPatchBlocksAndStructureRebuilds() throws {
        var scratch = DamageCullScratch()
        var items = Array(repeating: rect(20), count: 640)
        try scratch.sync(items, size: size)
        let baseline = scratch.units
        items[400].fill.x = 0
        try scratch.sync(items, size: size)
        #expect(scratch.fullRebuilds == 1 && scratch.patchedBlocks == 0 && scratch.units == baseline)
        items[400].rect.x = 144
        try scratch.sync(items, size: size)
        #expect(scratch.patchedBlocks == 1 && scratch.units[400].bounds.x > 140)
        items[320] = .beginLayer(bounds: SIMD4(0, 0, 20, 20), clip: NO_CLIP, spec: LayerSpec(opacity: 0.8))
        items[570] = .endLayer()
        try scratch.sync(items, size: size)
        #expect(scratch.fullRebuilds == 2 && scratch.units[320].range == 320..<571)
        items[400].rect.x = 188
        try scratch.sync(items, size: size)
        #expect(scratch.fullRebuilds == 2 && scratch.patchedBlocks == 2)
        #expect(scratch.units[320].bounds.z >= 196)
        var fresh: [DamageCull.Unit] = []
        try DamageCull.buildUnits(items, size: size, into: &fresh)
        #expect(scratch.units == fresh)
        try scratch.sync(items, size: (100, 100))
        #expect(scratch.fullRebuilds == 3 && scratch.units[320].bounds.z <= 100)
    }

    @Test func prebinAndMinimumWasteCoverDisjointIndicatorsAndExtremeCoordinates() {
        let points: [Edges] = (0..<1000).map {
            let x = Int32($0 % 40) * 80 + 4, y = Int32($0 / 40) * 100 + 4
            return Edges(x, y, x + 6, y + 4)
        }
        let parts = DamageCull.gather(points, size: (3200, 2500))
        #expect(parts.count == FrameDamage.maxRects)
        #expect(points.allSatisfy { point in parts.contains { DamageCull.contains($0, point) } })
        #expect(DamageCull.gather(points.prefix(8), size: (3200, 2500)).count == 8)
        var adjacent = [Edges(0, 0, 2, 2), Edges(2000, 0, 2002, 2), Edges(40, 0, 42, 2)]
        DamageCull.mergeMinWaste(&adjacent, limit: 2)
        #expect(adjacent.contains(Edges(0, 0, 42, 2)))
        let extreme = Edges(.min, .min, .max, .max)
        #expect(DamageCull.area(extreme) == UInt64(UInt32.max) * UInt64(UInt32.max))
        var duplicates = [Edges.zero, extreme, extreme, Edges(-10, -10, 10, 10)]
        DamageCull.mergeMinWaste(&duplicates, limit: 1)
        #expect(duplicates == [extreme])
        #expect(DamageCull.edges(SIMD4(1, 2, .max, .max)) == Edges(1, 2, .max, .max))
        #expect(DamageCull.gather([extreme], size: (.max, .max)) == [Edges(0, 0, .max, .max)])
        #expect(DamageCull.gather([extreme], size: (0, 0)).isEmpty)
    }

    @Test func paddedBoundsRejectNonFiniteInputsAndKeepHalfOpenTouchingEdgesDisjoint() {
        #expect(DamageCull.paddedEdges(SIMD4(1.2, 5.5, 198.8, 12.1), pad: 2, size: size) == Edges(0, 3, 200, 15))
        #expect(DamageCull.paddedEdges(SIMD4(1, 3, 0, 4), pad: 2, size: size) == Edges.zero)
        #expect(DamageCull.paddedEdges(SIMD4(0, 0, 10, .nan), pad: 1, size: size) == nil)
        #expect(DamageCull.paddedEdges(SIMD4(0, 0, 10, 10), pad: -1, size: size) == nil)
        let a = Edges(0, 0, 10, 10), b = Edges(10, 0, 20, 10)
        #expect(!DamageCull.intersects(a, b) && DamageCull.reaches(a, b))
        #expect(!DamageCull.intersects(a, Edges(5, 5, 5, 5)))
        #expect(DamageCull.intersects(a, Edges(9, 9, 20, 20)))
    }

    @Test func runsMatchIndependentPainterWalkAcrossBarrierAndMaskBoundaries() throws {
        var seed: UInt64 = 0x1234_9876_ABCD_EF01
        func random(_ max: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(max))
        }
        var scratch = DamageCullScratch()
        for count in [0, 1, 2, 7, 8, 31, 63, 64, 65, 87] {
            var items: [RenderInstance] = []
            for _ in 0..<180 {
                var item = rect(Float(random(190)), y: Float(random(100)))
                switch random(18) {
                case 0:
                    items.append(.beginLayer(bounds: item.rect, clip: NO_CLIP,
                                             spec: LayerSpec(opacity: items.count.isMultiple(of: 2) ? 1 : 0.8)))
                    items.append(item)
                    items.append(.endLayer())
                    continue
                case 1: item.params.y = KIND_BACKDROP_BLUR
                case 2: item.params.y = KIND_EFFECT
                default: break
                }
                items.append(item)
            }
            var rects: [Edges] = []
            for _ in 0..<count {
                let x = Int32(random(190)), y = Int32(random(95))
                rects.append(Edges(x, y, x + Int32(2 + random(14)), y + Int32(2 + random(14))))
            }
            let forced: [UInt32] = [0, 23, 71, 140]
            let result = try scratch.cull(items, size: size, rects: rects, always: forced)
            var expectedLayers = false
            for (i, damage) in rects.enumerated() {
                var spans: [Range<Int>] = []
                var barrier = false
                for unit in scratch.units {
                    let kind = items[unit.range.lowerBound].primitiveKind
                    if unit.range.count == 1 && (kind == .layer || kind == .layerEnd) {
                        barrier = true
                        continue
                    }
                    let needed = forced.contains { unit.range.contains(Int($0)) }
                    let box = unit.bounds
                    let visible = box.z > box.x && box.w > box.y && box.x <= damage.z &&
                        box.y <= damage.w && box.z >= damage.x && box.w >= damage.y
                    if needed || visible {
                        if kind == .layer { expectedLayers = true }
                        if let last = spans.last, !barrier, unit.range.lowerBound - last.upperBound <= 16 {
                            spans[spans.count - 1] = last.lowerBound..<unit.range.upperBound
                        } else {
                            spans.append(unit.range)
                        }
                        barrier = false
                    } else if kind == .effect || kind == .backdropBlur || kind == .layer {
                        barrier = true
                    }
                }
                #expect(result.runs[i] == spans)
            }
            #expect(result.layersReached == expectedLayers)
        }
    }

    @Test func backdropEffectsNeedARecordedCleanBaselineAndCompleteCoverage() {
        var state = DamagePresentBaseline.stale
        state.markHooked()
        #expect(!state.canPresentPartial)
        state.finishFrame(drawn: false, cleanEffect: true)
        state.beginFrame()
        #expect(!state.canPresentPartial)
        state.markHooked()
        #expect(state.canPresentPartial)
        state.finishFrame(drawn: false, cleanEffect: false)
        state.markHooked()
        #expect(!state.canPresentPartial)
        var effect = rect(10)
        effect.params = SIMD4(1, KIND_EFFECT, 4, 0)
        #expect(!DamageCull.backdropEffectsFitPresent([(1, effect)], rects: [Edges(10, 10, 18, 18)], size: size))
        #expect(DamageCull.backdropEffectsFitPresent([(1, effect)], rects: [Edges(0, 0, 50, 50)], size: size))
    }
}

extension DamageCullTests {
    @Test func plainScopesCullInteriorsAndRestoreNestedScissors() throws {
        let group = RenderInstance.beginLayer(bounds: [0, 0, 160, 50], clip: [12, 4, 140, 36])
        let nested = RenderInstance.beginLayer(bounds: [0, 0, 160, 50], clip: [30, 0, 100, 22])
        let stream: [RenderInstance] = [group, rect(15), nested, rect(41), rect(125), .endLayer(), rect(149), .endLayer()]
        var scratch = DamageCullScratch()
        let result = try scratch.cull(stream, size: size,
                                      rects: [[12, 0, 20, 20], [40, 2, 64, 18], [120, 0, 160, 35]])
        #expect(result.runs == [[1..<2], [3..<4], []])
        #expect(!result.layersReached)
        #expect(result.inlineClips[1] == Edges(12, 4, 140, 36))
        #expect(result.inlineClips[3] == Edges(30, 4, 100, 22))
        #expect(scratch.units.count == stream.count)
        for change in 0..<3 {
            var altered = stream
            switch change {
            case 0: altered[0].fill.w = 0.9
            case 1: altered[0].fade.x = 1
            default: altered[0].radii.w = 4
            }
            let all = try scratch.cull(altered, size: size, rects: [[40, 2, 64, 18]])
            #expect(all.layersReached && all.runs == [[0..<8]])
            try scratch.sync(stream, size: size)
            #expect(scratch.units.count == stream.count)
        }
    }

    @Test func plainParentOfBlendChildStaysAnIndivisibleUnit() throws {
        let group = RenderInstance.beginLayer(bounds: [0, 0, 160, 50], clip: NO_CLIP)
        let child = group.withBlendMode(.srcAtop)
        let stream: [RenderInstance] = [group, rect(8), child, rect(94), .endLayer(), .endLayer()]
        var scratch = DamageCullScratch()
        let result = try scratch.cull(stream, size: size, rects: [[90, 2, 105, 18]])
        #expect(result.layersReached && result.runs == [[0..<6]])
        #expect(scratch.units.count == 1)
        let deep = Array(repeating: group, count: 80) + stream + Array(repeating: .endLayer(), count: 80)
        let deepResult = try scratch.cull(deep, size: size, rects: [[90, 2, 105, 18]])
        #expect(deepResult.runs == [[80..<86]])
    }

    @Test func inlineScissorsRejectNonfiniteAndDisjointBoundsBeforeUnsignedConversion() {
        let parent = Edges(10, 10, 50, 50)
        #expect(DamageCull.inlineScissor([51, 0, 80, 50], origin: .zero, size: size, parent: parent) == nil)
        #expect(DamageCull.inlineScissor([0, 0, .nan, 50], origin: .zero, size: size, parent: parent) == nil)
        #expect(DamageCull.inlineScissor([24, 0, 60, 20], origin: [4, 2], size: size, parent: parent)
                == Edges(20, 10, 50, 18))
    }
}
