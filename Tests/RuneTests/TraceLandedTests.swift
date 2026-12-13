// crates/rune/src/runtime/motion/landed_tests.rs and tooling/trace_tests.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Trace motion intents and deliberate landings", .serialized)
struct TraceLandedTests {
    private typealias Object = [String: Any]

    private final class Recording {
        let writer: ToolingTraceWriter
        private(set) var frames: [Object] = []
        private var names: [String: Int] = [:]

        init() {
            writer = ToolingTraceWriter(path: "", viewport: Vec2(200, 200), fps: 60, scale: 1, traceAll: false)
            writer.streamLines { [weak self] lines in
                for line in lines {
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object else {
                        Issue.record("Invalid trace JSON")
                        continue
                    }
                    guard obj["type"] as? String != "header" else { continue }
                    for meta in obj["m"] as? [Object] ?? [] {
                        if let name = meta["nm"] as? String, let id = meta["id"] as? Int {
                            self?.names[name] = id
                        }
                    }
                    self?.frames.append(obj)
                }
            }
        }

        func record<State>(_ runtime: Runtime<State>, at time: Double) {
            _ = runtime.frame(at: time)
            writer.recordFrame(runtime: runtime, tMs: time * 1_000, cpuMs: 0)
        }

        func row(_ frame: Int, _ name: String, key: String = "e") throws -> [NSNumber] {
            let id = try #require(names.first { $0.key.hasSuffix(name) }?.value, "No trace ID for \(name)")
            let record = try #require(frames.indices.contains(frame) ? frames[frame] : nil)
            let rows = record[key] as? [[NSNumber]] ?? []
            return try #require(rows.first { $0.first?.intValue == id }, "No \(key) for \(name) in frame \(frame)")
        }

        func intent(_ frame: Int, _ name: String) throws -> UInt32 {
            try row(frame, name)[7].uint32Value >> 8
        }

        func goneIntent(_ frame: Int, _ name: String) throws -> UInt32 {
            try row(frame, name, key: "ai")[5].uint32Value
        }
    }

    @Test func stepAndCutAreIndependentOfLivePropertyAndOvershootBits() throws {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(200, 200), pixelScale: 1) { show, _ in
            var root: El<Bool> = col().key("root").size(200, 200)
                .child(el().key("step").size(40, 20).motionIntent(.step)
                    .child(el().key("step-child").size(20, 10)))
                .child(el().key("overshoot").size(40, 20).motionIntent(.overshoot))
                .child(el().key("plain").size(40, 20))
            if show {
                root = root.child(el().key("cut").size(40, 20)
                    .motionIntent([.cut, .overshoot]).transition(.none))
            }
            return root
        }
        rt.traceChannels = [:]
        let trace = Recording()
        trace.record(rt, at: 0)
        rt.update(at: 0) { state, tx in state = false; tx.animated() }
        trace.record(rt, at: 1.0 / 60)
        #expect(try trace.intent(0, "step") == TraceIntent.position | TraceIntent.size)
        #expect(try trace.intent(0, "step-child") == TraceLandings.geometry)
        #expect(try trace.intent(0, "cut") == TraceLandings.presence)
        #expect(try trace.intent(0, "overshoot") == 0)
        #expect(try trace.intent(0, "plain") == 0)
        #expect(try trace.goneIntent(1, "cut") == TraceIntent.transition | TraceIntent.opacity)
        #expect(trace.frames[1]["commit"] as? String == "animate")
    }

    @Test func swappedInstantRowsCarryChildrenButExcludeTheAnimatedSubtree() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 200), pixelScale: 1) { phase, _ in
            let row: El<Int> = el().key("row-a").size(100, 40).bg(.white)
                .child(el().key("label-a").size(40, 20).bg(.black))
            let b: El<Int> = el().key("row-b").size(100, 40).bg(.white)
            var list: El<Int> = col().key("list").size(200, 200).instantChanges()
            if phase == 1 { list = list.child(b) }
            list = list.child(row)
            if phase == 0 { list = list.child(b) }
            if phase == 2 { list = list.child(el().key("row-c").size(100, 40).bg(.white)) }
            return list.child(el().key("spring").animatedChanges()
                .absolute(x: 120, y: phase > 0 ? 90 : 10).size(40, 20).bg(.white))
        }
        rt.traceChannels = [:]
        let trace = Recording()
        trace.record(rt, at: 0)
        rt.update(at: 0) { state, tx in state = 1; tx.animated() }
        trace.record(rt, at: 1.0 / 60)
        trace.record(rt, at: 2.0 / 60)
        rt.update(at: 2.0 / 60) { state, tx in state = 2; tx.animated() }
        trace.record(rt, at: 3.0 / 60)
        trace.record(rt, at: 4.0 / 60)
        for name in ["row-a", "row-b", "label-a"] {
            #expect(try trace.intent(1, name) == TraceIntent.position)
            #expect(try trace.intent(2, name) == 0)
        }
        #expect(try trace.intent(1, "spring") == 0)
        let spring = try trace.row(1, "spring")[2].doubleValue
        #expect(spring > 10 && spring < 90)
        #expect(trace.frames[2]["commit"] == nil)
        #expect(try trace.intent(3, "row-c") == TraceLandings.presence)
        #expect(try trace.goneIntent(3, "row-b") == TraceLandings.presence)
        #expect(try trace.intent(4, "row-c") == 0)
        #expect(trace.frames[4]["ai"] == nil)
    }

    @Test func unseenChangesAnnotateOnlyTheFrameAndPropertiesThatLanded() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(200, 200), pixelScale: 1) { moved, _ in
            var root: El<Bool> = el().key("root").size(200, 200)
                .child(el().key("visible").absolute(x: 10, y: moved ? 80 : 20).size(40, 40).bg(.white))
                .child(el().key("off-move").absolute(x: 10, y: moved ? 500 : 400).size(40, 40).bg(.white))
                .child(el().key("off-fade").absolute(x: 80, y: 400).size(40, 40)
                    .opacity(moved ? 0.4 : 1).bg(.white))
            if moved {
                root = root.child(el().key("off-mount").absolute(x: 10, y: 600).size(40, 40).bg(.white))
            } else {
                root = root.child(el().key("off-remove").absolute(x: 10, y: 450).size(40, 40).bg(.white))
            }
            return root
        }
        rt.traceChannels = [:]
        let trace = Recording()
        trace.record(rt, at: 0)
        rt.update(at: 0) { state, tx in state = true; tx.animated() }
        trace.record(rt, at: 1.0 / 60)
        trace.record(rt, at: 2.0 / 60)
        #expect(try trace.intent(1, "off-move") == TraceIntent.position)
        #expect(try trace.intent(1, "off-fade") == TraceIntent.opacity)
        #expect(try trace.intent(1, "off-mount") == TraceLandings.presence)
        #expect(try trace.goneIntent(1, "off-remove") == TraceLandings.presence)
        #expect(try trace.intent(1, "visible") == 0)
        let visible = try trace.row(1, "visible")[2].doubleValue
        #expect(visible > 20 && visible < 80)
        for name in ["off-move", "off-fade", "off-mount", "visible"] {
            #expect(try trace.intent(2, name) == 0)
        }
        #expect(trace.frames[2]["ai"] == nil)
    }

    @Test func untracedFramesKeepNoCutsAndSettledFramesIncludeDepartures() throws {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(200, 200), pixelScale: 1) { visible, _ in
            var root: El<Bool> = el().key("root").size(200, 200)
            if visible { root = root.child(el().key("item").size(40, 20).bg(.white)) }
            return root
        }
        _ = rt.frame(at: 0)
        #expect(rt.traceLandings == nil)
        rt.traceChannels = [:]
        let trace = Recording()
        trace.record(rt, at: 0)
        rt.update(at: 0) { state, tx in state = false; tx.settle() }
        trace.record(rt, at: 1.0 / 60)
        #expect(try trace.goneIntent(1, "item") == TraceLandings.presence)
        #expect(try trace.intent(1, "root") == TraceLandings.geometry | TraceIntent.transition | TraceIntent.reveal)
        #expect(trace.frames[1]["commit"] as? String == "settle")
        rt.traceChannels = nil
        #expect(rt.traceLandings == nil)
    }

    @Test func launchRecordsCarryTheCapturedSlotTakeoffAndDestinationUntilDrained() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(200, 200), pixelScale: 1) { flying, _ in
            var root: El<Bool> = el().key("shelf").size(200, 200).child(text("go").key("source").size(40, 20))
            if flying {
                root = root.child(el().key("destination").absolute(x: 20, y: 130)
                    .size(120, 48).child(text("go")))
            }
            return root
        }
        rt.traceChannels = [:]
        let trace = Recording()
        trace.record(rt, at: 0)
        rt.update(at: 0) { state, tx in
            state = true
            tx.launch("source", to: "destination")
            tx.launch("missing", to: "elsewhere")
            tx.animated()
        }
        trace.record(rt, at: 1 / 60.0)
        let events = try #require(trace.frames[1]["launches"] as? [Object])
        #expect(events.compactMap { $0["ev"] as? String } == ["ask", "miss", "takeoff"])
        let ask = try #require(events.first { $0["ev"] as? String == "ask" })
        #expect((ask["from"] as? [Double])?.count == 4)
        #expect(events.contains { $0["reason"] as? String == "source_not_found" })
        let flight = try #require(events.first { $0["ev"] as? String == "takeoff" })
        #expect((flight["start"] as? [Double])?.count == 4)
        #expect(flight["to"] as? [Double] == [20, 130, 120, 48])
        #expect(try trace.row(1, "destination")[7].uint32Value & TraceFlags.flying != 0)
        #expect(rt.traceLandings?.launches.isEmpty == true)
    }
}
