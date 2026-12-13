// crates/rune/src/runtime/paint/retained/timeline_pose_tests.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Retained scrollport corner clearance")
struct RetainedRoundedViewportTests {
    @Test(arguments: [Float(0), 4, 12])
    func pretrimOnlyWhenEveryAncestorCornerClears(_ inset: Float) throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(240, 240), pixelScale: 1) { _, _ in
            let rows: [El<Void>] = (0..<18).map { i in
                el().key("row-\(i)").size(180, 32).shrink(0).bg(i.isMultiple(of: 2) ? .black : .white)
            }
            let spec = RetainedLayerSpec(id: 8).withScroll(.vertical(.vertical(0, 640), initialY: 0))
            let scroll: El<Void> = col().key("viewport").size(200, 200 - 2 * inset).scrollY().gap(4)
                .children(rows).retainedLayer(spec)
            return el().sizeFull().bg(.black).child(
                col().key("shell").absolute(x: 20, y: 20).size(200, 200).clipCorners(10)
                    .child(el().size(200, inset)).child(scroll).child(el().size(200, inset)))
        }
        for i in 0...16 { _ = runtime.renderFrame(at: Double(i) / 120) }
        if inset < 10 {
            #expect(runtime.presentLayerContent(8) == nil)
            return
        }
        let content = try #require(runtime.presentLayerContent(8))
        #expect(content.paintedCoverage.clipProvenance == .provenFixedRect)
        #expect(content.paintedCoverage.fixedViewportBox)
        #expect(content.instances.allSatisfy { $0.fade == .zero })
        let pose = try runtime.presentArmPoseHeadless(SIMD2(240, 240))
        #expect(pose.layerId == 8)
    }
}
