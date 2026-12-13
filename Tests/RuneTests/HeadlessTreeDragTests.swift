// crates/rune/src/tooling/tree_at_drag_tests.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Tree snapshots during keyed drags", .serialized)
struct HeadlessTreeDragTests {
    @Test func dragMeasuresTheTargetOnceUntilRelease() throws {
        struct State {
            var shift: Float = 0
            var points: [(DragPhase, Vec2)] = []
        }
        let rt = Runtime<State>(state: State(), viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            let source: El<State> = el().key("src").absolute(x: 10, y: 20).size(20, 20).bg(.white)
                .onDrag { (state: inout State, drag: Drag, _: inout Tx) in
                    state.points.append((drag.phase, drag.delta))
                    if drag.phase == .move { state.shift = 90 }
                }
            let target: El<State> = el().key("dst").absolute(x: 100 + state.shift, y: 60)
                .size(40, 40).bg(.white).instantChanges()
            return el().sizeFull().children([source, target])
        }
        _ = rt.frame(at: 0)
        #expect(try rt.findShown("src") == Vec2(20, 30))
        #expect(try rt.findShown("dst") == Vec2(120, 80))
        let json = #"[{"t":0,"type":"drag","key":"src","to":"dst","dur":0.05}]"#
        let steps = try HeadlessRunner.parseScript(jsonData: Data(json.utf8))
        var pointer = ScriptPointer(resizeFrom: Vec2(300, 200))
        for (index, step) in steps.enumerated() {
            let point = try pointer.point(in: rt, step)
            pointer.input(in: rt, step, at: point, scale: 1, scriptTime: step.t)
            _ = rt.frame(at: Double(index + 1) / 120)
        }
        #expect(try rt.findShown("dst") == Vec2(210, 80))
        let last = try #require(rt.state.points.last)
        #expect(last.0 == .up)
        #expect(last.1 == Vec2(100, 50))
        #expect(pointer.dragTarget == nil)
        let newDown = ScriptStep(t: 0.1, position: .key("src"), action: .down(.primary, .none))
        let move = ScriptStep(t: 0.15, position: .toward("dst", 1), action: .move)
        _ = try pointer.point(in: rt, newDown)
        #expect(try pointer.point(in: rt, move) == Vec2(210, 80))
    }

    private final class Stage: @unchecked Sendable {
        private let lock = NSLock()
        private var stage = "idle"

        var current: String {
            get { lock.withLock { stage } }
            set { lock.withLock { stage = newValue } }
        }
    }

    @Test func treeAtSecondAndMarkIncludesTheLatestHostAndViewState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rune-tree-drag-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = Stage()
        let app = App<String>("Tree drag", size: Vec2(240, 160), init: { "idle" }) { label, _ in
            let card: El<String> = el().key("card").absolute(x: 20, y: 30).size(40, 40).bg(.white)
                .onDrag { (state: inout String, drag: Drag, _: inout Tx) in
                    switch drag.phase {
                    case .down: state = "down"
                    case .move: state = "dragging"
                    case .up:
                        let hit = abs(drag.delta.x - 130) < 1 && abs(drag.delta.y - 50) < 1
                        state = hit ? "dropped-on-target" : "missed"
                    }
                    host.current = state
                }
            let zone: El<String> = el().key("drop-zone").absolute(x: 140, y: 80).size(60, 40).bg(.white)
            return col().sizeFull().bg(.black).children([card, zone, text(label).key("status")])
        }
        let script = root.appendingPathComponent("script.json")
        let tree = root.appendingPathComponent("tree.json")
        let json = #"""
        [
          {"t":0.1,"type":"drag","key":"card","to":"drop-zone","dur":0.2},
          {"t":0.5,"type":"mark","name":"after"}
        ]
        """#
        try Data(json.utf8).write(to: script)
        let args = try ToolingArgs.parseChecked([
            "--script", script.path, "--tree", tree.path, "--tree-at", "0,0.2,mark:after", "--at", "0.6"
        ])
        let out = try withScopedTreeHook({ tree in
            tree["hostStage"] = host.current
        }) {
            try HeadlessRunner.run(app, args: args)
        }
        #expect(out.treeAtPaths.count == 3)
        for (name, time, stage) in [
            ("tree.0.json", 0.0, "idle"), ("tree.1.json", 0.2, "dragging"),
            ("tree.2.json", 0.5, "dropped-on-target"), ("tree.json", 0.6, "dropped-on-target")
        ] {
            let data = try Data(contentsOf: root.appendingPathComponent(name))
            let snapshot = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let elements = try #require(snapshot["elements"] as? [[String: Any]])
            let status = try #require(elements.first { $0["key"] as? String == "status" })
            let t = try #require(snapshot["t"] as? Double)
            #expect(abs(t - time) < (time == 0 ? 0.001 : 0.02))
            #expect(status["text"] as? String == stage)
            #expect(snapshot["hostStage"] as? String == stage)
        }
    }
}
