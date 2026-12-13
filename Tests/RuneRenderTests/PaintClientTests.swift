import RunePaint
import Testing

@Suite("Standalone RunePaint client")
struct PaintClientTests {
    @Test func sharedInstanceAndUniformLayouts() {
        let painted: Instance = .init(rect: [0, 0, 8, 5], fill: [1, 0, 0, 1])
        let native: RenderInstance = painted
        let fields: OpacityFields = Kind.rect.opacityFields
        let points: Points = .none
        #expect(native == painted && INSTANCE_WORDS == 32)
        #expect(MemoryLayout<Instance>.stride == 128)
        #expect(fields.fill && fields.border && fields.paramsW && !fields.uv)
        #expect(points == InstancePoints())
        let paint = Globals(viewport: [8, 5], flags: [1, 0, 0, 0])
        var nativeGlobals = RenderGlobals(projection: [10, 12, 40, 30])
        nativeGlobals.paintGlobals = paint
        #expect(nativeGlobals.paintGlobals == paint)
        #expect(nativeGlobals.projection == [10, 12, 40, 30])
        #expect(MemoryLayout<Globals>.size == 32)
        #expect(MemoryLayout<Globals>.offset(of: \.flags) == 16)
    }

    @Test func transformHelpersAndDistinctPaintBlend() {
        let bounds: SIMD4<Float> = [0, 0, 30, 40]
        let angle: Float = 0.7
        let pivot: SIMD2<Float> = [15, 20]
        let transform: LayerTransform = .rotation(angle: angle, pivot: pivot)
        #expect(turnedBounds(bounds, angle: angle, pivot: pivot) == transform.forwardBounds(bounds))
        #expect(PERSPECTIVE_W_EPS == 1e-6 && MAX_LAYER_BLUR_SIGMA == 64)
        #expect(LAYER_AFFINE_PARAM == 3 && LAYER_PERSPECTIVE_PARAM == 5)
        let blend: PaintBlend = .plusLighter
        let motion: Blend = .merge
        #expect(blend == RenderBlend.plusLighter && motion == .merge)
    }
}

extension PaintClientTests {
    @Test func placementWordMasksAndExplicitLayerStops() {
        let fields = Points(radiiXY: true, radiiZW: true, borderXY: true, borderZW: true, uvXY: true)
        #expect(fields.xWordsMask() == 0x10_5050)
        #expect(fields.yWordsMask() == 0x20_A0A0)
        #expect(fields.xyWordsMask() == 0x30_F0F0)
        #expect(InstanceWord.rectX == 0 && InstanceWord.clipX0 == 24 && InstanceWord.clipX1 == 26)
        let stops: SIMD2<Float> = [150300, 110100]
        var paint = Instance.beginLayer(bounds: [0, 0, 10, 10], clip: NO_CLIP).withFadeStops(stops)
        #expect(paint.params.w == LAYER_FADE_STOPS_PARAM)
        paint.scaleOpacity(0.625)
        #expect(paint.layerFadeStops == stops)
        #expect(paint.fill.w == 0.625)
    }
}
