import Testing
@testable import Rune

@Suite("Atlas and resident resource validity during frame upload")
struct PaintUploadTests {
    private func window(_ shared: SharedState<Int>) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(24, 24), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
        }
        rt.linkSharedState(shared, waker: Waker {})
        _ = rt.renderFrame(at: 0)
        return rt
    }

    @Test func publicInvalidationReachesPeersButUploadChangesStayLocal() {
        let shared = SharedState(state: 0)
        let a = window(shared), b = window(shared)
        #expect(!a.hasPendingCommit && !b.hasPendingCommit)
        let unchanged = a.beginPaintUpload()
        a.finishPaintUpload(unchanged)
        #expect(!a.hasPendingCommit)
        let page = a.beginPaintUpload()
        a.textSystem.glyphAtlas.resetAll()
        a.finishPaintUpload(page)
        #expect(a.hasPendingCommit)
        #expect(!b.hasPendingCommit)
        _ = a.renderFrame(at: 1)
        #expect(!a.hasPendingCommit)
        a.invalidate()
        #expect(a.hasPendingCommit && b.hasPendingCommit)
    }

    @Test func outlineRetirementAndCacheShrinkInvalidateThePreparedFrame() {
        let runtime = window(SharedState(state: 0))
        let outline = runtime.beginPaintUpload()
        runtime.textSystem.glyphAtlas.withOutlineStore { $0.reset() }
        runtime.finishPaintUpload(outline)
        #expect(runtime.hasPendingCommit)
        _ = runtime.renderFrame(at: 1)
        let added = runtime.beginPaintUpload()
        runtime.residentCacheTracker.replaceAll(with: [100: 42])
        runtime.finishPaintUpload(added)
        #expect(!runtime.hasPendingCommit)
        let evicted = runtime.beginPaintUpload()
        #expect(evicted.residents == 1)
        runtime.residentCacheTracker.evict(nodeId: 100)
        runtime.finishPaintUpload(evicted)
        #expect(runtime.hasPendingCommit)
    }

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @Test @MainActor func actualGlPreparationHasOneBalancedUploadStage() throws {
        var stages: [FrameStageEvent] = []
        let observer = HostObservability(WindowObservability(onFrameStage: { stages.append($0) }))
        try withTestGLTarget { renderer, capture in
            let runtime = window(SharedState(state: 0))
            let frame = runtime.renderFrame(at: 1)
            _ = try capture(24, 24) {
                try observer.withScopedStages(seq: 4) {
                    _ = try renderer.draw(frame, compositor: nil, runtime: runtime, at: 1)
                }
            }
        }
        let uploads = stages.filter { $0.stage == .upload }
        #expect(uploads.map(\.boundary) == [.begin, .end])
        #expect(uploads.map(\.seq) == [4, 4])
    }
    #endif
}
