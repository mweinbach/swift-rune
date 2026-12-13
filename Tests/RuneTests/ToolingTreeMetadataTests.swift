// crates/rune/src/tooling/trace_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Tooling element metadata")
struct ToolingTreeMetadataTests {
    private typealias Object = [String: Any]

    private func find(_ key: String, in tree: Object) throws -> Object {
        let elements = try #require(tree["elements"] as? [Object])
        return try #require(elements.first { $0["key"] as? String == key })
    }

    private func semantic(_ key: String, _ tree: Object?) -> Object? {
        guard let tree else { return nil }
        if tree["key"] as? String == key { return tree }
        for child in tree["children"] as? [Object] ?? [] {
            if let object = semantic(key, child) { return object }
        }
        return nil
    }

    @Test func busyFollowsTheSemanticStateAndClearsOnTheNextCommit() throws {
        let runtime = Runtime<Bool>(state: true, viewport: Vec2(240, 120), pixelScale: 1) { busy, _ in
            col().key("root").size(240, 120)
                .child(el().key("plain").role(.list).label("Plain").size(40, 20).child(text("a")))
                .child(el().key("not-busy").role(.list).label("Idle").busy(false).size(40, 20).child(text("b")))
                .child(el().key("busy-list").role(.list).label("Items").busy(busy).size(40, 20).child(text("c")))
        }
        _ = runtime.frame(at: 0)
        let tree = runtime.enrichedTreeJSON()
        for key in ["plain", "not-busy"] {
            #expect(try find(key, in: tree)["busy"] == nil)
            let node = try #require(semantic(key, tree["accessibility"] as? Object))
            #expect(node["states"] == nil)
        }
        #expect(runtime.element(byKey: "busy-list")?.busy == true)
        #expect(try find("busy-list", in: tree)["busy"] as? Bool == true)
        let busy = try #require(semantic("busy-list", tree["accessibility"] as? Object))
        #expect(busy["states"] as? [String] == ["busy"])
        runtime.update(at: 0) { state, _ in state = false }
        _ = runtime.frame(at: 1 / 60.0)
        let next = runtime.enrichedTreeJSON()
        #expect(try find("busy-list", in: next)["busy"] == nil)
        let cleared = try #require(semantic("busy-list", next["accessibility"] as? Object))
        #expect(cleared["states"] == nil)
    }

    @Test func dragCapabilityLoopPhaseAndViewClockMatchTheDisplayedTree() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(240, 120), pixelScale: 1) { _, cx in
            cx.timeScale(0.25)
            var item = DragItem()
            item.files = [URL(fileURLWithPath: "/tmp/example")]
            return col().size(240, 120)
                .child(el().key("drag").size(60, 40).dragOut(item))
                .child(el().key("blink").size(40, 30).bg(.white)
                    .looping(.opacity(period: 1, low: 0.2, high: 0.8)))
        }
        _ = runtime.frame(at: 0)
        _ = runtime.frame(at: 0.25)
        let data = try runtime.enrichedTreeJSONData(pretty: false)
        let result = try JSONSerialization.jsonObject(with: data)
        let tree = try #require(result as? Object)
        let drag = try find("drag", in: tree)
        let blink = try find("blink", in: tree)
        #expect(tree["time_scale"] as? Double == 0.25)
        #expect(drag["dragOut"] as? Bool == true)
        #expect(drag["loopPhase"] is NSNull)
        #expect(blink["dragOut"] == nil)
        let phase = try #require(runtime.element(byKey: "blink")?.loopPhase)
        #expect(blink["loopPhase"] as? Double == phase)
    }
}
