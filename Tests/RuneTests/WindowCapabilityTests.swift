// crates/rune/src/runtime/tests/{window_wake,renderer_kind_backing}.rs
import Testing
@testable import Rune

@Suite("Window-scoped rendering tier and native menubar")
struct WindowCapabilityTests {
    private final class Counts {
        var views = 0
        var memos = 0
        var tier: RenderTier?
        var native = false
        var kind: RendererKind?
    }

    private func window(_ counts: Counts) -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(200, 100)) { _, cx in
            counts.views += 1
            counts.tier = cx.renderTier()
            counts.kind = cx.rendererKind()
            counts.native = cx.hasNativeMenubar()
            var child = cx
            child.clearChrome()
            #expect(child.renderTier() == nil && child.rendererKind() == .gpu)
            #expect(!child.hasNativeMenubar())
            let card: El<Int> = memo("bar-memo", deps: 0) {
                counts.memos += 1
                return el().key("memo-inner").size(20, 10)
            }
            return col().child(el().key(counts.native ? "native-bar" : "fallback-bar").size(40, 20)).child(card)
        }
    }

    @Test func outlineGlidingDefaultsToEnabledAndOnlyChangesDirtyTheWindow() {
        let counts = Counts()
        let rt = window(counts)
        _ = rt.frame(at: 0)
        #expect(rt.outlineGliding())
        rt.setOutlineGliding(true)
        #expect(!rt.hasPendingCommit)
        rt.setOutlineGliding(false)
        #expect(rt.hasPendingCommit && !rt.outlineGliding())
        _ = rt.frame(at: 0)
        rt.setOutlineGliding(false)
        #expect(!rt.hasPendingCommit && counts.views == 2)
    }

    @Test func nativeBarInvalidatesMemosOnlyOnTransitions() {
        let counts = Counts()
        let rt = window(counts)
        _ = rt.frame(at: 0)
        #expect(!rt.hasNativeMenubar() && rt.element(byKey: "fallback-bar") != nil)
        rt.setHasNativeMenubar(false)
        _ = rt.frame(at: 0.1)
        #expect(counts.views == 1 && counts.memos == 1)
        rt.setHasNativeMenubar(true)
        _ = rt.frame(at: 0.2)
        #expect(counts.native && rt.element(byKey: "native-bar") != nil)
        #expect(counts.views == 2 && counts.memos == 2)
        rt.setHasNativeMenubar(false)
        _ = rt.frame(at: 0.3)
        #expect(!counts.native && rt.element(byKey: "fallback-bar") != nil)
        #expect(counts.views == 3 && counts.memos == 3)
    }

    @Test func tierIsIndependentOfRendererKindAndOtherWindows() {
        let counts = Counts(), other = Counts()
        let rt = window(counts), second = window(other)
        _ = rt.frame(at: 0)
        _ = second.frame(at: 0)
        #expect(!rt.setRenderTier(nil))
        #expect(!rt.hasPendingCommit && counts.tier == nil && counts.kind == .gpu)
        #expect(second.setRenderTier(.softwareCpu))
        let sequence: [RenderTier?] = [.hardwareGpu, .softwareGpu, .softwareCpu, .softwareGpu, nil]
        for (index, tier) in sequence.enumerated() {
            #expect(rt.setRenderTier(tier))
            #expect(rt.hasPendingCommit && rt.renderTier() == tier)
            _ = rt.frame(at: 0)
            #expect(counts.tier == tier && counts.kind == .gpu)
            #expect(counts.views == index + 2 && counts.memos == index + 2)
            #expect(!rt.setRenderTier(tier))
            #expect(!rt.hasPendingCommit)
            _ = rt.frame(at: 0)
            #expect(counts.views == index + 2 && counts.memos == index + 2)
        }
        rt.setRenderTier(.softwareGpu)
        _ = rt.frame(at: 0)
        rt.setRendererKind(.cpu)
        _ = rt.frame(at: 0)
        #expect(counts.tier == .softwareGpu && counts.kind == .cpu)
        _ = second.frame(at: 0)
        #expect(other.tier == .softwareCpu && other.kind == .gpu && other.views == 2)
    }
}
