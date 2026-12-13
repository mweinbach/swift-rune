#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Inspector protocol and guarded outputs")
struct InspectionProtocolTests {
    typealias Object = [String: Any]

    private func parse(_ name: String, _ params: Object = [:]) throws -> InspectionRequest {
        let data = InspectionWire.encode(["jsonrpc": "2.0", "id": 8, "method": name, "params": params])
        switch InspectionParseResult.parse(data) {
        case .request(let request): return request
        case .reply(let reply):
            let object = try JSONSerialization.jsonObject(with: reply) as? Object
            let error = object?["error"] as? Object
            throw InspectionFailure(error?["message"] as? String ?? "unexpected reply")
        case .ignored: throw InspectionFailure("ignored request")
        }
    }

    private func error(_ bytes: Data) throws -> Object {
        guard case .reply(let line) = InspectionParseResult.parse(bytes) else { throw InspectionFailure("expected error") }
        let response = try JSONSerialization.jsonObject(with: line) as? Object
        return try #require(response?["error"] as? Object)
    }

    @Test func envelopeAndNotificationRules() throws {
        for raw in [" \t\r\n", #"{"jsonrpc":"2.0","method":"unknown"}"#,
                    #"{"jsonrpc":"2.0","method":"tree","params":{"window":1}}"#] {
            guard case .ignored = InspectionParseResult.parse(Data(raw.utf8)) else {
                Issue.record("replied to \(raw)")
                continue
            }
        }
        for (raw, code) in [
            ("{", -32700), ("[]", -32600), ("null", -32600), ("{}", -32600),
            (#"{"jsonrpc":"2.0","id":true,"method":"hello"}"#, -32600),
            (#"{"jsonrpc":"2.0","id":null,"method":"unknown"}"#, -32601),
            (#"{"jsonrpc":"2.0","id":"ok","method":"tree","params":[]}"#, -32602),
        ] {
            #expect(try error(Data(raw.utf8))["code"] as? Int == code)
        }
        let over = Data(repeating: 97, count: RuneInspectionProtocol.maxRequestBytes + 1)
        #expect(try error(over)["code"] as? Int == -32600)
        let valid = Data(#"{"jsonrpc":"2.0","id":18446744073709551615,"method":"hello"}"#.utf8)
        guard case .request(let request) = InspectionParseResult.parse(valid) else { Issue.record("rejected uint64 id"); return }
        #expect(request.id == .unsigned(.max))
        let notification = Data(#"{"jsonrpc":"2.0","method":"windows"}"#.utf8)
        guard case .request(let req) = InspectionParseResult.parse(notification) else { Issue.record("ignored notification"); return }
        #expect(req.id == nil)
    }

    @Test func helloAndSelectors() throws {
        let hello = InspectionWire.hello(defaultWindow: nil, windows: [], frame: 17, stdin: true, backgroundLocked: false)
        let bytes = InspectionWire.success(id: .null, result: hello)
        let response = try #require(JSONSerialization.jsonObject(with: bytes) as? Object)
        let result = try #require(response["result"] as? Object)
        #expect(result["transport"] as? String == "stdin")
        #expect(result["defaultWindow"] is NSNull)
        #expect(result["version"] as? Int == 2 && result["minVersion"] as? Int == 1)
        #expect(result["methods"] as? [String] == RuneInspectionProtocol.methods)
        let request = try parse("find", ["window": "root", "key": "ok", "testId": "primary", "within": "form", "nth": 2])
        #expect(request.window == "root")
        guard case .find(let query) = request.method else { Issue.record("expected find"); return }
        #expect(query.nth == 2 && query.limit == 20)
        #expect(query.testID == "primary" && query.within == "form")
        let action = try parse("action", ["revision": 7, "nodeId": 3, "action": "custom", "customId": "copy"])
        guard case .action(let parsed) = action.method else { Issue.record("expected action"); return }
        #expect(parsed.kind == .custom && parsed.target == .nodeID(3))
        #expect(action.awaitFrame && action.timeout == 10)
    }

    @Test func rejectsOutOfRangeOrAmbiguousFields() {
        let cases: [(String, Object)] = [
            ("tree.diff", ["sinceRevision": true]), ("tree.diff", ["allowKeys": Array(repeating: "a", count: 257)]),
            ("tree.diff", ["allowKeys": ["a", "b\0c"]]), ("find", ["within": "toolbar"]), ("find", ["text": "x", "limit": 101]),
            ("action", ["nodeId": 0, "action": "click", "revision": 4]),
            ("action", ["nodeId": 7, "key": "btn", "action": "click", "revision": 4]),
            ("action", ["key": "b", "action": "custom", "revision": 4]),
            ("input", ["event": ["type": "move"], "awaitFrame": 1]), ("wait", ["idle": false]),
            ("wait", ["frame": 2, "timeout": 300.5]), ("clock", ["advance": 61]), ("clock", ["mode": "wall", "advance": 0]),
            ("window.resize", ["width": 1, "height": 16_385]), ("window.appearance", ["textScale": 5.001]),
            ("window.appearance", ["scheme": "auto"]), ("window.appearance", [:]), ("quit", ["confirm": 1]),
            ("snap", ["path": "x.png", "rect": [1, 2, 0, 5]]), ("snap", ["path": "x.runecap"]),
            ("capture.save", ["path": "x.runecap", "maxBytes": 511]), ("capture.save", ["path": "x.runecap", "buildId": "a\0b"]),
            ("record.start", ["path": "x.webm", "fps": 61]), ("record.start", ["path": "x.mov", "maxDuration": 301]),
            ("record.start", ["path": "x.mp4", "maxFrames": 18_001]), ("record.start", ["path": "x.gif", "maxBytes": 65_535]),
        ]
        for (name, params) in cases {
            #expect(throws: InspectionFailure.self) { try parse(name, params) }
        }
    }

    @Test func inputChecksExpansionBeforeAllocationAndForbidsPNGReads() throws {
        let over: [Object] = [
            ["type": "drag", "dur": 600], ["type": "scroll", "dur": 600], ["type": "resize", "dw": 2, "dur": 600],
            ["type": "type", "text": String(repeating: "a", count: 4097)],
            ["type": "paste", "png": "/tmp/secret.png"], ["paste": ["png": "x.png"]],
        ]
        for item in over {
            #expect(throws: InspectionFailure.self) { try parse("input", ["event": item]) }
        }
        let events: [Object] = [["type": "move", "t": 66], ["type": "move", "t": 3]]
        #expect(throws: InspectionFailure.self) { try parse("input", ["events": events, "paced": true]) }
        let command = try parse("input", ["type": "click", "x": 5, "y": 12, "paced": true, "awaitFrame": false])
        guard case .input(let expanded, let paced) = command.method else { Issue.record("expected input"); return }
        #expect(expanded.count == 3 && paced && !command.awaitFrame)
        #expect(expanded.first?.position == .xy(5, 12))
        let input = try parse("input", ["events": events])
        guard case .input(let sorted, _) = input.method else { Issue.record("expected input"); return }
        #expect(sorted.map(\.t) == [3, 66])
    }

    @Test func recordingDefaults() throws {
        let request = try parse("record.start", ["path": "clip.GIF", "fps": 24, "maxDuration": 1.01, "seekable": true])
        guard case .recordStart(let config) = request.method else { Issue.record("expected record.start"); return }
        #expect(config.maxFrames == 25 && config.format == .gif && config.seekable)
        #expect(config.maxBytes == 134_217_728)
        #expect(InspectionOutput.localArgument("-clip.mp4") == "./-clip.mp4")
        #expect(InspectionOutput.localArgument("file:clip.mp4") == "./file:clip.mp4")
    }

    @Test func localOnlyOutputPolicy() throws {
        for name in ["", "bad\0.png", "bad\n.png", "http://host/out.png", "file:out.png", "../x.png", #"p\..\x.png"#,
                     #"\\?\UNC\host\out.png"#, #"\\.\pipe\name.png"#, "x.png/", "NUL.png", "con.tmp.png", "CoM3.png", ".png"] {
            #expect(throws: InspectionFailure.self) { try InspectionOutput.validate(name, method: "snap", extensions: ["png"]) }
        }
        try InspectionOutput.validate("screens/settings.PNG", method: "snap", extensions: ["png"])
    }

    @Test func exclusiveWriteRefusesSymlinksAndCleansUpPartialFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("inspect-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("captures/new.png")
        let output = try InspectionOutput(file.path, method: "snap")
        try output.check()
        #expect(!fm.fileExists(atPath: root.path))
        #expect(throws: InspectionFailure.self) {
            try output.create { sink in
                try sink(Data([1, 2]))
                throw InspectionFailure("abort")
            }
        }
        #expect(!fm.fileExists(atPath: file.path))
        try output.write(Data([1, 2, 3]))
        #expect(throws: InspectionFailure.self) { try output.check() }
        #expect(throws: InspectionFailure.self) { try output.write(Data([0])) }
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        #if !os(Windows)
        let link = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("captures"))
        let candidate = try InspectionOutput(link.appendingPathComponent("next.png").path, method: "snap")
        #expect(throws: InspectionFailure.self) { try candidate.check() }
        #expect(throws: InspectionFailure.self) { try candidate.write(Data()) }
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("captures/next.png").path))
        #endif
    }
}
#endif
