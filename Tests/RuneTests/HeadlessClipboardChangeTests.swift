import Foundation
import Testing
@testable import Rune

@Suite("Scripted clipboard notifications")
struct HeadlessClipboardChangeTests {
    @Test func appDispatchPublishesBothScriptEvents() throws {
        final class Counter {
            var calls: [Int] = []
        }
        let counter = Counter()
        let app = App(title: "Clipboard", size: Vec2(160, 80), state: 0) { count, _ in
            text("clip:\(count)")
        }.onClipboardChange { count, _ in
            count += 1
            counter.calls.append(count)
        }
        var args = ToolingArgs()
        args.scriptArg = #"[{"t":0.0,"clipboard_change":true},{"t":0.04,"clipboard_change":true}]"#
        args.atTime = 0.08
        args.pixelScale = 1
        _ = try HeadlessRunner.run(app, args: args)
        #expect(counter.calls == [1, 2])
        let run = try #require(HeadlessRun.current)
        #expect(run.events.map(\.event) == [.clipboardChange, .clipboardChange])
        #expect(run.events.map(\.t) == [0, 0.04])
    }

    @Test func typedEventPreservesTime() throws {
        let events = try HeadlessRunner.parseScript(jsonData: Data(#"[{"t":0.125,"type":"clipboard-change"}]"#.utf8))
        #expect(events.count == 1)
        #expect(events.first?.action == .clipboardChange)
        #expect(events.first?.t == 0.125)
    }
}
