import Testing
@testable import Rune

@Suite struct PaintBufferProjectionTests {
    private func address<T>(_ a: [T]) -> UInt? {
        a.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map { UInt(bitPattern: $0) }
        }
    }

    @Test func scopedProjectionsShareCommandsAndRespectFrameIdentity() throws {
        let rt = Runtime(state: SIMD4<UInt32>.zero, viewport: Vec2(80, 40)) { _, _ in
            row().child(el().size(30, 30).mark(7).bg(.white))
                .child(el().size(30, 30).mark(9).bg(.black))
        }
        var frame = rt.renderFrame(at: 0)
        let initial = rt.viewCommitCount
        let commands = address(frame.instances), marks = address(frame.marks)
        try #require(!frame.instances.isEmpty && frame.instances.count == frame.marks.count)
        #expect(address(rt.instances(in: frame)) == commands)
        #expect(address(rt.marks(in: frame)) == marks)
        #expect(rt.surfaces(in: frame).isEmpty)
        let count = rt.splitStateAndPaintMut(in: &frame) { state, paint in
            #expect(paint.atlas === rt.textSystem.glyphAtlas)
            #expect(address(paint.instances) == commands)
            #expect(address(paint.marks) == marks)
            state.x = UInt32(paint.instances.count)
            state.y = UInt32(paint.marks.filter { $0 == 7 || $0 == 9 }.count)
            state.z = UInt32(paint.surfaces.count)
            return paint.instances.count
        }
        #expect(Int(rt.state.x) == count)
        #expect(rt.state.y >= 2 && rt.state.z == 0)
        #expect(rt.viewCommitCount == initial)
        let replacement = RGBA8Atlas(texels: [34, 56, 78, 255])
        enum Stop: Error { case now }
        #expect(throws: Stop.now) {
            try rt.paintBuffersMut(in: &frame) { paint in
                paint.images = replacement
                throw Stop.now
            }
        }
        #expect(frame.images == replacement)
        #expect(address(frame.instances) == commands)
        #expect(address(frame.marks) == marks)
        _ = rt.renderFrame(at: 1)
        #expect(address(rt.instances(in: frame)) == commands)
        #expect(address(rt.marks(in: frame)) == marks)
    }

    @Test func zeroSizedStateAndSharedTextSystem() {
        let rt = Runtime(state: (), viewport: Vec2(40, 40)) { _, _ in el().sizeFull().bg(.white) }
        var frame = rt.renderFrame(at: 0)
        rt.splitStateAndPaintMut(in: &frame) { _, paint in
            #expect(!paint.instances.isEmpty)
        }
        let identity = rt.splitStateAndTextMut { _, text in ObjectIdentifier(text) }
        #expect(identity == ObjectIdentifier(rt.textSystem))
        let measured = Runtime(state: 0, viewport: Vec2(40, 40)) { _, _ in el() }
        let value = measured.withStateAndText { state, text in
            state = text.cachedLayoutCount + 1
            return text.glyphAtlas
        }
        #expect(measured.state == 1)
        #expect(value === measured.textSystem.glyphAtlas)
    }
}
