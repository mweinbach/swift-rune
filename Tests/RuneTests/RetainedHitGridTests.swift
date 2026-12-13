import RuneMotion
import Testing
@testable import Rune

@Suite("Presented hits and indexed paint order")
@MainActor
struct RetainedHitGridTests {
    private struct Model { var extra = false; var swapped = false }
    private static func grid(_ start: El<Model>, bar: Bool = false) -> El<Model> {
        var root = start
        for index in 0..<(SpatialHitGrid.threshold + 24) {
            let x = Float(index % 12) * 36, y = Float(index / 12) * 36 + (bar ? 48 : 0)
            root = root.child(el().key("cell-\(index)").absolute(x: x, y: y)
                .size(34, 34).onClick { _ in })
        }
        return root
    }

    /// Independent linear walk of final, clipped window geometry. Compare all
    /// candidate paths in both directions, then the primary control on top.
    private func check(_ runtime: Runtime<Model>) throws -> Set<String> {
        runtime.syncRetainedHitsForInput()
        let order = runtime.paintOrderPaths
        try #require(order.count >= SpatialHitGrid.threshold)
        var found: Set<String> = []
        for y in stride(from: 0, to: 320, by: 13) {
            for x in stride(from: 0, to: 480, by: 11) {
                let p = Vec2(Float(x), Float(y))
                func contains(_ path: String) -> Bool {
                    guard let hit = runtime.hitGeometryByPath[path] else { return false }
                    return !hit.isExiting && hit.opacity > 0.001 && hit.contains(p)
                }
                let linear = order.filter(contains)
                let indexed = runtime.paintCandidates(at: p).filter(contains)
                if indexed != linear {
                    Issue.record("Candidates at \(x),\(y): \(indexed) differ from \(linear)")
                    return found
                }
                let expected = linear.reversed().first { path in
                    guard let i = runtime.nodeByPath[path] else { return false }
                    return runtime.flatNodes[i].el.handlers.onClick != nil
                }
                let actual = runtime.hitTest(at: p, ignoreBlockers: true) { $0.el.handlers.onClick != nil }?.node
                if expected != actual?.path {
                    Issue.record("Primary path at \(x),\(y): \(String(describing: actual?.path)) differs from \(String(describing: expected))")
                    return found
                }
                if let key = actual?.el.keyId { found.insert(key) }
            }
        }
        return found
    }

    @Test(arguments: [false, true])
    func indexedAndLinearHitOrdersAgreeAcrossLayersAndAPortal(_ reference: Bool) throws {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(480, 320), pixelScale: 1) { _, _ in
            let root = Self.grid(el().key("root").sizeFull())
            let low: El<Model> = el().key("low").absolute(x: 40, y: 40).size(160, 120)
                .bg(.white).onClick { _ in }
                .child(el().key("low-a").absolute(x: 8, y: 8).size(70, 40).onClick { _ in })
                .child(el().key("low-b").absolute(x: 60, y: 30).size(80, 60).onClick { _ in })
                .retainedLayer(RetainedLayerSpec(id: 101, translation: Vec2(24, 16)))
            let pop: El<Model> = el().key("pop").absolute(x: 120, y: 100).size(120, 80)
                .bg(.white).onClick { _ in }
                .child(el().key("pop-button").absolute(x: 16, y: 16).size(88, 40).onClick { _ in })
            let middle: El<Model> = el().key("mid").absolute(x: 100, y: 90).size(140, 90)
                .onClick { _ in }.onDropText { _, _, _ in }.portal("host", pop)
            let high: El<Model> = el().key("high").absolute(x: 110, y: 80).size(150, 110)
                .bg(.white).onClick { _ in }
                .child(el().key("high-button").absolute(x: 20, y: 20).size(90, 50).onClick { _ in })
                .retainedLayer(RetainedLayerSpec(id: 102, translation: Vec2(-10, 12)))
            return root
                .child(el().key("below").absolute(x: 64, y: 56).size(90, 70).onDropText { _, _, _ in })
                .child(low).child(middle).child(high)
                .child(el().key("above").absolute(x: 105, y: 95).size(110, 70).onDropText { _, _, _ in })
                .child(el().key("host").absolute(x: 0, y: 0).sizeFull().overlayTarget("host"))
        }
        if reference { _ = rt.frame(at: 0) } else { _ = rt.renderFrame(at: 0) }
        try #require(rt.presentLayerContent(101) != nil && rt.presentLayerContent(102) != nil)
        let keys = try check(rt)
        #expect(keys.contains("low") && keys.contains("high"))
        #expect(keys.contains("pop-button") && keys.contains("pop"))
        let p = Vec2(116, 97)
        let overlapping = rt.paintCandidates(at: p).reversed().compactMap { path -> String? in
            guard let hit = rt.hitGeometryByPath[path], hit.contains(p), let i = rt.nodeByPath[path] else { return nil }
            return rt.flatNodes[i].el.keyId
        }
        let drop = try #require(overlapping.firstIndex(of: "above"))
        let retained = try #require(overlapping.firstIndex(of: "high"))
        #expect(drop < retained)
    }

    @Test func unchangedBaseCountDoesNotReuseOldTargetOrPaintOrder() throws {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(480, 320), pixelScale: 1) { model, _ in
            let root = Self.grid(el().key("root").sizeFull())
            var a: El<Model> = el().key("a").absolute(x: 40, y: 40).size(140, 100).bg(.white).onClick { _ in }
            if model.extra {
                a = a.child(el().key("extra").absolute(x: 20, y: 20).size(80, 50).onClick { _ in })
            }
            a = a.retainedLayer(RetainedLayerSpec(id: 301))
            let b: El<Model> = el().key("b").absolute(x: 60, y: 50).size(140, 100).bg(.white)
                .onClick { _ in }.retainedLayer(RetainedLayerSpec(id: 302))
            return model.swapped ? root.child(b).child(a) : root.child(a).child(b)
        }
        let point = Vec2(90, 90)
        func top() -> String? { rt.hitTest(at: point) { $0.el.handlers.onClick != nil }?.node.el.keyId }
        _ = rt.renderFrame(at: 0)
        #expect(top() == "b")
        _ = try check(rt)
        rt.update { model, _ in model.extra = true }
        _ = rt.renderFrame(at: 0.04)
        #expect(rt.presentLayerContent(301)?.targets.count == 2)
        #expect(top() == "b")
        let baseCount = rt.paintOrderCount
        _ = try check(rt)
        rt.update { model, _ in model.swapped = true }
        _ = rt.renderFrame(at: 0.08)
        #expect(rt.paintOrderCount == baseCount)
        #expect(top() == "extra")
        _ = try check(rt)
    }

    @Test func titlebarDragUsesProjectedControls() throws {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(480, 320), pixelScale: 1) { _, _ in
            let button: El<Model> = el().key("button").absolute(x: 10, y: 4).size(70, 32)
                .bg(.white).onClick { _ in }.retainedLayer(RetainedLayerSpec(id: 201, translation: Vec2(100, 0)))
            let bar: El<Model> = el().key("bar").absolute(x: 0, y: 0).size(480, 40).windowDrag().child(button)
            return Self.grid(el().key("root").sizeFull().child(bar), bar: true)
        }
        _ = rt.renderFrame(at: 0)
        try #require(rt.presentLayerContent(201) != nil)
        for y in stride(from: 0, through: 96, by: 4) {
            for x in stride(from: 0, through: 480, by: 10) {
                let button = x >= 110 && x < 180 && y >= 4 && y < 36
                let expected = y < 40 && x < 480 && !button
                let region = rt.isBareTitlebarDragRegion(at: Vec2(Float(x), Float(y)))
                if expected != region {
                    Issue.record("Incorrect drag result at \(x), \(y)")
                    return
                }
            }
        }
    }
}
