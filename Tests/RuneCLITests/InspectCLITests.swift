import Foundation
import Rune
import Testing
@testable import RuneCLI

@Suite("Live inspection client and MCP adapter")
struct InspectCLITests {
    typealias Object = [String: Any]

    private func command(_ args: [String]) throws -> InspectCommand {
        try InspectCommand(["--socket=local.sock"] + args)
    }

    @Test func argumentsAndPayloads() throws {
        #expect(try RuneCLI.run(["inspect", "tree", "--help"]).contains("capture-save"))
        let hello = try command(["--compact", "hello"])
        #expect(hello.socket == "local.sock" && hello.compact)
        let diff = try command(["tree-diff", "--since", "12", "--allow-key", "submit,cancel", "--allow-key", "search"])
        #expect(diff.method == "tree.diff")
        #expect(diff.parameters["sinceRevision"] as? UInt64 == 12)
        #expect(diff.parameters["allowKeys"] as? [String] == ["submit", "cancel", "search"])
        let action = try command(["action", "--revision", "7", "--node-id=4", "custom", "--custom-id", "archive",
                                  "--no-await-frame", "--timeout", "3.5"])
        #expect(action.parameters["nodeId"] as? UInt32 == 4)
        #expect(action.parameters["awaitFrame"] as? Bool == false)
        #expect(action.parameters["timeout"] as? Double == 3.5)
        let input = try command(["input", "--stdin", "--window=dialog"])
        let payload = try input.params { Data(#"{"window":"main","event":{"type":"tap"}}"#.utf8) }
        #expect(payload["window"] as? String == "dialog")
        #expect((payload["event"] as? Object)?["type"] as? String == "tap")
        let one = try command(["input", #"{"type":"click"}"#]).params { Data() }
        #expect((one["events"] as? [Object])?.count == 1)
        let custom = try command(["call", "window.appearance", #"{"theme":"dark"}"#])
        #expect(try custom.params { Data() }["theme"] as? String == "dark")
        let capture = try command(["capture-save", "a.runecap", "--build-id=qa", "--max-bytes", "33554432"])
        #expect(capture.method == "capture.save")
        #expect(capture.parameters["path"] as? String == URL(fileURLWithPath: "a.runecap").path)
        let snap = try command(["snap", "snap.png", "--rect=-0.5,1,32,48"])
        #expect(snap.parameters["rect"] as? [Double] == [-0.5, 1, 32, 48])
    }

    @Test func invalidCombinationsAreUsageErrors() throws {
        let cases = [
            ["bogus"], ["--compact", "mcp"], ["action", "--key=a", "click"], ["action", "--revision=1", "click"],
            ["action", "--revision=1", "--node-id=0", "click"], ["action", "--revision=1", "--node-id=1", "--key=a", "click"],
            ["action", "--revision=1", "--key=a", "custom"], ["action", "--revision=1", "--key=a", "teleport"],
            ["input"], ["input", "[]", "--stdin"], ["snap"], ["snap", "a.png", "--rect=1,2,0,3"],
            ["wait"], ["wait", "--idle", "--timeout=301"], ["clock", "--mode=wall", "--advance=0.1"],
            ["clock", "--advance=61"], ["clock", "--mode=turbo"], ["call"],
        ]
        for args in cases {
            do {
                _ = try command(args)
                Issue.record("Accepted invalid arguments \(args)")
            } catch let error as CLIError {
                #expect(error.code == 2)
            }
        }
    }

    @Test func orderedPacedInputAndFailFast() throws {
        let input = try command(["input", "--window", "main", "--timeout=5",
            #"[{"type":"up","t":0.1},{"type":"down"},{"type":"move","x":70,"t":0.05},{"type":"move","x":120,"t":0.05}]"#])
        var calls: [[Object]] = []
        var timeouts: [Double] = []
        let result = try input.execute(stdin: { Data() }) { rpc in
            if rpc["method"] as? String == "hello" { return ["result": Object()] }
            let parameters = try #require(rpc["params"] as? Object)
            #expect(parameters["window"] as? String == "main")
            #expect(parameters["awaitFrame"] as? Bool == true)
            timeouts.append(try #require(parameters["timeout"] as? Double))
            let events = try #require(parameters["events"] as? [Object])
            calls.append(events)
            return ["result": ["dispatched": events.count, "frame": calls.count + 10]]
        } as? Object
        #expect(calls.map(\.count) == [1, 2, 1])
        #expect(calls.flatMap { $0.compactMap { $0["type"] as? String } } == ["down", "move", "move", "up"])
        #expect(calls.flatMap { $0.compactMap { $0["x"] as? Int } } == [70, 120])
        #expect(timeouts == timeouts.sorted(by: >))
        #expect(timeouts.allSatisfy { (0...5).contains($0) })
        #expect(result?["dispatched"] as? UInt64 == 4)
        #expect(result?["steps"] as? Int == 3)
        #expect(result?["frame"] as? Int == 13)
        var params = try input.params { Data() }
        var count = 0
        let failure = try InspectCommand.forward("input", params: params) { _ in
            count += 1
            return ["error": ["code": -32005]]
        }
        #expect(count == 1 && failure["error"] != nil)
        params["awaitFrame"] = false
        #expect(InspectCommand.buckets(params) == nil)
        params["awaitFrame"] = 1
        #expect(InspectCommand.buckets(params) == nil)
    }

    @Test func compatibilityHandshake() throws {
        var hello: Object = ["protocol": "rune-inspect", "version": 2, "minVersion": 1,
                             "runeRev": String(RuneInspectionProtocol.runeRevision.prefix(9))]
        #expect(InspectCompatibility.check(hello) == nil)
        hello["runeRev"] = "eb55b61a1"
        #expect(InspectCompatibility.check(hello)?.severity == .warning)
        #expect(InspectCompatibility.check(["version": 1])?.severity == .warning)
        #expect(InspectCompatibility.check(["version": 3])?.severity == .incompatible)
        #expect(InspectCompatibility.check(["version": 3, "minVersion": 2])?.severity == .warning)
        #expect(InspectCompatibility.check(["protocol": "other"])?.severity == .incompatible)
        let call = try command(["tree-diff"])
        var warnings: [String] = []
        do {
            _ = try call.execute(stdin: { Data() }, forward: { rpc in
                if rpc["method"] as? String == "hello" { return ["result": ["methods": ["hello", "tree"]]] }
                return ["error": ["code": -32601, "message": "unsupported\u{1b}[2J"] as Object]
            }, warning: { warnings.append($0) })
            Issue.record("Expected method error")
        } catch let error as CLIError {
            #expect(warnings.count == 1)
            #expect(error.localizedDescription.contains("tree.diff"))
            #expect(error.localizedDescription.contains("-32601"))
            #expect(!error.localizedDescription.contains("\u{1b}"))
        }
    }

    @Test func boundedTransport() throws {
        for path in ["", "foo/", "foo/..", "\0"] {
            #expect(throws: CLIError.self) { try InspectClient.validateUnixPath(path) }
        }
        try InspectClient.validateUnixPath(String(repeating: "d/", count: 200) + "inspect.sock")
        #expect(try InspectClient.windowsPipe("//./pipe/rune") == #"\\.\pipe\rune"#)
        for path in ["//example/pipe/rune", "//./pipe/../rune", "//./pipe/", "//./pipe/" + String(repeating: "x", count: 255)] {
            #expect(throws: CLIError.self) { try InspectClient.windowsPipe(path) }
        }
        #expect(InspectClient.timeout(["params": ["timeout": 10]]) == 30)
        #expect(InspectClient.timeout(["params": ["timeout": 150]]) == 155)
        #expect(InspectClient.timeout(["params": ["timeout": 400]]) == 310)
        var lines = [Array("abc".utf8), Array("de\nnext".utf8)]
        let value = try InspectClient.readLine { buffer in
            let next = lines.removeFirst()
            buffer.copyBytes(from: next)
            return next.count
        }
        #expect(String(decoding: value, as: UTF8.self) == "abcde")
        #expect(throws: CLIError.self) { try InspectClient.readLine { _ in 0 } }
    }

    @Test func toolCatalogAndNotificationContract() throws {
        let tools = try #require(InspectorMCP.catalog()["tools"] as? [Object])
        #expect(Set(tools.compactMap { $0["name"] as? String }) == Set(InspectorMCP.methods.keys))
        #expect(InspectorMCP.handle(["method": "notifications/initialized"]) { _ in [:] } == nil)
        let params: Object = ["name": "rune_input", "arguments": ["event": ["type": "click"]]]
        let request: Object = ["id": 9, "method": "tools/call", "params": params]
        let response = InspectorMCP.handle(request) { rpc in
            #expect(rpc["method"] as? String == "input")
            return ["result": ["frame": 8]]
        }
        #expect(response?["id"] as? Int == 9)
        #expect((response?["result"] as? Object)?["isError"] as? Bool == false)
        let failure = InspectorMCP.handle(request) { _ in ["error": ["code": -32602]] }
        #expect((failure?["result"] as? Object)?["isError"] as? Bool == true)
    }
}
