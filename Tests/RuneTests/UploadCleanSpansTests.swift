import Testing
@testable import Rune

@Suite("Interior upload certificates")
struct UploadCleanSpansTests {
    private func items(_ count: Int = 224) -> [RenderInstance] {
        (0..<count).map {
            RenderInstance(rect: SIMD4(Float($0 * 2), 1, 1, 10), fill: SIMD4(1, 0, 0, 1))
        }
    }

    private func publish(_ items: [RenderInstance], _ tracker: inout UploadPrefixTracker,
                         eligible: Bool = true, prefixLimit: Int = .max) -> RenderFrame {
        var frame = RenderFrame(width: 1024, height: 64, instances: items)
        tracker.finish(&frame, paint: 5, scale: 1, viewport: SIMD2(1024, 64), textEmitKey: 1, glyphResets: 0,
                       eligible: eligible, strict: false, prefixLimit: prefixLimit, retained: true)
        return frame
    }

    private func env(_ frame: RenderFrame) -> UploadEnvironment {
        UploadEnvironment(frame, device: 3, bufferGen: 7, bufferSize: 1024 * InstanceBytes.stride)
    }

    private func plan(_ frame: RenderFrame, _ old: InstanceWritePlan? = nil) -> InstanceWritePlan {
        InstanceWritePlan(previous: old?.baseline, instances: frame.instances, stream: frame.instanceStream,
                          environment: env(frame))
    }

    @Test func combinesTouchingRangesAndIgnoresMovedSuffix() {
        var list = UploadCleanSpans()
        for value in [UploadCleanSpan(4, 7), .empty, .init(9, 16), .init(18, 23)] { list.append(value) }
        let same = UploadCleanSpans.fromEdgesAndSpans(prefixLen: 4, cleanSpans: list, suffixLen: 4,
                                                      sharedLen: 26, sameLen: true)
        #expect(Array(same) == [.init(0, 7), .init(9, 16), .init(18, 26)])
        #expect(same.totalInstances() == 22)
        let moved = UploadCleanSpans.fromEdgesAndSpans(prefixLen: 0, cleanSpans: list, suffixLen: 4,
                                                       sharedLen: 14, sameLen: false)
        #expect(Array(moved) == [.init(4, 7), .init(9, 14)])
    }

    @Test(arguments: [476, 512, 551])
    func sameOffsetWritesStayInTheGaps(_ count: Int) throws {
        var tracker = UploadPrefixTracker()
        let base = items(512)
        let first = plan(publish(base, &tracker))
        var changed = items(count)
        for i in [0, 65, 148, 240, 345] { changed[i].uv.y = -0.0 }
        let frame = publish(changed, &tracker)
        let proof = try #require(frame.uploadPrefixProof)
        #expect(proof.spanCount == (count == 512 ? 4 : 5))
        #expect(proof.prefixLen == 0)
        if count == 512 {
            #expect(Array(proof.cleanSpans) == [.init(1, 65), .init(66, 148), .init(149, 240), .init(241, 345)])
            #expect(proof.suffixLen == 166)
        } else {
            #expect(proof.suffixLen == 0)
            #expect(proof.cleanSpans.last?.end == UInt32(min(512, count)))
        }
        let next = plan(frame, first)
        var expected = Array(base.prefix(count))
        expected += Array(repeating: .zero, count: count - expected.count)
        for write in next.spans {
            #expect(proof.cleanSpans.allSatisfy { !write.overlaps(Int($0.start)..<Int($0.end)) })
            expected.replaceSubrange(write, with: changed[write])
        }
        #expect(expected.withUnsafeBytes { a in changed.withUnsafeBytes { b in InstanceBytes.same(a, b, 0, count) } })
        var stats = InstanceUploadStats()
        stats.record(next)
        let snap = stats.snapshot(device: 3)
        #expect(snap.skippedPrefixInstances == UInt64(proof.totalCleanInstances()))
        #expect(snap.scannedInstances + snap.skippedPrefixInstances == UInt64(count))
    }

    @Test func validatesGuardsTopologyOrderAndDimensions() throws {
        var tracker = UploadPrefixTracker()
        var row = items(278)
        let first = plan(publish(row, &tracker))
        row[0].uv.z = -0.0
        row[277].uv.z = -0.0
        let frame = publish(row, &tracker)
        var proof = try #require(frame.uploadPrefixProof)
        var current = row
        var environment = env(frame)
        environment.hasSurfaces = true
        environment.surfaceFences = [120]
        func check(_ strict: Bool = false) -> UploadPrefixDecision {
            InstanceUploadBaseline.validate(proof, against: first.baseline, instances: current,
                                              environment: environment, strict: strict)
        }
        #expect(check() == .admitted(prefix: 0, checked: 3))
        #expect(check(true) == .admitted(prefix: 0, checked: 0))
        for (i, index) in [1, 139, 276].enumerated() {
            current[index].uv.x = -0.0
            #expect(check() == .rejected(.guardMismatch, checked: UInt64(i + 1)))
            current[index].uv.x = 0
        }
        current[4].uv.y = -0.0
        #expect(check(true) == .rejected(.guardMismatch, checked: 276))
        current = row
        environment.firstCustom = 77
        environment.lastCustomEnd = 78
        #expect(check() == .rejected(.surfaceOrEnvChanged, checked: 0))
        environment = env(frame)
        current[0].params.y = KIND_LAYER
        current[277].params.y = KIND_LAYER_END
        #expect(check() == .rejected(.layerOrEffectActive, checked: 0))
        current = row
        for bad in [[(1, 1)], [(108, 64)], [(1, 279)], [(20, 100), (99, 130)],
                    (1...17).map { ($0, $0 + 1) }] {
            proof.cleanSpans = .empty
            for (a, b) in bad { proof.cleanSpans.append(.init(UInt32(a), UInt32(b))) }
            #expect(check() == .rejected(.streamOrPaintMismatch, checked: 0))
        }
    }

    @Test func sixteenShortIslandsInsideAnInPlaceLayer() throws {
        var tracker = UploadPrefixTracker()
        var row = items(2 + 16 * 33 + 1)
        row[0].params.y = KIND_LAYER
        row[0].params.w = layerFadeStopsParam
        row[row.count - 1].params.y = KIND_LAYER_END
        let first = plan(publish(row, &tracker))
        for i in 0...16 { row[1 + i * 33].uv.y = -0.0 }
        let next = publish(row, &tracker)
        var proof = try #require(next.uploadPrefixProof)
        try #require(proof.spanCount == 16)
        #expect(proof.cleanSpans.allSatisfy { $0.count == 32 })
        #expect(proof.prefixHasLayers)
        #expect(InstanceUploadBaseline.validate(proof, against: first.baseline, instances: row,
            environment: env(next), strict: true) == .admitted(prefix: 0, checked: 0))
        proof.cleanSpans[0].start = 0
        #expect(InstanceUploadBaseline.validate(proof, against: first.baseline, instances: row,
            environment: env(next), strict: true) == .rejected(.layerOrEffectActive, checked: 0))
    }

    @Test func changedAndFilteredOpenersBlockInteriorDescent() throws {
        var tracker = UploadPrefixTracker()
        var row = items(258)
        row[0].params.y = KIND_LAYER
        row[257].params.y = KIND_LAYER_END
        _ = publish(row, &tracker)
        row[0].params.z = 3
        row[103].uv.y = -0.0
        #expect(publish(row, &tracker).uploadPrefixProof?.cleanSpans.isEmpty == true)
        row[103].uv.y = 0
        #expect(publish(row, &tracker).uploadPrefixProof?.cleanSpans.isEmpty == true)
        row[0].params.z = 0
        #expect(publish(row, &tracker).uploadPrefixProof?.cleanSpans.isEmpty == true)
        row[103].uv.y = -0.0
        let next = publish(row, &tracker)
        let proof = try #require(next.uploadPrefixProof)
        #expect(Array(proof.cleanSpans) == [.init(1, 103), .init(104, 257)])
    }

    @Test(arguments: [AtlasBacking.cpu, .gpu])
    func realGlyphReceiptsAcceptAppendsButRejectSkippedOverwrites(_ backing: AtlasBacking) throws {
        var tracker = UploadPrefixTracker()
        let atlas = GlyphAtlas(width: 128, height: 1024)
        atlas.setBacking(backing)
        func add(_ alpha: UInt8) -> GlyphAtlas.BorderedSlot? {
            atlas.putBordered(px: 8, coverage: [UInt8](repeating: alpha, count: 64))
        }
        let slot = try #require(add(136))
        var row = items()
        row[0].params.y = KIND_GLYPH
        row[0].uv = SIMD4(Float(slot.x + 1), Float(slot.y + 1), 0, 0)
        func packet() -> RenderFrame {
            let pages = atlas.framePages()
            var frame = publish(row, &tracker)
            frame.glyphs = pages.bases[0]
            frame.glyphGeneration = pages.generation
            frame.publishGlyphReceipts(pages, atlas: atlas)
            return frame
        }

        let first = packet()
        let initial = plan(first)
        try #require(add(193) != nil)
        let next = packet()
        #expect(first.glyphPageRevisions != next.glyphPageRevisions)
        let appended = plan(next, initial)
        #expect(appended.skippedTotal == row.count)
        #expect(appended.uploadedInstances == 0)

        // Miss a frame with an in-place edit. A later append alone must not
        // erase the evidence that a sampled glyph changed underneath it.
        try #require(atlas.writeBordered(slot: slot, px: 8,
                                         coverage: [UInt8](repeating: 194, count: 64)))
        _ = atlas.framePages()
        try #require(add(248) != nil)
        let edited = packet()
        #expect(next.glyphOverwriteEpochs != edited.glyphOverwriteEpochs)
        #expect(plan(edited, appended).decision == .rejected(.atlasEpochChanged, checked: 0))
    }

    @Test func glyphAppendPreservesTheProofUntilOverwriteRebindOrEviction() throws {
        var tracker = UploadPrefixTracker()
        let row = items()
        func publishAtlas(_ generation: UInt64) -> RenderFrame {
            var frame = publish(row, &tracker)
            frame.glyphGeneration = generation
            frame.glyphPageRevisions = [generation]
            frame.glyphGlobalClock = 13
            frame.glyphPageEpochs = [21]
            frame.glyphOverwriteEpochs = [2]
            return frame
        }
        let prior = plan(publishAtlas(3))
        var frame = publishAtlas(4)
        let proof = try #require(frame.uploadPrefixProof)
        func validate() -> UploadPrefixDecision {
            InstanceUploadBaseline.validate(proof, against: prior.baseline,
                instances: row, environment: env(frame), strict: true)
        }
        #expect(validate() == .admitted(prefix: row.count, checked: 0))
        frame.glyphOverwriteEpochs = [4]
        #expect(validate() == .rejected(.atlasEpochChanged, checked: 0))
        frame.glyphOverwriteEpochs = [2]
        frame.glyphPageEpochs = [22]
        #expect(validate() == .rejected(.atlasEpochChanged, checked: 0))
        frame.glyphPageEpochs = [21]
        frame.glyphGlobalClock = 14
        #expect(validate() == .rejected(.atlasEpochChanged, checked: 0))
        frame.glyphGlobalClock = 13
        var rows = GlyphTextureRows()
        rows.prepare(0, width: 1024, height: 1024, rows: nil)
        let rebound = UploadEnvironment(frame, device: 3, bufferGen: 7,
            bufferSize: 1024 * InstanceBytes.stride, glyphTextureRows: rows)
        #expect(InstanceUploadBaseline.validate(proof, against: prior.baseline,
            instances: row, environment: rebound, strict: true) == .rejected(.atlasEpochChanged, checked: 0))
    }

    @Test func wholeNestedScopesAndPatchFences() throws {
        var tracker = UploadPrefixTracker()
        var row = items(291)
        row[42].params.y = KIND_LAYER
        row[43].params.y = KIND_LAYER
        row[245].params.y = KIND_LAYER_END
        row[256].params.y = KIND_LAYER_END
        let first = plan(publish(row, &tracker))
        row[14].uv.x = -0.0
        row[283].uv.x = -0.0
        var frame = publish(row, &tracker)
        let proof = try #require(frame.uploadPrefixProof)
        #expect(proof.prefixHasLayers)
        #expect(Array(proof.cleanSpans) == [.init(15, 283)])
        let result = plan(frame, first)
        #expect(result.spans == [14..<15, 283..<284])
        var split = proof
        split.cleanSpans[0].start = 45
        #expect(InstanceUploadBaseline.validate(split, against: first.baseline, instances: row, environment: env(frame),
            strict: true) == .rejected(.layerOrEffectActive, checked: 0))
        let base = frame.instanceStream
        tracker.finishPatch(&frame, base: base, indices: [15, 273], strict: true)
        #expect(frame.uploadPrefixProof?.cleanSpans.isEmpty == true)
        #expect(publish(row, &tracker).uploadPrefixProof?.cleanSpans.isEmpty == true)
    }

    @Test func unsubmittedUnchangedBuildsRestoreTheDisplayedBaseline() throws {
        var tracker = UploadPrefixTracker(), paint: UInt64 = 0
        func build(_ row: [RenderInstance]) -> RenderFrame {
            paint += 1
            var frame = RenderFrame(width: 1024, height: 64, instances: row)
            tracker.finish(&frame, paint: paint, scale: 1, viewport: SIMD2(1024, 64),
                           textEmitKey: 1, glyphResets: 0, eligible: true, strict: true, retained: true)
            return frame
        }
        var row = items()
        let first = build(row), initial = plan(first)
        let presented = try #require(SettledWindowFrame(first, scale: 1))
        for _ in 0..<2 {
            let skipped = build(row)
            let candidate = try #require(SettledWindowFrame(skipped, scale: 1))
            try #require(candidate == presented)
            candidate.restoreUnchangedUpload(since: presented)
        }
        row[row.count - 1].rect.x += 1
        let next = build(row)
        #expect(next.uploadPrefixProof?.basePaint == 1)
        #expect(next.uploadPrefixProof?.baseStreamGen == first.instanceStream?.generation)
        let result = plan(next, initial)
        #expect(result.skippedTotal == row.count - 1)
        #expect(result.uploadedInstances == 1)
    }

    @Test func glyphOverflowAppendPreservesBindingsButRetirementRejects() {
        var tracker = UploadPrefixTracker()
        let row = items()
        func packet(_ pages: Int) -> RenderFrame {
            var frame = publish(row, &tracker)
            frame.glyphPages = Array(repeating: R8Atlas(), count: pages)
            frame.glyphGlobalClock = 17
            frame.glyphPageEpochs = (0..<pages).map { 21 + UInt64($0) }
            frame.glyphOverwriteEpochs = Array(repeating: 0, count: pages)
            return frame
        }
        let first = plan(packet(1))
        let appended = plan(packet(2), first)
        #expect(appended.skippedTotal == row.count)
        #expect(plan(packet(1), appended).decision == .rejected(.atlasEpochChanged, checked: 0))
    }

    @Test func appendToImageShelfKeepsUVsButResizeAndOwnerChangesReject() throws {
        var tracker = UploadPrefixTracker(), atlas = Runtime<Int>.ImageAtlasPacker()
        let row = items()
        func add(_ value: UInt8) {
            _ = atlas.insert(RGBA8Atlas(width: 8, height: 8, texels: [UInt8](repeating: value, count: 256)))
        }
        func packet() -> RenderFrame {
            var frame = publish(row, &tracker)
            frame.images = atlas.atlas
            frame.imageRevision = atlas.revision
            atlas.publish(into: &frame)
            return frame
        }
        add(1)
        let first = plan(packet())
        add(2)
        let next = packet()
        let appended = plan(next, first)
        #expect(first.baseline.environment.imageEpoch != appended.baseline.environment.imageEpoch)
        #expect(appended.skippedTotal == row.count)
        let proof = try #require(next.uploadPrefixProof)
        var changed = env(next)
        changed.imageBindingSizes[0].x += 1
        #expect(InstanceUploadBaseline.validate(proof, against: first.baseline, instances: row,
                                               environment: changed, strict: true) == .rejected(.imageEpochChanged, checked: 0))
        atlas = Runtime<Int>.ImageAtlasPacker()
        add(3)
        #expect(plan(packet(), appended).decision == .rejected(.imageEpochChanged, checked: 0))
    }

    @Test func certifiesBetweenCustomScopesAndOutsideEffectGaps() throws {
        var tracker = UploadPrefixTracker()
        var row = items()
        for i in [2, 210] {
            row[i] = .beginLayer(bounds: SIMD4(0, 0, 1024, 64), clip: NO_CLIP)
            row[i].params.w = layerMaskParam
            row[i + 2] = .endLayer()
        }
        row[83].params.y = KIND_EFFECT
        row[153].params.y = KIND_BACKDROP_BLUR
        let first = plan(publish(row, &tracker))
        row[83].params.x = 12
        let next = publish(row, &tracker)
        let proof = try #require(next.uploadPrefixProof)
        #expect(Array(proof.cleanSpans) == [.init(5, 83), .init(84, 153), .init(154, 210)])
        var sites = env(next)
        sites.firstCustom = 2
        sites.lastCustomEnd = 211
        sites.customSites = [2, 210]
        let valid = InstanceUploadBaseline.validate(proof, against: first.baseline, instances: row,
                                                    environment: sites, strict: true)
        #expect(valid == .admitted(prefix: 2, checked: 0, suffix: 11))
        sites.customSites.append(110)
        #expect(InstanceUploadBaseline.validate(proof, against: first.baseline, instances: row,
                                               environment: sites, strict: true) == .rejected(.surfaceOrEnvChanged, checked: 0))
    }

}
