import Testing
@testable import Rune

@Suite("Wayland backdrop availability and frame material regions")
struct WaylandWindowBackdropTests {
    private typealias Policy = WaylandBackdropPolicy
    private typealias Regions = WaylandBlurRegionMath

    @Test func opaqueWindowAdvertisesOnlySupportedTransitions() {
        for proto: Policy.CompositorProtocol in [
            .none, .extBackgroundEffect(blurCapable: false), .extBackgroundEffect(blurCapable: true), .kdeKwinBlur
        ] {
            for alpha: SurfaceCompositeAlphaMode? in [nil, .opaque, .preMultiplied, .postMultiplied, .inherit] {
                var inputs = Policy.Inputs(requested: .blur, transparent: false, alphaMode: alpha, protocol: proto)
                let available = proto.supportsBlur && alpha != nil
                #expect(Policy.hostSupportsBlur(inputs) == available)
                #expect(Policy.supportedMask(inputs) == (available ? Policy.blurSupportBit : 0))
                #expect(Policy.eligibleBackdrop(inputs) == nil)
                inputs.transparent = true
                let canActivate = available && alpha != .opaque
                #expect(Policy.eligibleBackdrop(inputs) == (canActivate ? .blur : nil))
                inputs.cpuPainter = true
                #expect(!Policy.hostSupportsBlur(inputs))
                inputs.cpuPainter = false
                inputs.isWayland = false
                #expect(!Policy.hostSupportsBlur(inputs))
            }
        }
    }

    #if os(Linux)
    @Test func onlyVisibleTranslucentTintContributesToTheRegion() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(160, 60), pixelScale: 2) { _, _ in
            el().size(160, 60)
                .child(el().absolute(x: 4, y: 4).size(28, 28).systemMaterial(.glass).bg(.white))
                .child(el().absolute(x: 38, y: 4).size(28, 28).opacity(0.08).systemMaterial(.glass))
                .child(el().absolute(x: 72, y: 4).size(28, 28).rounded(4).systemMaterial(.popover)
                    .bg(Color(r: 0.8, g: 0.4, b: 0.1, a: 0.4)))
                .child(el().absolute(x: 106, y: 4).size(28, 28).systemMaterial(.glass))
        }
        rt.setTransparent(true)
        rt.windowEffects.wayland.materialsEnabled = true
        let frame = rt.renderFrame(at: 0)
        #expect(frame.materials.count == 4)
        let paint = frame.materials.compactMap(\.waylandBlur)
        #expect(paint.map(\.rect) == [[144, 8, 56, 56], [212, 8, 56, 56]])
        #expect(paint.map(\.radius) == [8, 0])
        let tinted = try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.rect.x == 144 })
        #expect(abs(tinted.fill.w - 0.4) < 0.0001)
        #expect(!frame.instances.contains { $0.params.y == KIND_RECT && $0.rect.x == 212 && $0.fill.w > 0 })
        #expect(frame.clearColor == .zero)
    }

    @Test func materialRegionUsesAncestorClipAndBackingScale() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(120, 60), pixelScale: 2) { _, _ in
            el().size(120, 60).child(el().absolute(x: 12, y: 6).size(30, 20).clip()
                .child(el().absolute(x: 10, y: 5).size(60, 35).systemMaterial(.popover)))
        }
        rt.setTransparent(true)
        rt.windowEffects.wayland.materialsEnabled = true
        for t in [0.0, 1.0] {
            let frame = rt.renderFrame(at: t)
            let materials = frame.materials.compactMap(\.waylandBlur)
            let blur = try #require(materials.first)
            #expect(blur.clip == [24, 12, 84, 52])
            let region = Regions.buildElementsRegion(
                materials: materials, hasMaterials: true, windowScale: 2, surfaceLogical: (120, 60)
            )
            #expect(Regions.buildBlurRegionRects(region) == [.init(x: 22, y: 11, width: 20, height: 15)])
        }
    }
    #endif
}
