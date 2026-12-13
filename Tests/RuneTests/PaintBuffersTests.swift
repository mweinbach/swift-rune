import Testing
@testable import Rune

@Suite struct PaintBuffersTests {
    @Test func stateAndUploadsShareOnePaintPass() {
        let runtime = Runtime(state: 0, viewport: Vec2(80, 40)) { _, _ in
            el().sizeFull().mark(7).bg(.white)
        }
        var frame = runtime.renderFrame(at: 0)
        let original = frame
        let before = runtime.viewCommitCount
        let replacement = RGBA8Atlas(texels: [7, 8, 9, 255])
        runtime.withStateAndPaint(in: &frame) { state, paint in
            state = paint.instances.count
            #expect(paint.atlas === runtime.textSystem.glyphAtlas)
            #expect(paint.marks == original.marks)
            #expect(paint.surfaces.count == original.surfaces.count)
            paint.images = replacement
        }
        #expect(!frame.instances.isEmpty)
        #expect(runtime.state == frame.instances.count)
        #expect(runtime.viewCommitCount == before)
        #expect(frame.imageRevision != original.imageRevision)
        #expect(frame.images == replacement)
        #expect(original.images != replacement)
        runtime.withPaintBuffers(in: &frame) { paint in
            #expect(paint.instances == original.instances)
        }
    }

    @Test func customListsKeepOffsetsAndLeaveDefaultPassIntact() throws {
        let rt = Runtime(state: (), viewport: Vec2(80, 40)) { _, _ in el().sizeFull().bg(.white) }
        let context = CompositorFrame(deviceKey: .next(), pixelSize: (80, 40), dt: 0,
                                      updateMilliseconds: 0, srgbBlend: false, runtime: rt)
        var frame = rt.renderFrame(at: 0)
        frame.fadeStops = SIMD2(0.15, 0.9)
        frame.elidedLayers = [(index: 0, node: 42, signature: 123)]
        context.renderFrame = frame
        let item = RenderInstance(rect: SIMD4(1, 2, 3, 4))
        let lists = try context.prepareUILists([[item], [], [item, item]])
        #expect(lists.ranges == [0..<1, 1..<1, 1..<3])
        #expect(lists.frame.instances == [item, item, item])
        #expect(lists.frame.fadeStops == frame.fadeStops)
        #expect(lists.frame.elidedLayers.isEmpty)
        #expect(context.renderFrame?.elidedLayers.first?.node == 42)
        #expect(try context.prepareUI().instances == frame.instances)
        #expect(context.uiDrawCount == 0)
        context.endFrame()
        #expect(throws: CompositorError.expiredFrame) { try context.prepareUI() }
        #expect(throws: CompositorError.expiredFrame) { try context.prepareUILists([]) }
    }
}
