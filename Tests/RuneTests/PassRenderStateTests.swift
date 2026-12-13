// crates/rune-render/src/pass_tests.rs
import Testing
@testable import Rune

@Suite("Render state belongs to a single encoder")
struct PassRenderStateTests {
    private final class Binding {}

    @Test func identicalBindingsOnlyAdvanceTheVertexOffset() {
        let resources = (0..<5).map { _ in Binding() }
        defer { withExtendedLifetime(resources) {} }
        let ids = resources.map(ObjectIdentifier.init)
        var state = PassRenderState()
        #expect(state.changePipeline(ids[0]) == true)
        #expect(state.changePipeline(ids[0]) == false)
        #expect(state.changeVertex(ids[1], offset: 0, index: 0) == .bind)
        #expect(state.changeVertex(ids[1], offset: 128, index: 0) == .offset)
        #expect(state.changeVertex(ids[2], offset: 0, index: 2) == .bind)
        #expect(state.changeVertex(ids[2], offset: 0, index: 2) == .unchanged)
        #expect(state.changeVertex(ids[2], offset: 0, index: 3) == .bind)
        #expect(state.changePipeline(ids[3]) == true)
        #expect(state.changeVertex(ids[4], offset: 0, index: 2) == .bind)
        #expect(state.changeVertex(ids[2], offset: 0, index: 2) == .bind)
        #expect(state.changeVertex(ids[1], offset: 128, index: 0) == .unchanged)
        state.reset()
        #expect(state.changePipeline(ids[3]) == true)
        #expect(state.changeVertex(ids[1], offset: 128, index: 0) == .bind)
    }

    @Test func atlasAndTransferSeedsResetAfterSplit() {
        let glyph = Binding(), image = Binding()
        defer { withExtendedLifetime((glyph, image)) {} }
        var state = PassRenderState()
        for _ in 0..<2 {
            #expect(state.changeTexture(ObjectIdentifier(glyph), index: 0) == true)
            #expect(state.changeTexture(ObjectIdentifier(image), index: 1) == true)
            #expect(state.changeTexture(ObjectIdentifier(glyph), index: 0) == false)
            #expect(state.changeTransfer(0) == true)
            #expect(state.changeTransfer(0) == false)
            #expect(state.changeTransfer(2) == true)
            #expect(state.changeTexture(ObjectIdentifier(image), index: 0) == true)
            #expect(state.changeTexture(ObjectIdentifier(image), index: 1) == false)
            state.reset()
        }
    }
}
