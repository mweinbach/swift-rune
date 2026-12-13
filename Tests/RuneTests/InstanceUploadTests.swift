import Foundation
import Testing
@testable import Rune

@Suite("Instance upload prefix and differential writes")
struct InstanceUploadTests {
    private func rectangles(_ count: Int) -> [RenderInstance] {
        (0..<count).map {
            RenderInstance(rect: SIMD4(Float($0), 0, 1, 1), fill: SIMD4(1, 0, 0, 1),
                           params: SIMD4(0, KIND_RECT, 0, 1))
        }
    }

    private func publish(_ instances: [RenderInstance], _ tracker: inout UploadPrefixTracker,
                         paint: UInt64 = 7) -> RenderFrame {
        var frame = RenderFrame(width: 1024, height: 64, instances: instances)
        tracker.finish(&frame, paint: paint, scale: 2, viewport: SIMD2(512, 32),
                       textEmitKey: 0xabcd1234, glyphResets: 4, eligible: true, strict: false)
        return frame
    }

    private func environment(_ frame: RenderFrame) -> UploadEnvironment {
        UploadEnvironment(frame, device: 73, bufferGen: 5, bufferSize: 1024 * 128)
    }

    private func plan(_ frame: RenderFrame, previous: InstanceUploadBaseline? = nil) -> InstanceWritePlan {
        InstanceWritePlan(previous: previous, instances: frame.instances, stream: frame.instanceStream,
                          environment: environment(frame), now: 7)
    }

    private func replay(_ spans: [Range<Int>], from prior: [RenderInstance], to next: [RenderInstance]) -> Bool {
        var held = Array(prior.prefix(next.count))
        held.append(contentsOf: repeatElement(RenderInstance.zero, count: next.count - held.count))
        for range in spans { held.replaceSubrange(range, with: next[range]) }
        return held.withUnsafeBytes { old in
            next.withUnsafeBytes { new in InstanceBytes.same(old, new, 0, next.count) }
        }
    }

    @Test func comparesExactlyAcrossBlockBoundariesAndLengthChanges() throws {
        let base = rectangles(5 * 64 + 19)
        for prefix in [0, 1, 31, 63, 64, 65, 145, 256] {
            for count in [base.count, base.count + 75, base.count - 39] {
                var tracker = UploadPrefixTracker()
                let frame = publish(base, &tracker)
                let first = plan(frame)
                #expect(first.spans == [0..<base.count])
                var next = rectangles(count)
                next[prefix].rect.x += 3
                next[261].params.z = 2
                next[290].fill.x = 0.9
                var fresh = publish(next, &tracker, paint: 8)
                let fast = plan(fresh, previous: first.baseline)
                let proof = try #require(fresh.uploadPrefixProof)
                #expect(proof.prefixLen == prefix)
                #expect(fast.decision.skipped == prefix)
                fresh.instanceStream?.proof = nil
                let reference = plan(fresh, previous: first.baseline)
                #expect(fast.spans == reference.spans)
                #expect(fast.compared <= reference.compared)
                #expect(replay(fast.spans, from: base, to: next))
            }
        }
    }

    @Test func guardsUseBitwiseIdentityIncludingSignedZeroAndNaNs() throws {
        var tracker = UploadPrefixTracker()
        var base = rectangles(254)
        base[2].uv.w = Float(bitPattern: 0x7fc01234)
        let first = plan(publish(base, &tracker))
        var next = base
        next[192].uv.x = -0.0
        let frame = publish(next, &tracker)
        let proof = try #require(frame.uploadPrefixProof)
        let env = environment(frame)
        #expect(proof.prefixLen == 192 && proof.baseLen == base.count)
        func check(_ instances: [RenderInstance], strict: Bool) -> UploadPrefixDecision {
            InstanceUploadBaseline.validate(proof, against: first.baseline, instances: instances,
                                             environment: env, strict: strict)
        }
        #expect(check(next, strict: false) == .admitted(prefix: 192, checked: 3))
        #expect(check(next, strict: true) == .admitted(prefix: 192, checked: 0))
        for (offset, point) in [0, 96, 191].enumerated() {
            var changed = next
            changed[point].uv.z = -0.0
            #expect(check(changed, strict: false) == .rejected(.guardMismatch, checked: UInt64(offset + 1)))
        }
        next[2].uv.w = Float(bitPattern: 0x7fc01235)
        #expect(check(next, strict: true) == .rejected(.guardMismatch, checked: 192))
        let writes = plan(frame, previous: first.baseline)
        #expect(writes.spans == [192..<193])
        #expect(replay(writes.spans, from: base, to: frame.instances))
    }

    @Test func everyDependencyFallsBackOnMismatch() throws {
        var tracker = UploadPrefixTracker()
        let prior = rectangles(254)
        let first = plan(publish(prior, &tracker))
        var next = prior
        next[192].rect.x = 1
        let frame = publish(next, &tracker)
        let proof = try #require(frame.uploadPrefixProof)
        let env = environment(frame)
        func reject(_ reason: UploadRejectReason,
                    _ mutate: (inout UploadEnvironment, inout InstanceUploadBaseline) -> Void) {
            var changed = env
            var baseline = first.baseline
            mutate(&changed, &baseline)
            let result = InstanceUploadBaseline.validate(
                proof, against: baseline, instances: next, environment: changed, strict: false)
            #expect(result == .rejected(reason, checked: 0))
        }
        reject(.noShadowBaseline) { _, baseline in baseline.stream = nil }
        reject(.deviceOrBufferChanged) { env, _ in env.deviceKey += 1 }
        reject(.deviceOrBufferChanged) { env, _ in env.bufferGen += 1 }
        reject(.deviceOrBufferChanged) { env, _ in env.bufferSize += 128 }
        reject(.streamOrPaintMismatch) { _, baseline in baseline.stream?.generation = 0 }
        reject(.streamOrPaintMismatch) { _, baseline in baseline.stream?.paint = 1 }
        reject(.streamOrPaintMismatch) { _, baseline in baseline.content = .shadow([]) }
        reject(.surfaceOrEnvChanged) { env, _ in env.viewport.x += 1 }
        reject(.surfaceOrEnvChanged) { env, _ in env.srgb.toggle() }
        reject(.surfaceOrEnvChanged) { env, _ in env.fade.y = 1 }
        reject(.surfaceOrEnvChanged) { env, _ in env.targetFormat += 1 }
        reject(.surfaceOrEnvChanged) { env, _ in env.firstCustom = 1 }
        reject(.surfaceOrEnvChanged) { env, _ in env.hasCustomDraws = true }
        reject(.surfaceOrEnvChanged) { _, baseline in baseline.stream?.scaleBits = 0 }
        reject(.surfaceOrEnvChanged) { _, baseline in baseline.stream?.viewportBits = .zero }
        reject(.atlasEpochChanged) { env, _ in env.glyphEpoch += 1 }
        reject(.atlasEpochChanged) { env, _ in env.glyphResets += 1 }
        reject(.atlasEpochChanged) { env, _ in env.glyphPageCount += 1 }
        reject(.atlasEpochChanged) { env, _ in env.glyphRevisions = [2] }
        reject(.atlasEpochChanged) { env, _ in env.lcd.toggle() }
        reject(.atlasEpochChanged) { _, baseline in baseline.stream?.textEmitKey = 2 }
        reject(.imageEpochChanged) { env, _ in env.imageEpoch += 1 }
        reject(.imageEpochChanged) { env, _ in env.imagePageCount += 1 }
        reject(.imageEpochChanged) { env, _ in env.imageRevisions = [1, 3] }
        reject(.layerOrEffectActive) { _, baseline in baseline.flat = false }
        for kind in [KIND_LAYER, KIND_LAYER_END, KIND_EFFECT, KIND_BACKDROP_BLUR] {
            next[212].params.y = kind
            reject(.layerOrEffectActive) { _, _ in }
        }
    }

    @Test func quietAndManualStreamsUseHashBlocks() {
        var tracker = UploadPrefixTracker()
        let base = rectangles(265)
        var baseline = plan(publish(base, &tracker)).baseline
        let bytes = baseline.heapBytes
        let early = baseline.demoteIfQuiet(at: 7.999)
        let quiet = baseline.demoteIfQuiet(at: 8)
        #expect(!early && quiet && baseline.shadow == nil)
        #expect(baseline.heapBytes < bytes / 8)
        var next = base
        next[66].rect.x += 1
        next[180].fill.y = 1
        next[264].radii.w = -0.0
        let frame = publish(next, &tracker)
        let writes = plan(frame, previous: baseline)
        #expect(writes.decision == .rejected(.noShadowBaseline, checked: 0))
        #expect(writes.spans == [64..<192, 256..<265])
        #expect(replay(writes.spans, from: base, to: next))
        let manual = RenderFrame(width: 1024, height: 64, instances: next)
        let manualPlan = plan(manual)
        #expect(manualPlan.baseline.shadow == nil)
        #expect(plan(manual, previous: manualPlan.baseline).spans.isEmpty)
    }

    @Test func visibleRestReleasesShadowWhileActiveTrimPreservesPaintIdentity() throws {
        var tracker = UploadPrefixTracker()
        var list = rectangles(265)
        list.reserveCapacity(16_384)
        var baseline = plan(publish(list, &tracker, paint: 42)).baseline
        #expect(baseline.shadowCapacity >= 16384)
        #expect(baseline.heldInstances(paint: 42, length: list.count) == list)
        #expect(baseline.heldInstances(paint: 43, length: list.count) == nil)
        #expect(baseline.heldInstances(paint: 42, length: list.count - 1) == nil)
        let early = baseline.trimUnused(at: 7.999)
        #expect(!early && baseline.shadowCapacity < 2048)
        #expect(baseline.heldInstances(paint: 42, length: list.count) == list)
        let rest = baseline.trimUnused(at: nil)
        #expect(rest && baseline.shadowCapacity == 0 && baseline.hashBlockCount == 5)
        #expect(baseline.heldInstances(paint: 42, length: list.count) == nil)
        #expect(baseline.stream == nil)
        let repeated = baseline.trimUnused(at: nil)
        #expect(!repeated)
        var hashes = InstanceBlockDigest.blocks(list)
        hashes.reserveCapacity(4096)
        baseline.content = .hashes(hashes)
        _ = baseline.trimUnused(at: 12)
        #expect(baseline.hashBlockCapacity <= 32)
        let stable = plan(publish(list, &tracker, paint: 42), previous: baseline)
        #expect(stable.spans.isEmpty && stable.baseline.shadow == nil)
        #expect(stable.baseline.hashBlockCount == 5)
        let second = plan(publish(list, &tracker, paint: 42), previous: stable.baseline)
        #expect(second.spans.isEmpty && second.baseline.shadow == list)
        let shrink = plan(publish(Array(list.dropLast()), &tracker), previous: baseline)
        #expect(shrink.baseline.shadow?.count == list.count - 1)
        list[127].rect.y = 1
        let changed = plan(publish(list, &tracker, paint: 42), previous: baseline)
        #expect(changed.spans == [64..<128])
        #expect(changed.baseline.shadow == list)
    }

    @Test func activeShadowAndHashesShrinkOnlyBeyondSlackThresholds() {
        var tracker = UploadPrefixTracker()
        var list = rectangles(512)
        list.reserveCapacity(620)
        var baseline = plan(publish(list, &tracker)).baseline
        #expect(baseline.shadowCapacity >= 620)
        _ = baseline.trimUnused(at: 7.5)
        let trimmed = baseline.shadowCapacity
        #expect(trimmed >= list.count + 32 && trimmed <= 588)
        #expect(baseline.shadow == list)
        _ = baseline.trimUnused(at: 7.75)
        #expect(baseline.shadowCapacity == trimmed)

        var empty: [RenderInstance] = []
        empty.reserveCapacity(256)
        baseline.content = .shadow(empty)
        _ = baseline.trimUnused(at: 7.9)
        #expect(baseline.shadowCapacity == 0)
        var digests: [InstanceBlockDigest] = []
        digests.reserveCapacity(18)
        baseline.content = .hashes(digests)
        _ = baseline.trimUnused(at: nil)
        #expect(baseline.hashBlockCapacity == 0)
        digests = InstanceBlockDigest.blocks(list)
        digests.reserveCapacity(28)
        baseline.content = .hashes(digests)
        _ = baseline.trimUnused(at: nil)
        #expect(baseline.hashBlockCapacity < 24 && baseline.hashBlockCount == 8)
    }

    @Test func sparseLoopWritesAreBoundToTheImmediatePrecedingGeneration() throws {
        var tracker = UploadPrefixTracker()
        let base = rectangles(100)
        let initial = publish(base, &tracker)
        let first = plan(initial)
        var current = initial
        var stream = try #require(current.instanceStream)
        current.instances[7].fill.y = 1
        current.instances[42].rect.y = 1
        #expect(current.instanceStream == nil)
        stream.recordPatch([7, 8, 9, 20, 41, 42])
        current.instanceStream = stream
        let second = plan(current, previous: first.baseline)
        #expect(second.patchedSlots == 6 && second.spans == [7..<10, 41..<43])
        #expect(replay(second.spans, from: base, to: current.instances))
        current.instances[98].rect.x = 20
        stream.recordPatch([98])
        current.instanceStream = stream
        let next = plan(current, previous: second.baseline)
        let missed = plan(current, previous: first.baseline)
        #expect(next.patchedSlots == 1 && next.spans == [98..<99])
        #expect(missed.patchedSlots == nil)
        #expect(replay(missed.spans, from: base, to: current.instances))
        for invalid: [UInt32] in [[98, 98], [99, 98], [200], []] {
            stream.patched = invalid
            let fallback = InstanceWritePlan(previous: second.baseline, instances: current.instances, stream: stream,
                                             environment: environment(current), strict: true)
            #expect(fallback.patchedSlots == nil && fallback.spans == [98..<99])
        }
    }

    @Test func accountingSeparatesSkippedScannedComparedAndUploadedBytes() throws {
        var tracker = UploadPrefixTracker()
        var stats = InstanceUploadStats()
        let initial = rectangles(101)
        let first = plan(publish(initial, &tracker))
        stats.record(first)
        let old = stats.snapshot(device: 7)
        var next = initial
        next[100].rect.x += 1
        let frame = publish(next, &tracker)
        let second = plan(frame, previous: first.baseline)
        stats.record(second)
        let delta = try #require(stats.snapshot(device: 7).checkedDelta(since: old))
        #expect(delta.writeCalls == 1 && delta.prefixHits == 1 && delta.skippedPrefixInstances == 100)
        #expect(delta.skippedPrefixBytes == 12800 && delta.scannedBytes == 128 && delta.uploadedBytes == 128)
        #expect(delta.uploadedSpans == 1 && delta.uploadedInstances == 1)
        #expect(delta.proofComparedInstances == 104 && delta.comparedInstances == 105)
        stats.record(plan(frame, previous: second.baseline))
        let repeated = stats.snapshot(device: 7)
        #expect(repeated.prefixFallbacks == 1 && repeated.rejectReasons.streamOrPaintMismatch == 1)
        stats.reset()
        #expect(stats.snapshot(device: 7).checkedDelta(since: old) == nil)
    }
}
