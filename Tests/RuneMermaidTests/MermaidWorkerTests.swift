import Rune
@testable import RuneMermaid
import Testing

struct MermaidWorkerTests {
    private typealias Wire = MermaidWorkerWire
    private typealias Bridge = MermaidWorkerBridge

    private func render(_ text: String, svg: Bool = false) -> Wire.Render {
        Wire.Render(source: text, options: [77, 68, 48, 49], font: MermaidTheme.neutral(dark: false).font,
                    svg: svg, flag: false, epoch: TextMeasure.currentFontEpoch)
    }

    private func reply(_ payload: [UInt8], id: UInt32) throws -> [UInt8] {
        var bytes = try Wire.frame(payload, id: id)
        bytes[5] = 2
        return bytes
    }

    private func missing(_ text: String, span: Range<UInt32>? = nil) throws -> [UInt8] {
        var packet = Wire.Writer(2)
        packet.append(UInt32(1))
        packet.append(UInt16(0))
        for x: Float in [14, 400, 0] { packet.append(x.bitPattern) }
        packet.append(UInt64(17))
        try packet.counted(text.utf8)
        packet.append(span == nil ? UInt16(0) : 1)
        if let span {
            packet.append(span.lowerBound)
            packet.append(span.upperBound)
            packet.append(Float(14).bitPattern)
        }
        return packet.bytes
    }

    @Test func envelopeValidatesIdentityLengthAndReservedBits() throws {
        let payload: [UInt8] = [4, 1]
        let bytes = try reply(payload, id: 0x01020304)
        #expect(bytes == [82, 87, 48, 49, 1, 2, 0, 0, 4, 3, 2, 1, 2, 0, 0, 0, 4, 1])
        #expect(try Wire.payload(bytes, expected: 0x01020304) == payload)
        #expect(throws: Wire.Failure.self) { try Wire.payload(bytes, expected: 1) }
        #expect(throws: Wire.Failure.self) { try Wire.frame([], id: 0) }
        #expect(throws: Wire.Failure.self) { try Wire.frame([UInt8](repeating: 0, count: Wire.maxInput + 1), id: 1) }
        for index in [0, 4, 5, 6, 7, 8, 12] {
            var damaged = bytes
            damaged[index] = 255
            #expect(throws: Wire.Failure.self) { try Wire.payload(damaged, expected: 0x01020304) }
        }
        #expect(throws: Wire.Failure.self) { try Wire.decode([4, 1, 2]) }
        #expect(throws: Wire.Failure.self) { try Wire.decode([2, 1, 2, 0, 0]) }
        #expect(throws: Wire.Failure.self) { try Wire.decode(missing("é", span: 0..<1)) }
        #expect(throws: Wire.Failure.self) { try Wire.decode(Array(missing("é").dropLast())) }
        var error = try reply([1], id: 9)
        error[5] = 3
        #expect(throws: Wire.WorkerFailure.rejected) { try Wire.payload(error, expected: 9) }
    }

    @Test func measurementsEchoTheOriginalByteKeyAndBoundRepeatedRounds() throws {
        let request = render("flowchart TD\nA[Hi]")
        let queries = try missing("Hi", span: 0..<2)
        let bridge = Bridge()
        var calls = 0
        let scene = try bridge.run(request) { id, packet in
            calls += 1
            if calls == 1 {
                #expect(packet[16] == 1)
                return try reply(queries, id: id)
            }
            #expect(packet[16] == 2)
            let offset = try Wire.headerSize + request.encode().count + 4
            #expect(packet.dropFirst(offset).starts(with: queries.dropFirst(5)))
            return try reply([1, 42], id: id)
        }
        #expect(scene == [42])
        #expect(calls == 2)
        #expect(throws: Wire.WorkerFailure.measureLoop) {
            try bridge.run(request) { id, _ in try reply(queries, id: id) }
        }
        let svg = try bridge.run(render("A", svg: true)) { id, packet in
            #expect(packet[16] == 3)
            return try reply([3, 60, 62], id: id)
        }
        #expect(svg == [60, 62])
    }

    @Test func oversizedSuppliesSplitAtEntryBoundaries() throws {
        let answer = [UInt8](repeating: 7, count: 150_000)
        let packets = try render("A").requests(supplying: [answer, answer])
        #expect(packets.map { $0.first } == [8, 8, 1])
        #expect(packets[0].dropFirst(13).elementsEqual(answer))
        #expect(packets.allSatisfy { $0.count <= Wire.maxInput })
        #expect(throws: Wire.Failure.self) {
            try render("A").requests(supplying: [[UInt8](repeating: 0, count: Wire.maxInput)])
        }
    }

    @Test func oneInFlightWithNewestReplacementAndNoStaleWake() throws {
        let bridge = Bridge()
        let key = Bridge.Key.fence(runtime: 1, id: .init(document: 2, index: 3, offset: 4))
        var sent: [(UInt32, [UInt8])] = []
        let post: Bridge.Post = { sent.append(($0, $1)); return true }
        for text in ["A", "B", "C"] {
            guard case .pending = try bridge.request(render(text), key: key, post: post) else {
                Issue.record("Expected one coalesced job")
                return
            }
        }
        #expect(sent.count == 1)
        let first = try #require(sent.first?.0)
        let firstReply = try reply([1, 65], id: first)
        #expect(!bridge.receive(first, bytes: firstReply, post: post))
        #expect(!bridge.receive(first, bytes: firstReply, post: post))
        #expect(sent.count == 2)
        let last = try #require(sent.last)
        #expect(last.0 != first)
        #expect(try last.1.dropFirst(Wire.headerSize).elementsEqual(render("C").encode()))
        let latest = try reply([1, 67], id: last.0)
        #expect(bridge.receive(last.0, bytes: latest, post: post))
        guard case .completed(let bytes) = try bridge.request(render("C"), key: key, post: post) else {
            Issue.record("A completed job should publish its result on the next read")
            return
        }
        #expect(bytes == [67])
        #expect(bridge.count == 0)
        for text in ["A", "B", "A"] { _ = try bridge.request(render(text), key: key, post: post) }
        let current = try #require(sent.last?.0)
        let a = try reply([1, 65], id: current)
        #expect(bridge.receive(current, bytes: a, post: post))
        #expect(sent.count == 3)
        bridge.forget(key)
        #expect(!bridge.receive(current, bytes: a, post: post))
        #expect(bridge.count == 0)
    }

    @Test func queueBoundAndTransportFailureUseSynchronousFallback() throws {
        let bridge = Bridge()
        let key = Bridge.Key.scene(runtime: 1, hash: 0)
        guard case .synchronous = try bridge.request(render("A"), key: key, post: { _, _ in false }) else {
            Issue.record("An unavailable worker must fall back")
            return
        }
        #expect(bridge.count == 0)
        for index in 1...64 {
            _ = try bridge.request(render("A"), key: .scene(runtime: 2, hash: UInt64(index)), post: { _, _ in true })
        }
        guard case .synchronous = try bridge.request(render("A"), key: key, post: { _, _ in true }) else {
            Issue.record("A saturated queue must fall back")
            return
        }
        #expect(bridge.count == 64)
        #expect(!bridge.interrupted(UInt32.max))
        #expect(bridge.interrupted(0))
        #expect(bridge.count == 0)
        #expect(!bridge.interrupted(0))
    }
}
