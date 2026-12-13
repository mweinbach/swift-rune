// crates/rune/src/system_material/tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("A material is admitted by its body, independently of its shadow")
struct MaterialClipVisibilityTests {
    private struct Sample {
        var y: Float = -70
        var clip: Float = 60
        var isolateParent = false
        var isolateCard = false
        var rotate = false
    }

    private func make(_ sample: Sample) -> Runtime<Sample> {
        Runtime(state: sample, viewport: Vec2(200, 120), pixelScale: 2) { item, _ in
            var card: El<Sample> = el().key("card").absolute(x: 30, y: item.y).size(120, 60)
                .rounded(18).shadow(Shadow(x: 0, y: 8, blur: 24, color: .black))
                .systemMaterial(.popover)
            if item.isolateCard {
                card = card.opacity(0.8).child(el().size(10, 10).bg(.white))
            }
            if item.rotate { card = card.rotate(0.05) }
            let inner = item.isolateParent ? el().size(200, 60).opacity(0.8).child(card) : card
            return el().size(200, 120).child(
                el().absolute(x: 0, y: 60).size(200, item.clip).clipRounded(0).child(inner))
        }
    }

    @Test func hiddenBodyKeepsItsShadowAndUsesNoNativeSlotOrFallback() {
        for mode in 0..<4 {
            let runtime = make(.init())
            runtime.setTransparent(true)
            switch mode {
            case 1:
                runtime.nativeMaterials = true
            case 2:
                runtime.tracksWindowsMaterials = true
                runtime.windowsAcrylicMaterials = true
            case 3:
                #if os(Linux)
                runtime.windowEffects.wayland.materialsEnabled = true
                #else
                continue
                #endif
            default: break
            }
            let frame = runtime.renderFrame(at: 0)
            #expect(frame.materials.isEmpty)
            #expect(runtime.systemMaterials().isEmpty)
            #expect(frame.instances.contains { $0.params.y == KIND_SHADOW })
            #expect(runtime.element(byKey: "card")?.materialFallback == false)
            #expect(!runtime.materialFallbackWarned)
        }
    }

    @Test(arguments: [false, true])
    func strictIntersectionSurvivesIsolatedOpacityAndRotation(gpu: Bool) {
        for sample in [Sample(y: -60), Sample(y: -59), Sample(y: -20, clip: 0),
                       Sample(isolateParent: true), Sample(isolateCard: true), Sample(y: -75, rotate: true)] {
            let runtime = make(sample)
            runtime.nativeMaterials = true
            if gpu { _ = runtime.renderFrame(at: 0) } else { _ = runtime.frame(at: 0) }
            #expect(runtime.systemMaterials().count == (sample.y == -59 ? 1 : 0), "sample \(sample)")
        }
    }

    @Test func offscreenCardDoesNotDisplaceVisibleMaterialsAtCapacity() {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 2) { _, _ in
            var root: El<Void> = el().size(200, 120).child(
                el().key("offscreen").absolute(x: 30, y: -70).size(120, 60).rounded(18)
                    .shadow(Shadow(x: 0, y: 8, blur: 24, color: .black)).systemMaterial(.popover))
            for i in 0..<MAX_NATIVE_MATERIALS {
                root = root.child(el().key("vis-\(i)").absolute(x: Float(i * 30), y: 20)
                    .size(20, 20).systemMaterial(.glass))
            }
            return root
        }
        runtime.nativeMaterials = true
        let frame = runtime.renderFrame(at: 0)
        #expect(frame.materials.count == MAX_NATIVE_MATERIALS)
        #expect(frame.materials.allSatisfy { $0.material == .glass })
        #expect(frame.instances.contains { $0.params.y == KIND_SHADOW })
        #expect(runtime.lastElements.allSatisfy { !$0.materialFallback })
        #expect(!runtime.materialFallbackWarned)
    }

    @Test func overridesClampAndNonfiniteValuesClearThePreset() throws {
        let clamped = MaterialParams().tintOpacity(1.5).luminosityOpacity(-0.2).saturation(9)
        #expect(clamped.tint == nil)
        #expect(clamped.tintOpacity == 1)
        #expect(clamped.luminosityOpacity == 0)
        #expect(clamped.saturation == MaterialParams.maxSaturation)
        let cleared = clamped.tintOpacity(.nan).luminosityOpacity(.infinity).saturation(-.infinity)
        #expect(cleared == .default)
        var direct = MaterialParams(tintOpacity: 1.5, luminosityOpacity: -0.2, saturation: 9)
        #expect(direct == clamped)
        direct.luminosityOpacity = .infinity
        direct.saturation = -.infinity
        direct.tintOpacity = .nan
        #expect(direct == .default)
        let data = Data(#"{"tintOpacity":1.5,"luminosityOpacity":-0.2,"saturation":9}"#.utf8)
        let decoded = try JSONDecoder().decode(MaterialParams.self, from: data)
        #expect(decoded == clamped)
        #expect(try JSONDecoder().decode(MaterialParams.self, from: JSONEncoder().encode(decoded)) == clamped)
    }

    @MainActor @Test func residentLayerPreservesOverridesUntilTheNextChange() throws {
        let initial = MaterialParams(tint: Color(r: 0.1, g: 0.2, b: 0.5, a: 1),
                                     tintOpacity: 0.12, luminosityOpacity: 0.65, saturation: 1.75)
        let updated = MaterialParams(tintOpacity: 0.30, luminosityOpacity: 0.80, saturation: 0.5)
        let runtime = Runtime(state: (initial, Color.black), viewport: Vec2(240, 120), pixelScale: 1) { state, _ in
            el().key("root").size(240, 120).cache().child(
                el().key("card").absolute(x: 10, y: 10).size(180, 60).rounded(16)
                    .systemMaterialWith(.glass, state.0))
                .child(el().key("indicator").absolute(x: 200, y: 30).size(20, 20).bg(state.1))
        }
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 240, height: 120)
        painter.registerTracker(runtime.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        var firstRaster: [UInt8] = []
        for index in 0..<6 {
            if index == 2 { runtime.update { value, _ in value.0 = updated } }
            if index == 4 {
                runtime.update { value, tx in
                    value.1 = .white
                    tx.instant()
                }
            }
            let frame = runtime.renderFrame(at: Double(index) / 60)
            // Material draws are captured separately from the resident pixel signature.
            // The new metadata must publish even when the original pixels stay warm.
            #expect(frame.elidedLayers.isEmpty == (index == 0 || index == 4))
            let draw = try #require(frame.materials.first)
            #expect(frame.materials.count == 1)
            #expect(draw.material == .glass)
            #expect(draw.continuous)
            #expect(draw.params == (index < 2 ? initial : updated))
            #expect(runtime.systemMaterials() == frame.materials)
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            if index == 0 { firstRaster = target.pixels }
            #expect((target.pixels == firstRaster) == (index < 4))
        }
    }
}
