import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Secure snapshot text projection")
struct MaskedSnapshotTextTests {
    private final class Observer: TextMeasurer, @unchecked Sendable {
        private let lock = NSLock()
        private var storage = [String]()
        var displays: [String] { lock.withLock { storage } }

        func layout(_ request: TextMeasureRequest) -> MeasuredText? {
            lock.withLock { storage.append(request.display) }
            return nil
        }
    }

    private struct State { var field: TextEdit }

    private func projection(
        _ value: String, _ range: Range<Int>, width: Float = 200, multiline: Bool = false
    ) throws -> [PaintCommand] {
        let observer = Observer()
        let system = TextSystem.withConfig(FontConfig().measurer(observer))
        let rt = Runtime(state: State(field: TextEdit(value)), viewport: Vec2(260, 100),
                         pixelScale: 2, textSystem: system) { _, _ in
            col().size(260, 100)
                .child(textInput(key: "pw", \State.field).singleLine(!multiline)
                    .secure().revealed(true).size(width, 75).caretStyle(CaretStyle(width: 3)))
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frameSnapshot(at: 0)
        rt.update(at: 0.1) { s, tx in
            tx.focus("pw")
            s.field.setSelection(anchor: range.lowerBound, focus: range.upperBound)
        }
        // Commit the real focus and scroll changes before isolating snapshot projection.
        _ = rt.frame(at: 0.1)
        let before = rt.inputScroll
        let capture = rt.frameSnapshot(at: 0.1).snapshot
        #expect(rt.inputScroll == before)
        #expect(!observer.displays.contains { $0.contains(value) })
        #expect(!String(describing: capture).contains(value))
        let runs = capture.textRuns("pw")
        let run = try #require(runs.first)
        #expect(runs.count == 1)
        #expect(run.display == TextEdit.multilineSecureMask)
        #expect(run.redacted && !run.placeholder && !run.clusters.isEmpty)
        let carets = capture.commands.filter { if case .caret = $0 { return true }; return false }
        #expect(carets.count == (range.isEmpty ? 1 : 0))
        #expect(capture.fills("selection").count == (range.isEmpty ? 0 : 1))
        return capture.commands
    }

    @Test func revealedCaretAndSelectionCannotDiscloseSourcePositions() throws {
        let short = try projection("qat", 1..<1)
        let wide = try projection("WWWWWW", 4..<4)
        let long = try projection("nineteen-digit-key!", 15..<15)
        #expect(short == wide)
        #expect(short == long)
        let selected = try projection("qat", 0..<2)
        let other = try projection("nineteen-digit-key!", 3..<17)
        #expect(selected == other)
        let narrow = try projection("qat", 0..<0, width: 40)
        let panned = try projection("nineteen-digit-key!", 15..<15, width: 40)
        #expect(narrow == panned)
        let multiline = try projection("one\ntwo\nthree", 5..<5, multiline: true)
        let only = try projection("šíp", 2..<2, multiline: true)
        #expect(multiline == only)
    }

    @Test func secureParentsMaskAllDescendantsAndEmptyPlaceholders() throws {
        let observer = Observer()
        let system = TextSystem.withConfig(FontConfig().measurer(observer))
        let rt = Runtime(state: State(field: TextEdit()), viewport: Vec2(260, 170),
                         pixelScale: 1, textSystem: system) { _, _ in
            col().size(260, 170)
                .child(text("ordinary").key("public").size(200, 30))
                .child(col().secure().size(240, 130)
                    .child(text("private token").key("secret").size(180, 30).href("https://example.org/private"))
                    .child(text("•••").key("bullets").size(180, 30))
                    .child(textInput(key: "empty", \State.field).size(180, 30).placeholder("private hint")))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        #expect(snap.textRuns("public").first?.display == "ordinary")
        for key in ["secret", "bullets"] {
            let run = try #require(snap.textRuns(key).first)
            #expect(run.display == TextEdit.multilineSecureMask)
            #expect(run.redacted && run.linkURL == nil)
        }
        #expect(snap.textRuns("empty").isEmpty)
        #expect(!String(describing: snap).contains("private"))
        #expect(!observer.displays.contains { $0.contains("private") || $0 == "•••" })
    }
}
