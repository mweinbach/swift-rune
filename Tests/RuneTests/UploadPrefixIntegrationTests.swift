import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retained frame instance submission")
struct UploadPrefixIntegrationTests {
    private func drawing() -> Runtime<Bool> {
        let rt = Runtime(state: false, viewport: Vec2(256, 16), pixelScale: 1) { changed, _ in
            var root: El<Bool> = el().key("root").size(256, 16).bg(.black)
            for i in 0..<120 {
                let dot: El<Bool> = el().absolute(x: Float(i * 2), y: 0).size(1, 16).bg(.white)
                root = root.child(dot)
            }
            return root.child(el().key("tail").absolute(x: 244, y: 0).size(8, 16)
                .bg(changed ? .white : .black))
        }
        rt.srgbBlend = true
        return rt
    }

    @Test func proofsDoNotCrossRuntimeInstancesOrSurvivePublicEdits() throws {
        let a = drawing()
        let first = a.renderFrame(at: 0)
        let empty = try #require(first.uploadPrefixProof)
        #expect(empty.baseStreamGen == 0 && empty.nextStreamGen != 0 && empty.prefixLen == 0)
        // An idle poll returns the very same stream. Force an actual
        // rebuild of the identical scene to exercise certification.
        let idle = a.renderFrame(at: 0.05)
        #expect(a.idleBuildSkips == 1)
        #expect(idle.uploadPrefixProof == empty)
        a.markNeedsCommit(settle: true)
        let repeated = a.renderFrame(at: 0.1)
        let repeatedProof = try #require(repeated.uploadPrefixProof)
        #expect(repeatedProof.baseStreamGen == empty.nextStreamGen)
        #expect(repeatedProof.prefixLen == first.instances.count && repeatedProof.prefixLen >= 120)
        let b = drawing()
        let other = try #require(b.renderFrame(at: 0).uploadPrefixProof)
        #expect(other.nextStreamGen != empty.nextStreamGen && other.baseStreamGen == 0)
        var changed = repeated
        changed.instances[4].fill.x = 0.25
        #expect(changed.uploadPrefixProof == nil && repeated.uploadPrefixProof != nil)
        a.state = true
        a.markNeedsCommit(settle: true)
        let fresh = a.renderFrame(at: 0.2)
        let proof = try #require(fresh.uploadPrefixProof)
        #expect(proof.baseStreamGen == repeatedProof.nextStreamGen)
        #expect(proof.prefixLen == fresh.instances.count - 1)
        #expect(fresh.instances.last?.fill == Color.white.simd4(srgb: true))
    }

    @Test func layerAndMarkBoundariesDisablePrefixReuse() {
        for marked in [true, false] {
            let rt = Runtime(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in
                let child: El<Void> = el().size(16, 16).bg(.white)
                let container = el().size(24, 24).bg(.black).child(child)
                return marked ? container.mark(13) : container.layerOpacity(0.5)
            }
            _ = rt.renderFrame(at: 0)
            let next = rt.renderFrame(at: 1)
            #expect(next.uploadPrefixProof?.prefixLen == 0)
            #expect(marked ? next.marks.contains(13) : next.instances.contains { $0.params.y == KIND_LAYER })
        }
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test func tailOnlyUploadAndLoopPatchProduceExactPixels() throws {
        let gpu = try OffscreenGPURenderer()
        let rt = drawing()
        let first = rt.renderFrame(at: 0)
        let base = try gpu.renderOffscreen(first)
        let initial = try #require(gpu.uploadFastPathSnapshot())
        #expect(initial.uploadedInstances == UInt64(first.instances.count))
        rt.state = true
        rt.markNeedsCommit(settle: true)
        let next = rt.renderFrame(at: 0.1)
        let second = try gpu.renderOffscreen(next)
        let total = try #require(gpu.uploadFastPathSnapshot())
        let delta = try #require(total.checkedDelta(since: initial))
        #expect(delta.prefixHits == 1 && delta.uploadedSpans == 1)
        #expect(delta.skippedPrefixInstances == UInt64(next.instances.count - 1))
        #expect(delta.uploadedBytes == 128)
        #expect(base.rgba[247 * 4] == 0 && second.rgba[247 * 4] == 255)
        #expect(base.rgba.prefix(240 * 4).elementsEqual(second.rgba.prefix(240 * 4)))

        let loop = Runtime(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in
            let pulse = Cycle(period: 1, phase: 0, stops: [(0, 1), (0.5, 0.2), (1, 1)], still: 1)
            let dot = DotCycleDot(x: 2, y: 2, size: 8, radius: 0, still: 1, cycle: pulse)
            return el().size(64, 64).bg(.black).child(
                el().size(16, 16).dotCycle(DotCycle(view: 16, color: .white, fps: 30, dots: [dot])))
        }
        loop.srgbBlend = true
        var active = loop.renderFrame(at: 0)
        let bright = try gpu.renderOffscreen(active)
        let beforePatch = try #require(gpu.uploadFastPathSnapshot())
        let patched = try loop.loopStep(frame: &active, dt: 0.25).get()
        #expect(patched.count == 1)
        // The patch has a fresh generation. Tiny streams publish an
        // empty proof and use the explicit sparse indices for upload.
        let patchProof = try #require(active.uploadPrefixProof)
        #expect(patchProof.nextStreamGen != active.instanceStream?.patchBase)
        #expect(patchProof.baseStreamGen == 0)
        #expect(patchProof.prefixLen == 0 && patchProof.suffixLen == 0)
        let faint = try gpu.renderOffscreen(active)
        let afterPatch = try #require(gpu.uploadFastPathSnapshot())
        let patchDelta = try #require(afterPatch.checkedDelta(since: beforePatch))
        #expect(patchDelta.patchedCalls == 1 && patchDelta.uploadedInstances == 1)
        #expect(patchDelta.scannedInstances == 1 && patchDelta.uploadedSpans == 1)
        #expect(bright.rgba[(4 * 64 + 4) * 4] > faint.rgba[(4 * 64 + 4) * 4])

        // Replay the original frame, then the fully patched one. The sparse
        // index list cannot be used against the wrong buffer generation.
        let oldAgain = try gpu.renderOffscreen(first)
        let patchedAgain = try gpu.renderOffscreen(active)
        #expect(oldAgain.rgba == base.rgba && patchedAgain.rgba == faint.rgba)
        let repeated = try #require(gpu.uploadFastPathSnapshot())
        #expect(repeated.patchedCalls == afterPatch.patchedCalls)
        #if canImport(Metal)
        let summary = gpu.metal.takeUploadPrefixStats()
        #else
        let summary = gpu.gl.takeUploadPrefixStats()
        #endif
        let reset = try #require(gpu.uploadFastPathSnapshot())
        #expect(summary == repeated && reset.writeCalls == 0)
        #expect(reset.checkedDelta(since: repeated) == nil)
    }
    #endif
}
