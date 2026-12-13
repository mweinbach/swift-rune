import Foundation
import Testing
@testable import Rune

@Suite("Headless incoming system shares")
struct SharedContentScriptTests {
    private static let script = #"""
    [
      {"share":"hi"},
      {"t":0.01,"share":{"text":"Check these out","subject":"Album","html":"<p>Check these out</p>",
        "mime":"image/*","files":[
          {"name":"photo.png","mime":"image/png","bytes":[137,80,78,71]},
          {"name":"caption.txt","mime":"text/plain","text":"sunset"}
        ]}}
    ]
    """#

    @Test func sharesDeliverToTheSelectedWindowAndAppearInTheReport() throws {
        defer { HeadlessRun.clearCurrent() }
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--frames", "3", "--fps", "30", "--script", Self.script
        ])
        let steps = try HeadlessRunner.parseScript(jsonData: Data(Self.script.utf8))
        let events = HeadlessRunner.headlessEvents(from: steps)
        let reported = events.compactMap { timed -> SharedContent? in
            guard case .share(let content) = timed.event else { return nil }
            return content
        }
        try #require(reported.count == 2)
        for pool in [false, true] {
            var seen = [SharedContent]()
            let app = App<Int>(title: "shares", size: .init(100, 60), state: 0) { count, _ in
                text("shares=\(count)")
            }.onShare { count, incoming, _ in
                seen.append(incoming)
                count += 1
            }
            let output: HeadlessRunner.Output
            if pool {
                output = try HeadlessWindows.runPool([AppWindowSpec.fromApp("main", app).boxed()],
                    args: args) { ToolingError.invalidArgument("missing main") }
            } else {
                output = try HeadlessRunner.run(app, args: args)
            }
            #expect(seen == reported)
            #expect(String(decoding: output.treeJSON, as: UTF8.self).contains("shares=2"))
        }
        #expect(reported[0] == SharedContent(text: "hi"))
        let album = reported[1]
        #expect(album.text == "Check these out" && album.subject == "Album")
        #expect(album.html == "<p>Check these out</p>" && album.mime == "image/*")
        try #require(album.files.count == 2)
        #expect(album.files[0].name == "photo.png" && album.files[0].mime == "image/png")
        #expect(album.files[1].name == "caption.txt" && album.files[1].mime == "text/plain")
        #expect(try album.files[0].readData() == Data([137, 80, 78, 71]))
        #expect(try album.files[1].readData() == Data("sunset".utf8))
    }

    @Test func preservesPathHandlesWithoutOpeningThem() throws {
        let script = #"[{"share":{"text":"","subject":null,"files":["relative/unreadable.md",{"name":"zero","mime":null},{"name":"note","text":"café"}]}}]"#
        let steps = try HeadlessRunner.parseScript(jsonData: Data(script.utf8))
        guard case .share(let content)? = steps.first?.action else { Issue.record("expected share"); return }
        #expect(content.text == nil && content.subject == nil)
        try #require(content.files.count == 3)
        #expect(content.files[0].name == "unreadable.md")
        #expect(content.files[0].path == "relative/unreadable.md")
        #expect(try content.files[1].readData().isEmpty)
        #expect(try content.files[2].readData() == Data("café".utf8))
    }

    @Test func rejectsEmptyUnknownConflictingAndNonBytePayloads() {
        var payloads = [
            #"null"#, #""""#, #"{}"#, #"{"mime":"text/plain"}"#, #"{"bogus":1}"#, #"{"text":false}"#,
            #"{"files":"x"}"#, #"{"files":[null]}"#, #"{"files":[""]}"#, #"{"files":[{"name":""}]}"#,
            #"{"files":[{"name":"a","bytes":[1],"text":"x"}]}"#, #"{"files":[{"name":"a","bytes":null}]}"#,
            #"{"files":[{"name":"a","mime":1}]}"#, #"{"files":[{"name":"a","x":1}]}"#,
        ]
        for value in ["true", "false", "-1", "0.1", "1.0", "256", "null", "\"10\""] {
            payloads.append(#"{"files":[{"name":"a","bytes":[\#(value)]}]}"#)
        }
        for raw in payloads {
            let input = #"[{"share":\#(raw)}]"#
            #expect(throws: ToolingError.self, "\(input)") {
                try HeadlessRunner.parseScript(jsonData: Data(input.utf8))
            }
        }
    }
}
