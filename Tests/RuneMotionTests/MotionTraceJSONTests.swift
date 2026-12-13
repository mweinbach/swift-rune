import Foundation
import Testing
@testable import RuneMotion

@Suite("Motion trace delta streams")
struct MotionTraceJSONTests {
    @Test func eventsAndDeltasEscapeWithoutSplittingUnicode() throws {
        let quoted = "\"\\\t\n\r\u{01}🧑🏽‍💻e\u{301}"
        let trace = MotionTrace.inMemory(header: .init(launch: quoted, width: 2, height: 3, hz: 60, scale: 1))
        trace.channel(quoted, kind: .phase, value: 0.25)
        trace.channel("x", kind: .level, value: 0.5)
        trace.event("")
        trace.event(quoted)
        trace.event(42)
        var scene = Scene()
        let node = NodeId(23)
        scene.insert(node, NodeSpec(.fromXYWH(10,20,30,40)), .initial)
        let frame = scene.frameAt(0)
        trace.name(node, quoted)
        trace.frame(at: 0, presented: frame.changed,
            events: [.completed(token: 44, node: node, prop: Props.PRESENCE_OPACITY.id, finished: false)])
        trace.frame(at: 0.1, presented: frame.changed)
        trace.removeChannel(quoted)
        trace.removeChannel("x")
        trace.frame(at: 0.2, presented: [], gone: [NodeId(1_000), node])
        let lines = try trace.contents().split(separator: "\n").map { line -> [String: Any] in
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
            return try #require(object as? [String: Any])
        }
        try #require(lines.count == 4)
        #expect(lines[0]["launch"] as? String == quoted)
        #expect(lines[1]["ev"] as? [String] == ["completed #44 (replaced)", "", quoted, "42"])
        let metadata = try #require(lines[1]["m"] as? [[String: Any]])
        #expect(metadata.first?["nm"] as? String == quoted)
        let channels = try #require(lines[1]["cm"] as? [[String: Any]])
        #expect(channels.first?["name"] as? String == quoted)
        #expect(lines[1]["c"] as? [[Double]] == [[1,0.25],[2,0.5]])
        for key in ["ev","e","m","cm","c","cg","g"] { #expect(lines[2][key] == nil) }
        #expect(lines[3]["cg"] as? [Int] == [1,2])
        #expect(lines[3]["g"] as? [Int] == [1])
        #expect(TraceIntent.forProp(Props.PRESENCE_OPACITY.id) == TraceIntent.transition | TraceIntent.opacity)
    }
}
