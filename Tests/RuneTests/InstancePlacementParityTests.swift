import Testing
@testable import Rune

@Suite("Origin-relative placement and opacity payloads")
struct InstancePlacementParityTests {
    private typealias Vec = SIMD4<Float>
    private typealias Point = SIMD2<Float>

    private func hash(_ instance: RenderInstance, at origin: Point) -> Int {
        var h = Hasher()
        instance.hashRelative(origin: origin, into: &h)
        return h.finalize()
    }

    private func words(_ instance: RenderInstance) -> [UInt32] {
        withUnsafeBytes(of: instance) { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// The second column lists the additional XY word pairs placed by each kind.
    private var samples: [(RenderInstance, [Int])] {
        let clip = Vec(5, 6, 100, 200)
        let fade = packFade(width: [4, 0, 0, 6], origin: clip, clip: [9, 6, 100, 194])
        func item(_ kind: RenderPrimitiveKind, radii: Vec = .zero, border: Vec = .zero,
                  uv: Vec = .zero, flags: Float = 0, clip c: Vec? = nil) -> RenderInstance {
            RenderInstance(rect: [10.25, 20.5, 30, 40], radii: radii, fill: [0.5, 0.25, 0.125, 1],
                           border: border, params: [0, kind.floatValue, 0, flags], uv: uv, clip: c ?? clip, fade: fade)
        }
        let layer = RenderInstance.beginLayer(bounds: [0, 0, 120, 90], clip: clip, spec: .init(opacity: 0.5))
        let r = InstanceWord.radii, b = InstanceWord.border.lowerBound, u = InstanceWord.uv
        return [
            (item(.rect, radii: [2, 3, 4, 5], border: [0.1, 0.2, 0.3, 0.4]), []),
            (item(.shadow, radii: .init(repeating: 6), uv: [-2, -3, -50, 60]), []),
            (item(.glyph, radii: [1, 0, 0, 0], uv: [128, 64, 9, 12]), []),
            (item(.glyph, radii: [12.5, 40.25, 0.75, 1.5], border: [3, 17, 0.5, 0]), [r]),
            (item(.segment, radii: [10, 20, 30, 40]), [r, r + 2]),
            (item(.triangle, radii: [10, 20, 30, 40], uv: [15, 25, 0, 0]), [r, r + 2, u]),
            (item(.image, border: [-0.0, 5, 50, 90], uv: [64, 32, 16, 16], flags: 1), []),
            (item(.image, border: [12, 34, 50, 60], uv: [64, 32, 16, 16], flags: 3), [b]),
            (layer, []), (layer.turned(angle: 0.3, pivot: [50, 60]), [b + 2]),
            (item(.layer, radii: [40, 50, 3, 5]), [r]),
            (item(.layer, radii: packU64F32(0x0004_0003_0002_0001), uv: packU64F32(77), flags: 1), []),
            (item(.effect, border: [7, 9, 0, 0], uv: [1.5, -2, 3, 4]), []),
            (item(.backdropBlur, radii: .init(repeating: 8)), []),
            (.endLayer(), []), (item(.rect, clip: NO_CLIP), []),
            (item(.rect, clip: [-1e6, 30, 1e6, 300]), [])
        ]
    }

    @Test func movingTogetherKeepsTheLayerSignature() {
        let origin = Point(4, 18)
        let moves: [Point] = [[0, -37], [3.5, 120.25], [-0.015625, 8], [-640, -1024.5]]
        for (original, extras) in samples {
            let old = hash(original, at: origin)
            for offset in moves {
                var item = original, expected = words(original)
                func shift(_ index: Int) {
                    let old = Float(bitPattern: expected[index])
                    let delta = offset[index & 1]
                    if delta != 0 { expected[index] = (old + delta).bitPattern }
                }
                for base in [InstanceWord.rect] + extras { shift(base); shift(base + 1) }
                item.translateGeometry(dx: offset.x, dy: offset.y)
                #expect(words(item) == expected)
                for side in 0..<4 where abs(original.clip[side]) < 1e6 {
                    shift(InstanceWord.clip + side)
                }
                item = original
                item.translate(dx: offset.x, dy: offset.y)
                #expect(words(item) == expected)
                #expect(hash(item, at: origin + offset) == old)
            }
            for index in extras {
                var edited = original
                withUnsafeMutableBytes(of: &edited) { bytes in
                    let value = Float(bitPattern: bytes.load(fromByteOffset: index * 4, as: UInt32.self))
                    bytes.storeBytes(of: value + 1, toByteOffset: index * 4, as: Float.self)
                }
                #expect(hash(edited, at: origin) != old)
            }
        }
    }

    @Test func stationaryAxisPreservesSignedZeroAndHashCastsSaturate() {
        var item = RenderInstance(rect: [-0.0, 3, 1, 1], clip: [-0.0, 0, 4, 4])
        let before = words(item)
        item.translate(dx: 0, dy: 0)
        #expect(words(item) == before)
        item.translate(dx: 0, dy: 2)
        #expect(item.rect.x.bitPattern == Float(-0.0).bitPattern)
        #expect(item.clip.x.bitPattern == Float(-0.0).bitPattern)
        #expect(item.rect.y == 5)
        func signature(_ value: Float) -> Int {
            item.rect.x = value
            return hash(item, at: .zero)
        }
        #expect(signature(.nan) == signature(0))
        #expect(signature(.infinity) == signature(.greatestFiniteMagnitude))
        #expect(signature(-.infinity) == signature(-.greatestFiniteMagnitude))
        #expect(signature(.infinity) != signature(-.infinity))
    }

    @Test func opacityChangesOnlyDeclaredChannels() {
        for kind in RenderPrimitiveKind.allCases {
            let fill: Bool, border: Bool, uv: Bool, paramsW: Bool
            switch kind {
            case .rect: (fill, border, uv, paramsW) = (true, true, false, true)
            case .gradient: (fill, border, uv, paramsW) = (true, true, true, true)
            case .dashed, .radial: (fill, border, uv, paramsW) = (true, true, false, false)
            case .layerEnd, .effect: (fill, border, uv, paramsW) = (false, false, false, false)
            case .shadow, .glyph, .inset, .segment, .triangle, .image, .layer, .backdropBlur:
                (fill, border, uv, paramsW) = (true, false, false, false)
            }
            #expect(kind.opacityFields == InstanceOpacityFields(fill: fill, border: border, uv: uv, paramsW: paramsW))
            let item = RenderInstance(
                rect: [10, 20, 30, 40], radii: [4, 5, 6, 7], fill: [0.2, 0.4, 0.6, 0.8],
                border: [4172, 128, 64, 48], params: [2, kind.floatValue, 5, 3], uv: [16, 24, 32, 40]
            )
            var expected = item
            if fill { expected.fill *= 0.5 }
            if border { expected.border *= 0.5 }
            if uv { expected.uv *= 0.5 }
            if paramsW { expected.params.w *= 0.5 }
            var scaled = item
            scaled.scaleOpacity(0.5)
            #expect(words(scaled) == words(expected))
            let begin = RenderInstance.beginLayer(bounds: item.rect, clip: NO_CLIP, spec: .init(opacity: 0.5))
            var commands = [begin, item], marks: [UInt32] = [], surfaces: [SurfaceDraw] = []
            foldEndLayer(instances: &commands, surfaces: &surfaces, marks: &marks, start: 0, surfaceStart: 0)
            if kind == .effect || kind == .backdropBlur {
                #expect(commands == [begin, item, .endLayer()])
            } else {
                #expect(commands == [expected])
            }
        }
    }

    @Test func loneSurfaceAdoptsItsLayersClipAndOpacity() {
        let crop = Vec(4, 6, 156, 84)
        var instances: [RenderInstance] = [.beginLayer(bounds: [0, 0, 160, 90], clip: crop, spec: .init(opacity: 0.5))]
        let surface = SurfaceDraw(surface: NativeSurface(), beforeInstance: 1,
                                  rect: [10, 12, 140, 70], radii: .init(repeating: 8), opacity: 0.8)
        var surfaces = [surface], marks: [UInt32] = [17]
        foldEndLayer(instances: &instances, surfaces: &surfaces, marks: &marks, start: 0, surfaceStart: 0)
        #expect(instances.isEmpty && marks.isEmpty)
        #expect(surfaces.count == 1)
        #expect(surfaces[0].rect == surface.rect && surfaces[0].radii == surface.radii)
        #expect(surfaces[0].clip == crop && surfaces[0].opacity == 0.4)
        #expect(surfaces[0].beforeInstance == 0)
    }
}
