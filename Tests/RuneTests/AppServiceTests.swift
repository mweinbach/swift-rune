import Foundation
import Testing
@testable import Rune

@Suite("Application service registration and cold-launch delivery")
struct AppServiceTests {
    @MainActor private final class Glue: ServiceGlue {
        var elsewhere = false
        var accept = true
        var installed: [[String]] = []
        var removals = 0

        func handledElsewhere() -> Bool { elsewhere }
        func install(_ messages: [String]) -> Bool {
            installed.append(messages)
            return accept
        }
        func remove() { removals += 1 }
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func append(_ value: String) { lock.withLock { values.append(value) } }
        var recorded: [String] { lock.withLock { values } }
    }

    @Test func validatesSelectorAndReplacesDuplicates() {
        for name in ["_", "a", "readText", "catch_02", String(repeating: "a", count: 256)] {
            #expect(isValidServiceMessage(name))
        }
        for name in ["", "9name", "name:", "dash-name", "é", "\0", String(repeating: "a", count: 257)] {
            #expect(!isValidServiceMessage(name))
        }
        var app = App(title: "Primary", size: Vec2(120, 80), state: 0) { _, _ in el() }
            .onService("bad:") { state, _, _ in state = -1 }
            .onService("readText") { state, _, _ in state = -2 }
            .onService("readText") { state, _, _ in state += 1 }
        let child = AppWindowSpec(app: App(title: "Aux", size: Vec2(80, 60), state: ()) { _, _ in el() })
            .onService("share") { _, _, _ in }
            .onService("readText") { _, _, _ in }
        _ = app.window(child)
        #expect(app.serviceMessages == ["readText", "share"])
        let runtime = app.makeRuntime()
        #expect(!runtime.dispatchService("bad:", input: .init()))
        #expect(runtime.dispatchService("readText", input: .init()))
        #expect(runtime.state == 1)
    }

    @Test @MainActor func coldLaunchRoutesOnceThenFailsOver() throws {
        let inbox = ServiceInbox()
        let glue = Glue()
        let log = Log()
        func send(_ message: String, _ text: String) -> Bool {
            inbox.receive(.init(message: message, input: .init(text: text)))
        }
        #expect(send("catchText", "a"))
        inbox.prepare(["bad:", "catchText", "catchText", "share"], glue: glue)
        #expect(glue.installed == [["catchText", "share"]])
        #expect(send("share", "b") && send("catchText", "c"))
        var first = inbox.listen(["catchText"], glue: glue) { log.append("1:" + ($0.input.text ?? "")) }
        #expect(first != nil)
        #expect(log.recorded == ["1:a", "1:c"])
        #expect(send("share", "d"))
        let second = try #require(inbox.listen(["share", "catchText"], glue: glue) { log.append("2:" + ($0.input.text ?? "")) })
        #expect(log.recorded == ["1:a", "1:c", "2:b", "2:d"])
        inbox.settle(glue: glue)
        #expect(!send("unknown", "") && !send("unsafe:", ""))
        #expect(send("catchText", "e"))
        first = nil
        #expect(send("catchText", "f"))
        #expect(log.recorded.suffix(2) == ["1:e", "2:f"])
        withExtendedLifetime(second) {}
        inbox.shutdown(glue: glue)
        #expect(glue.removals == 1)
    }

    @Test @MainActor func boundedColdQueueAndUninstalledProvider() {
        let inbox = ServiceInbox()
        let glue = Glue()
        let request = ServiceRequest(message: "incoming", input: .init())
        for _ in 0..<64 { #expect(inbox.receive(request)) }
        #expect(!inbox.receive(request))
        glue.elsewhere = true
        inbox.prepare(["incoming"], glue: glue)
        #expect(glue.installed.isEmpty)
        inbox.settle(glue: glue)
        #expect(glue.removals == 0 && !inbox.receive(request))
        inbox.shutdown(glue: glue)
        glue.elsewhere = false
        inbox.prepare(["incoming"], glue: glue)
        inbox.settle(glue: glue)
        #expect(glue.removals == 1)
    }

    @Test @MainActor func queuesServicesThroughTheAppOwner() throws {
        let app = App(title: "Receiver", size: Vec2(120, 80), state: "") { _, _ in el() }
            .onService("receive") { state, input, _ in state += input.text ?? "" }
        let runtime = app.makeRuntime()
        let shared = AppShared<String>()
        let inbox = ServiceInbox()
        let glue = Glue()
        inbox.prepare(app.serviceMessages, glue: glue)
        inbox.receive(.init(message: "receive", input: .init(text: "a")))
        runtime.listenForServices(shared: shared, glue: glue, inbox: inbox)
        inbox.receive(.init(message: "receive", input: .init(text: "b")))
        #expect(runtime.state.isEmpty)
        let requests = shared.drain()
        for action in requests.hotActions { action(runtime, 0) }
        #expect(runtime.state == "ab")
        #expect(shared.drain().hotActions.isEmpty)
        inbox.shutdown(glue: glue)
    }

    @Test func scriptsDeliverAllPayloadTypesAndIgnoreUnknownMessages() throws {
        final class Record { var inputs: [ServiceInput] = [] }
        let log = Record()
        let app = App(title: "Services", size: Vec2(180, 90), state: 0) { count, _ in text("count=\(count)") }
            .onService("catchFromService") { count, input, tx in count += 1; log.inputs.append(input); tx.commit() }
            .onService("summarizeSelection") { count, input, _ in count += 1; log.inputs.append(input) }
        var args = ToolingArgs()
        args.scriptArg = #"""
            [
              {"service":{"message":"catchFromService","text":"hello","urls":["https://example.com"],
                  "files":["/tmp/a.md"],"image":[137,80,78,71],"user_data":"quick-note"}},
              {"t":0.02,"service":{"message":"summarizeSelection","text":"second"}},
              {"t":0.04,"service":{"message":"unknown","text":"ignored"}}
            ]
            """#
        args.atTime = 0.06
        args.pixelScale = 1
        _ = try HeadlessRunner.run(app, args: args)
        let first = ServiceInput(text: "hello", urls: ["https://example.com"], files: [URL(fileURLWithPath: "/tmp/a.md")],
                                 image: [137, 80, 78, 71], userData: "quick-note")
        #expect(log.inputs == [first, .init(text: "second")])
        let event = try #require(HeadlessRun.current?.events.first)
        #expect(event.event == .service(message: "catchFromService", input: first))
    }

    @Test func invalidScriptInputFailsBeforeDispatch() {
        for json in [#"{"message":""}"#, #"{"message":"a","text":3}"#, #"{"message":"a","urls":[null]}"#,
                     #"{"message":"a","image":[-1]}"#, #"{"message":"a","image":[true]}"#, #"{"message":"a","image":[1.2]}"#] {
            let raw = Data(("[{\"service\":" + json + "}]").utf8)
            #expect(throws: ToolingError.self) { try HeadlessRunner.parseScript(jsonData: raw) }
        }
    }
}
