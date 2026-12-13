// native_view/{occlusion_tests,web/plan_tests}.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Native view occlusion and browser placement")
struct NativeViewOcclusionTests {
    typealias Rect = SIMD4<Double>

    private func surface(_ x: Float, _ y: Float, _ width: Float, _ height: Float, radius: Float = 0) -> Occluder {
        Occluder(box: .fromXYWH(x, y, width, height), radii: Array(repeating: radius, count: 4),
                 alpha: 1, color: .white)
    }

    @Test func clipTrimsJustTheIntersectedCornersAndNormalizesAdjacentRadii() throws {
        let frame = Rect(10, 20, 100, 80)
        let mask = NativeViewMask(frame: frame, occluders: [
            surface(10, 60, 90, 40, radius: -32),
            surface(0, 0, 5, 5),
            surface(.infinity, 0, 2, 2)
        ], scale: 2)
        #expect(mask.plan == .evenOdd)
        #expect(mask.cutouts.count == 1)
        let cut = try #require(mask.cutouts.first)
        #expect(cut.rect == Rect(0, 10, 40, 20))
        #expect(cut.radii == Rect(0, 10, 10, 0))
        #expect(mask.occludes(x: 0, y: 11))
        #expect(!mask.occludes(x: 39, y: 11))
        #expect(mask.occludes(x: 39, y: 20))
    }

    @Test func overlappingHolesNeverRestoreHitsAndFullyCoveredSlotsCannotActivate() throws {
        let frame = Rect(0, 0, 100, 80)
        let first = surface(10, 20, 60, 40, radius: 8)
        let single = NativeViewMask(frame: frame, occluders: [first])
        #expect(single.cssPath(width: 100, height: 80) ==
            "path(evenodd, 'M0 0H100V80H0Z M18 20H62A8 8 0 0 1 70 28V52A8 8 0 0 1 62 60H18A8 8 0 0 1 10 52V28A8 8 0 0 1 18 20Z')")
        let mask = NativeViewMask(frame: frame, occluders: [first, surface(30, 20, 60, 20, radius: 7)])
        #expect(mask.cssPath(width: 100, height: 80)?.hasPrefix("path(nonzero, '") == true)
        #expect(mask.occludes(x: 11, y: 21))
        #expect(mask.occludes(x: 50, y: 30))
        #expect(!mask.occludes(x: 95, y: 30))
        let slot = NativeView()
        let covered = NativeViewDraw(id: NodeId(1), view: slot, rect: [0, 0, 100, 80],
                                     occluders: [surface(-5, -5, 120, 100)])
        #expect(!NativeViewAppliedState(covered, scale: 1).hitEnabled)
        let item = try #require(WebNativeViewPlan.build([covered], scale: 1).first)
        #expect(item.fullyOccluded && item.clipPath == "inset(50%)")
    }

    @Test func subtractionCapsFragmentationWithoutRevealingHoles() {
        let holes = (1...38).flatMap { i -> [NativeViewCutout] in
            let n = Double(i * 4)
            return [.init(rect: Rect(n, 0, 1, 160)), .init(rect: Rect(0, n, 160, 1))]
        }
        let parts = NativeViewMask.subtract(Rect(0, 0, 160, 160), holes)
        #expect(parts.count <= 1024)
        let overlap = parts.contains { p in
            holes.contains { hole in
                let q = hole.rect
                return p.x < q.x + q.z && p.x + p.z > q.x && p.y < q.y + q.w && p.y + p.w > q.y
            }
        }
        #expect(!overlap)
    }

    @Test func lastSlotWinsDocumentScrollLeavesCutoutsLocalAndIdsRemainExact() throws {
        let first = NativeView(), second = NativeView()
        var earlier = NativeViewDraw(id: NodeId(1), view: first, rect: [0, 0, 300, 160])
        let other = NativeViewDraw(id: NodeId(2), view: second, rect: [0, 0, 80, 40])
        earlier.occluders = [surface(40, 50, 50, 30, radius: 4)]
        var last = earlier
        last.clip = [20, 30, 200, 100]
        last.radius = 150
        last.inert = true
        last.opacity = 0.8126
        let draws = [earlier, other, last]
        let plans = WebNativeViewPlan.build(draws, scale: 2, documentOffset: 60.123)
        #expect(plans.map(\.id) == [second.id, first.id])
        #expect(plans.map(\.zIndex) == [1, 2])
        let slot = try #require(plans.last)
        #expect(slot.clipFrame == Rect(10, 75.12, 100, 50))
        #expect(slot.innerFrame == Rect(-10, -15, 150, 80))
        #expect(slot.radius == 40 && slot.opacity == 0.813)
        #expect(slot.clipPath == WebNativeViewPlan.build(draws, scale: 2).last?.clipPath)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plans)) as? [[String: Any]])
        #expect(json[1]["id"] as? String == String(first.id.rawValue))
        #expect(json[1]["in"] as? Bool == true)
        #expect(json[1]["c"] as? [Double] == [10, 75.12, 100, 50])
        #expect(json[0]["r"] == nil && json[0]["o"] == nil && json[0]["cp"] == nil)
    }

    @Test(arguments: [true, false])
    func laterSiblingOcclusionChangesThePlacementStamp(_ gpu: Bool) throws {
        let slot = NativeView()
        let runtime = Runtime<Bool>(state: true, viewport: Vec2(220, 140), pixelScale: 2) { shown, _ in
            var root: El<Bool> = col().sizeFull()
                .child(el().absolute(x: 20, y: 10).size(140, 80).bg(.white))
                .child(el().key("native").absolute(x: 20, y: 10).size(140, 80).nativeView(slot))
            if shown {
                root = root.child(el().key("overlay").absolute(x: 60, y: 30).size(40, 20)
                    .rounded(6).bg(.white).instantChanges())
            }
            return root
        }
        func frame(_ time: Double) throws -> NativeViewDraw {
            if gpu { _ = runtime.renderFrame(at: time) } else { _ = runtime.frame(at: time) }
            return try #require(runtime.nativeViews().first)
        }
        let opened = try frame(0)
        #expect(opened.occluders.count == 1)
        #expect(opened.occluders.first?.rect == [120, 60, 80, 40])
        #expect(opened.occluders.first?.radii == [12, 12, 12, 12])
        runtime.update(at: 1) { shown, _ in shown = false }
        let closed = try frame(2)
        #expect(closed.occluders.isEmpty)
        #expect(closed.stamp() != opened.stamp())
    }
}
