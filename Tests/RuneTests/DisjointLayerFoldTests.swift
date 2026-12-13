import Testing
@testable import Rune

@Suite("Small, disjoint layer folding")
struct DisjointLayerFoldTests {
    private let clip = SIMD4<Float>(0, 0, 400, 40)

    private func leaf(_ x: Float, kind: Float = KIND_RECT) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, 10, 16, 16), fill: SIMD4(1, 0, 0, 1),
                       params: SIMD4(0, kind, 0, 1), clip: NO_CLIP)
    }

    private func close(_ scope: RenderInstance, _ children: [RenderInstance]) -> [RenderInstance] {
        var items = [leaf(-50), scope] + children
        var marks = (0..<items.count).map { UInt32($0) }
        var surfaces: [SurfaceDraw] = []
        foldEndLayer(instances: &items, surfaces: &surfaces, marks: &marks, start: 1, surfaceStart: 0)
        #expect(items.first == leaf(-50))
        #expect(marks.count == items.count)
        if items.count == children.count + 1 {
            #expect(marks == [0] + (2..<(2 + children.count)).map { UInt32($0) })
        } else {
            #expect(marks == (0..<(2 + children.count)).map { UInt32($0) } + [1])
            #expect(Array(items.dropFirst().dropLast()) == [scope] + children)
            #expect(items.last?.params.y == KIND_LAYER_END)
        }
        return Array(items.dropFirst())
    }

    @Test func eightMixedLeavesInheritFadeAndKeepMarks() {
        var scope = RenderInstance.beginLayer(bounds: clip, clip: clip)
        scope.fade = packFade(width: SIMD4(12, 0, 12, 0), origin: clip, clip: clip)
        var children = [leaf(10), leaf(34, kind: KIND_GLYPH), leaf(54, kind: KIND_IMAGE),
                        leaf(88, kind: KIND_SHADOW), leaf(120, kind: KIND_TRIANGLE),
                        leaf(150), leaf(180), leaf(210)]
        children[0].radii = SIMD4(repeating: 8)
        children[1].rect.z = 12
        children[3].params.z = 2
        let actual = close(scope, children)
        for i in children.indices {
            children[i].clip = clip
            children[i].fade = scope.fade
        }
        #expect(actual == children)
    }

    @Test func intersectExactHardClipsAndRejectSharedFractionalRamps() {
        var scope = RenderInstance.beginLayer(bounds: clip, clip: SIMD4(10, 0, 200, 40))
        var a = leaf(12), b = leaf(60)
        a.clip = SIMD4(0, 4, 120, 36)
        let result = close(scope, [a, b])
        a.clip.x = 10
        b.clip = scope.clip
        #expect(result == [a, b])
        scope.clip.x = 10.5
        a.clip.x = 10.3
        #expect(close(scope, [a, leaf(60)]).count == 4)
        scope.fade = packFade(width: SIMD4(8, 0, 8, 0), origin: clip, clip: clip)
        #expect(close(scope, [a, leaf(60)]).count == 4)
    }

    @Test func overlapLCDAndSpecialScopesStayIsolated() {
        let scope = RenderInstance.beginLayer(bounds: clip, clip: clip)
        var faded = scope, rounded = scope, isolated = scope
        faded.fill.w = 0.65
        rounded.fade.w = 1
        isolated.params.x = 256
        for layer in [faded, rounded, isolated] {
            #expect(close(layer, [leaf(10), leaf(60)]).count == 4)
        }
        var lcd = leaf(10, kind: KIND_GLYPH), outline = lcd, rotated = lcd
        lcd.radii.x = 1
        outline.radii.w = 1
        outline.border.w = 2
        rotated.params.x = 0.2
        var shadow = leaf(35, kind: KIND_SHADOW), childFade = leaf(10)
        shadow.params.z = 4
        childFade.fade.x = 12
        for item in [lcd, outline, rotated, shadow, childFade, leaf(43)] {
            #expect(close(scope, [item, leaf(60)]).count == 4)
        }
        for kind in [KIND_EFFECT, KIND_LAYER, KIND_LAYER_END, KIND_BACKDROP_BLUR] {
            #expect(close(scope, [leaf(10), leaf(60, kind: kind)]).count == 4)
        }
        #expect(close(scope, (0..<9).map { leaf(Float($0 * 40)) }).count == 11)
    }
}
