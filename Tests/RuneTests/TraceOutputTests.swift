// crates/rune/src/tooling/trace_tests.rs
#if !os(WASI) && canImport(Dispatch)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Streaming trace output", .serialized)
struct TraceOutputTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
    }

    @Test func producerNeverWaitsForAStalledFileEvenWhenManyFramesAccumulate() throws {
        final class Gate: @unchecked Sendable {
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var parts = [Data]()
            func write(_ bytes: Data) {
                if lock.withLock({ parts.isEmpty }) {
                    started.signal()
                    release.wait()
                }
                lock.withLock { parts.append(bytes) }
            }
            var snapshot: [Data] { lock.withLock { parts } }
        }
        let gate = Gate()
        let output = TraceOutput(write: { gate.write($0) })
        let lines = (0..<128).map { #"{"n":\#($0)}"# }
        DispatchQueue.global().async {
            for line in lines { output.write([line]) }
            gate.done.signal()
        }
        let stalled = gate.started.wait(timeout: .now() + 10)
        let done = gate.done.wait(timeout: .now() + 10)
        let count = gate.snapshot.count
        gate.release.signal()
        try output.flush()
        #expect(stalled == .success)
        #expect(done == .success)
        #expect(count == 0)
        #expect(gate.snapshot == lines.map { Data(($0 + "\n").utf8) })
    }

    @Test func flushAndDropEachDeliverThroughTheLastAcceptedFragment() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let output = try TraceOutput(path: url.path)
            output.writeFragment(Data("fi".utf8))
            output.writeFragment(Data("rst\n".utf8))
            try output.flush()
            #expect(try String(contentsOf: url, encoding: .utf8) == "first\n")
            output.write(["second"])
            output.writeFragment(Data("an unfinished line".utf8))
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "first\nsecond\nan unfinished line")
    }

    @Test func asynchronousWriteFailuresReachFlushAndFinish() {
        struct Failure: Error {}
        let output = TraceOutput(write: { _ in throw Failure() })
        output.write(["frame"])
        #expect(throws: Failure.self) { try output.flush() }
        #expect(throws: Failure.self) { try output.finish() }
    }

    @Test func liveHeadlessTraceKeepsItsCropAndFlushesWhileOpen() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().key("box").size(20, 20)
        }
        let args = ToolingArgs.parse(["--trace", url.path])
        let outputs = try HeadlessOutputs(args: args, viewport: runtime.viewport, sink: nil)
        let trace = try #require(outputs.trace)
        trace.crop(.init(x: 10, y: 18, width: 24, height: 26), scale: 2)
        for i in 0..<40 {
            _ = runtime.frame(at: Double(i) / 60)
            trace.recordFrame(runtime: runtime, tMs: Double(i) * 1_000 / 60, cpuMs: 0)
        }
        try trace.settlePresents()
        let contents = try String(contentsOf: url, encoding: .utf8)
        let lines = contents.split(separator: "\n")
        #expect(lines.count == 41)
        #expect(contents.hasSuffix("\n"))
        let header = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        #expect(header?["cropPx"] as? [Int] == [10, 18, 24, 26])
        #expect(header?["cropOriginPt"] as? [Int] == [5, 9])
        trace.recordFrame(runtime: runtime, tMs: 800, cpuMs: 0)
        try outputs.finish()
        #expect(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count == 42)
    }

    @Test func retiredPathsAndHandoverEndpointsStayBoundedAndNeverReuseIDs() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { n, _ in
            var root: El<Int> = col().key("root").size(100, 100)
                .child(el().key("pinned").size(20, 20))
                .child(el().key("row-\(n)").size(20, 20))
            if (n / 20).isMultiple(of: 2) { root = root.child(el().key("toggle").size(20, 20)) }
            return root
        }
        let writer = ToolingTraceWriter(path: "", viewport: runtime.viewport, fps: 60, scale: 1, traceAll: false)
        var rows: [String] = []
        writer.streamLines { rows += $0 }
        var counts: [Int] = []
        for n in 0...256 {
            let time = Double(n) / 60 + (n == 256 ? 2 : 0)
            if n < 256 { runtime.update(at: time) { state, _ in state = n } }
            _ = runtime.frame(at: time)
            writer.recordFrame(runtime: runtime, tMs: time * 1_000, cpuMs: 0)
            let entry = writer.trackedCounts
            #expect(entry.states == entry.paths)
            #expect(entry.descriptions == entry.states)
            #expect(entry.nodes <= entry.states)
            counts.append(entry.states)
        }
        try writer.finish()
        #expect(rows.count == 258)
        #expect(counts.last == 4)
        #expect(counts.allSatisfy { $0 < 32 })
        var live = Set<Int>(), retired = Set<Int>(), described = Set<Int>(), toggles = Set<Int>()
        for (i, raw) in rows.dropFirst().enumerated() {
            let frame = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            for meta in frame?["m"] as? [[String: Any]] ?? [] {
                let id = try #require(meta["id"] as? Int)
                #expect(!retired.contains(id))
                if let parent = meta["pv"] as? Int { #expect(!retired.contains(parent)) }
                if (meta["nm"] as? String)?.hasSuffix("toggle") == true { toggles.insert(id) }
                described.insert(id)
            }
            for row in frame?["e"] as? [[NSNumber]] ?? [] {
                let id = row[0].intValue
                #expect(!retired.contains(id))
                #expect(described.contains(id))
                live.insert(id)
            }
            for id in frame?["g"] as? [Int] ?? [] {
                #expect(live.remove(id) != nil)
                #expect(retired.insert(id).inserted)
            }
            #expect(live.count == counts[i])
        }
        #expect(toggles.count == 7)
        #expect(retired.count == 255 + toggles.count - 1)
        #expect(live.count == 4)
    }
}
#endif
