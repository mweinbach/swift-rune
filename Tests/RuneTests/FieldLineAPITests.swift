// crates/rune/tests/public_api/field_lines.rs
import Rune
import Testing

@Suite("Visual line navigation in committed UTF-8 offsets")
struct FieldLineAPITests {
    private func field(
        _ text: String, nowrap: Bool = false, tight: Bool = false, secure: Bool = false,
        composing: Int? = nil, configure: (inout TextEdit) -> Void = { _ in }
    ) -> Runtime<TextEdit> {
        var edit = TextEdit(text, multiline: true)
        configure(&edit)
        if let composing { edit.setCaret(composing) }
        let rt = Runtime(state: edit, viewport: Vec2(120, 200), pixelScale: 2, systemDark: true) { _, _ in
            let style = TextStyle(size: 14, weight: 400)
            var input = textInput(key: "f", \TextEdit.self).font(tight ? style.lh(14) : style).secure(secure)
            if composing != nil { input = input.autofocus() }
            let parent: El<TextEdit> = col().size(120, 200)
            return nowrap ? parent.scrollXY().child(input.nowrap()) : parent.child(input.wFull())
        }
        _ = rt.frame(at: 0)
        return rt
    }

    // Walk by next, verify the reverse links, and query every committed byte
    // including the document end. A preedit can occupy several layout lines.
    private func lines(_ rt: Runtime<TextEdit>) throws -> [TextLine] {
        var result: [TextLine] = []
        let length = rt.state.text.utf8.count
        var start = 0
        while true {
            let line = try #require(rt.textLine("f", byteOffset: start))
            #expect(line.start == start)
            #expect(line.prev == result.last?.start)
            result.append(line)
            let end = line.next ?? (length + 1)
            try #require(end > start && end <= length + 1)
            for byte in start..<end {
                #expect(rt.textLine("f", byteOffset: byte) == line, "byte \(byte)")
            }
            guard let next = line.next else { break }
            start = next
        }
        return result
    }

    @Test(arguments: [false, true])
    func hardBreaksEmptyLinesAndTightLeading(tight: Bool) throws {
        let rt = field("one\ntwo\n\nfour", tight: tight)
        let rows = try lines(rt)
        #expect(rows.map(\.start) == [0, 4, 8, 9])
        let box = try #require(rt.element(byKey: "f")).rect
        let first = try #require(rows.first)
        #expect(first.rect[0] >= box[0] && first.rect[1] >= box[1])
        #expect(rows.allSatisfy { $0.rect[3] > 0 })
        for (a, b) in zip(rows, rows.dropFirst()) {
            #expect(b.rect[1] >= a.rect[1] + a.rect[3] - 0.5)
        }
    }

    @Test func softWrapAndNoWrap() throws {
        let text = "alpha beta gamma delta epsilon zeta eta theta\nshort"
        let wrapped = try lines(field(text))
        try #require(wrapped.count > 2)
        #expect((1..<46).contains(wrapped[1].start))
        let flat = try lines(field(text, nowrap: true))
        #expect(flat.map(\.start) == [0, 46])
        #expect(try #require(flat.first).rect[2] > 120)
        let middle = try lines(field("aaaaaaaaaaaaaaa bb ccccccccccccccc dd"))
        try #require(middle.count >= 3)
        _ = try lines(field("alpha beta gamma delta epsilon zeta eta theta\nshort\n\nx y"))
        _ = try lines(field("café\n日本語\n\n🦀"))
    }

    @Test func hitTestingAndSecureFields() throws {
        let rt = field("one\ntwo\nthree")
        let line = try #require(rt.textLine("f", byteOffset: 9))
        let byte = try #require(rt.textOffsetAt("f", x: line.rect[0] + 1, y: line.rect[1] + line.rect[3] / 2))
        #expect(rt.textLine("f", byteOffset: byte)?.start == line.start)
        #expect(rt.textLine("missing", byteOffset: 0) == nil)
        #expect(field("secret", secure: true).textLine("f", byteOffset: 0) == nil)
    }

    @Test func compositionKeepsCommittedLineStarts() throws {
        let long = "pre edit text that wraps over several lines in this field"
        for (text, slot, preedit, starts) in [
            ("one\ntwo", 2, "xyz", [0, 4]),
            ("", 0, long, [0]),
            ("one\ntwo three\nfour", 8, long, [0, 4, 14]),
            ("one\ntwo", 4, long, [0, 4]),
        ] {
            let rt = field(text, composing: slot)
            _ = rt.ime(.preedit(ImePreedit(text: preedit)), at: 0.01)
            _ = rt.frame(at: 0.02)
            try #require(rt.state.preedit != nil)
            let rows = try lines(rt)
            #expect(rows.map(\.start) == starts)
            if text.isEmpty { #expect(try #require(rows.first).rect[3] > 30) }
        }
    }

    @Test(arguments: [false, true])
    func hiddenAndReplacedLeadingLines(concealed: Bool) throws {
        let rt = field("one\ntwo\nthree") { edit in
            if concealed { edit.setConcealed([0..<4]) }
            else { edit.setReplacements([(0..<4, "X")]) }
        }
        let rows = try lines(rt)
        #expect(rows.map(\.start) == [0, 8])
    }
}
