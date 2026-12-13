#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Bounded inspection transport")
struct InspectionTransportTests {
    private func request(_ id: Int?, method: InspectionMethod = .hello) -> InspectionRequest {
        .init(id: id.map { .signed(Int64($0)) }, window: nil, method: method, awaitFrame: false, timeout: 1)
    }

    private func errorCode(_ bytes: Data) throws -> Int {
        let message = try #require(JSONSerialization.jsonObject(with: bytes) as? InspectionObject)
        let code = (message["error"] as? InspectionObject)?["code"] as? Int
        return try #require(code)
    }

    @Test func limitsCountOutstandingRepliesAfterDequeue() throws {
        let inbox = InspectionMailbox(wake: Waker())
        let clients = try (0..<RuneInspectionProtocol.maxClients).map { _ in try #require(inbox.connected()) }
        #expect(inbox.connected() == nil)
        let first = try #require(clients.first)
        _ = inbox.submit(request(nil, method: .wait(.init(frame: 120))), from: first)
        #expect(!inbox.hasPending)
        for client in clients {
            for _ in 0..<RuneInspectionProtocol.maxInflightPerClient {
                #expect(inbox.submit(request(nil), from: client) == nil)
            }
        }
        #expect(inbox.inflightCount == RuneInspectionProtocol.maxInflightGlobal)
        let held = inbox.take()
        #expect(held.count == RuneInspectionProtocol.maxInflightGlobal)
        let overloaded = try #require(inbox.submit(request(17), from: first))
        #expect(try errorCode(overloaded.wait()) == InspectionErrorCode.overloaded.rawValue)
        held[0].reply.success([String: String]())
        held[0].reply.failure(.shutdown, "duplicate")
        let accepted = try #require(inbox.submit(request(18), from: first))
        #expect(inbox.inflightCount == RuneInspectionProtocol.maxInflightGlobal)
        inbox.shutdown()
        #expect(try errorCode(accepted.wait()) == InspectionErrorCode.shutdown.rawValue)
        #expect(inbox.stopped && inbox.inflightCount == 0)
    }

    @Test func successfulAndAbandonedRequestsReleaseCredit() throws {
        let inbox = InspectionMailbox(wake: Waker())
        let client = try #require(inbox.connected())
        let response = try #require(inbox.submit(request(7), from: client))
        do {
            let reply = try #require(inbox.take().first?.reply)
            reply.success(["frame": 7])
            reply.failure(.window, "too late")
        }
        let success = try #require(JSONSerialization.jsonObject(with: response.wait()) as? InspectionObject)
        #expect(success["id"] as? Int == 7 && success["error"] == nil)
        #expect(inbox.inflightCount == 0)
        let abandoned = try #require(inbox.submit(request(8), from: client))
        _ = inbox.take()
        #expect(try errorCode(abandoned.wait()) == InspectionErrorCode.shutdown.rawValue)
        #expect(inbox.inflightCount == 0)
        inbox.disconnected(client)
        #expect(inbox.takeIdleDisconnect())
        #expect(!inbox.takeIdleDisconnect())
    }

    @Test func splitLinesCRLFAndFinalEOF() throws {
        let wake = Waker()
        let inbox = InspectionMailbox(wake: wake)
        let client = try #require(inbox.connected())
        wake.setCallback { [weak inbox] in
            guard let inbox else { return }
            for incoming in inbox.take() { incoming.reply.success(["hello": true]) }
        }
        let make = { (id: Int) in Data("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"hello\"}".utf8) }
        var chunks = [
            Data("\n \t\r\n".utf8) + make(1).prefix(15),
            make(1).dropFirst(15) + Data("\r".utf8), Data([10, 255, 10]) + make(2),
        ]
        var lines: [Data] = []
        InspectionConnection.serve(mailbox: inbox, client: client, read: { bytes in
            guard !chunks.isEmpty else { return 0 }
            let data = chunks.removeFirst()
            bytes.copyBytes(from: data)
            return data.count
        }, write: { lines.append($0) })
        try #require(lines.count == 3)
        #expect(lines.allSatisfy { $0.last == 10 })
        #expect(try errorCode(lines[1]) == InspectionErrorCode.parse.rawValue)
        for index in [0, 2] {
            let reply = try #require(JSONSerialization.jsonObject(with: lines[index]) as? InspectionObject)
            #expect(reply["id"] as? Int == (index == 0 ? 1 : 2))
        }
    }

    @Test func oversizedLineEndsClientAndNoInputIsQueued() throws {
        let inbox = InspectionMailbox(wake: Waker())
        let client = try #require(inbox.connected())
        var bytes = 0
        var output: [Data] = []
        InspectionConnection.serve(mailbox: inbox, client: client, read: { data in
            if bytes > 2 * RuneInspectionProtocol.maxRequestBytes { return 0 }
            data.initializeMemory(as: UInt8.self, repeating: 120)
            bytes += data.count
            return data.count
        }, write: { output.append($0) })
        #expect(!inbox.hasPending && inbox.takeIdleDisconnect())
        let first = try #require(output.first)
        #expect(try errorCode(first) == InspectionErrorCode.invalidRequest.rawValue)
        #expect(bytes <= RuneInspectionProtocol.maxRequestBytes + 16_384)
    }

    @Test func localWindowsPipeRulesUseUTF16Units() {
        #expect(RuneInspectionProtocol.localPipeName("//./PIPE/app/debug") == #"\\.\pipe\app\debug"#)
        let long = "//./pipe/" + String(repeating: "🌙", count: 124)
        for name in ["", "//server/pipe/foo", "//./pipe/a//b", "//./pipe/.", "//./pipe/x\nx", long] {
            #expect(RuneInspectionProtocol.localPipeName(name) == nil)
        }
    }

    #if os(macOS) || os(Linux)
    @Test func socketNeverReplacesNonSocket() throws {
        let regular = FileManager.default.temporaryDirectory.appendingPathComponent("protected-\(UUID().uuidString)")
        let data = Data("keep".utf8)
        try data.write(to: regular)
        defer { try? FileManager.default.removeItem(at: regular) }
        #expect(throws: InspectionFailure.self) { try InspectionServer(path: regular.path, wake: Waker()) }
        #expect(try Data(contentsOf: regular) == data)
    }
    #endif
}
#endif
