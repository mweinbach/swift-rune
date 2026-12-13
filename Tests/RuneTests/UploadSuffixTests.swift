import Testing
@testable import Rune

@Suite("Retained upload certification")
struct UploadSuffixTests {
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

    @Test func lazyCertificationResolvesOnceAndSkipsSmallOrUnkeptScenes() throws {
        var tracker = UploadPrefixTracker()
        let row = items()
        _ = publish(row, &tracker)
        let next = publish(row, &tracker)
        let other = next
        #expect(next.instanceStream?.hasPendingCertification == true)
        let proof = try #require(next.uploadPrefixProof)
        #expect(proof.prefixLen == row.count && proof.suffixLen == 0)
        #expect(other.instanceStream?.hasPendingCertification == false)
        #expect(other.uploadPrefixProof == proof)
        for n in [0, 1, 63] {
            _ = publish(items(n), &tracker)
            let frame = publish(items(n), &tracker)
            #expect(frame.instanceStream?.hasPendingCertification == false)
            #expect(frame.uploadPrefixProof?.prefixLen == 0)
        }
        _ = publish(row, &tracker)
        let notKept = publish(row, &tracker, eligible: false)
        #expect(notKept.instanceStream?.hasPendingCertification == false)
        #expect(notKept.uploadPrefixProof?.prefixLen == 0)
    }

    @Test func middleChangeSkipsBothSidesButNotAResizedTail() throws {
        var tracker = UploadPrefixTracker()
        var row = items()
        let first = plan(publish(row, &tracker))
        row[93].uv.w = Float(bitPattern: 0x7fc0_1abc)
        let frame = publish(row, &tracker)
        let proof = try #require(frame.uploadPrefixProof)
        #expect(proof.prefixLen == 93 && proof.suffixLen == 130)
        let next = plan(frame, first)
        #expect(next.spans == [93..<94])
        #expect(next.decision == .admitted(prefix: 93, checked: 6, suffix: 130))
        #expect(next.compared == 1)
        var stats = InstanceUploadStats()
        stats.record(next)
        let snapshot = stats.snapshot(device: 3)
        #expect(snapshot.skippedPrefixInstances == 223 && snapshot.scannedInstances == 1)
        for (n, i) in [94, 159, 223].enumerated() {
            var forged = row
            forged[i].uv.w = -0.0
            let decision = InstanceUploadBaseline.validate(proof, against: first.baseline,
                instances: forged, environment: env(frame), strict: false)
            #expect(decision == .rejected(.guardMismatch, checked: UInt64(4 + n)))
        }
        var hidden = row
        hidden[100].uv.w = -0.0
        let strict = InstanceUploadBaseline.validate(proof, against: first.baseline,
            instances: hidden, environment: env(frame), strict: true)
        #expect(strict == .rejected(.guardMismatch, checked: 223))
        row.remove(at: 110)
        let shorter = publish(row, &tracker)
        #expect(shorter.uploadPrefixProof?.suffixLen == 0)
        #expect(shorter.uploadPrefixProof?.prefixLen == 110)
    }

    @Test func leadingEditAdmitsASuffixAlone() throws {
        var tracker = UploadPrefixTracker()
        var row = items()
        let base = plan(publish(row, &tracker))
        row[0].fill.y = 0.5
        let next = plan(publish(row, &tracker), base)
        #expect(next.decision == .admitted(prefix: 0, checked: 3, suffix: row.count - 1))
        #expect(next.spans == [0..<1] && next.compared == 1)
    }

    @Test func balancedLayersAreAdmittedButSplitsMoveOutsideTheEntireOuterScope() throws {
        var tracker = UploadPrefixTracker()
        var row = items()
        let marker = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 512, 16), clip: NO_CLIP)
        row[10] = marker
        row[20] = .endLayer()
        row[80] = marker
        row[85] = marker
        row[120] = .endLayer()
        row[130] = .endLayer()
        let first = plan(publish(row, &tracker))
        row[98].rect.x += 1
        let frame = publish(row, &tracker)
        let proof = try #require(frame.uploadPrefixProof)
        #expect(proof.prefixHasLayers)
        #expect(proof.prefixLen == 80 && proof.suffixLen == 93)
        let current = plan(frame, first)
        #expect(current.decision.skipped == 80 && current.decision.skippedSuffix == 93)
        #expect(current.spans == [98..<99])
        row[85].params.w = layerMaskParam
        _ = publish(row, &tracker)
        let same = publish(row, &tracker)
        #expect(same.uploadPrefixProof?.prefixLen == 80)
        #expect(same.uploadPrefixProof?.suffixLen == 93)
        row[130] = row[14]
        let invalid = publish(row, &tracker)
        #expect(invalid.uploadPrefixProof?.prefixLen == 0 && invalid.uploadPrefixProof?.suffixLen == 0)
    }

    @Test func loopPatchRebasesNextBuildAndClearsAnEmptyTick() throws {
        var tracker = UploadPrefixTracker()
        var frame = publish(items(), &tracker)
        let original = frame.instanceStream
        frame.instances[75].fill.y = 0.5
        frame.instances[98].fill.z = 0.6
        tracker.finishPatch(&frame, base: original, indices: [75, 98], strict: false)
        let patched = try #require(frame.uploadPrefixProof)
        #expect(patched.baseStreamGen == original?.generation && patched.prefixLen == 75)
        #expect(patched.suffixLen == 125 && patched.proofComparedInstances == 0)
        let rebuilt = publish(frame.instances, &tracker)
        let proof = try #require(rebuilt.uploadPrefixProof)
        #expect(proof.baseStreamGen == patched.nextStreamGen)
        #expect(proof.prefixLen == 75 && proof.suffixLen == 125)
        tracker.finishPatch(&frame, base: rebuilt.instanceStream, indices: [], strict: false)
        #expect(frame.uploadPrefixProof?.prefixLen == 0 && frame.uploadPrefixProof?.suffixLen == 0)
    }

    @Test func liveCanvasRepaintCertifiesItsUnchangedNeighbors() throws {
        let rev = LiveRev()
        let rt = Runtime(state: (), viewport: Vec2(420, 20), pixelScale: 1) { _, _ in
            var root: El<Void> = el().size(420, 20)
            for i in 0..<160 {
                if i == 80 {
                    let chart: El<Void> = canvasWithLive(rev) { _, _, spare in
                        spare.rect([0, 0, 2, Float(5 + rev.get())], color: .white)
                    }
                    root = root.child(chart.key("chart").absolute(x: 160, y: 0).size(2, 20))
                } else {
                    root = root.child(el().absolute(x: Float(i * 2), y: 0).size(1, 16).bg(.white))
                }
            }
            return root
        }
        let first = rt.renderFrame(at: 0)
        rev.bump()
        let next = rt.renderFrame(at: 0.016)
        let proof = try #require(next.uploadPrefixProof)
        #expect(rt.activeShapeSplices == 1 && first.instances.count == next.instances.count)
        #expect(proof.baseStreamGen == first.instanceStream?.generation)
        #expect(proof.prefixLen >= 79 && proof.suffixLen >= 78)
        #expect(proof.prefixLen + proof.suffixLen < first.instances.count)
    }
}
