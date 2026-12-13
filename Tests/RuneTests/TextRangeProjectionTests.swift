import Testing
@testable import Rune

@Suite("Static text range projection")
struct TextRangeProjectionTests {
    private func resolve(_ el: El<Void>) -> ElResolvedText {
        ElDisplayResolver.resolveText(el: el, rawText: el.plainText, isSecure: el.isSecure)
    }

    private func copy(_ label: El<Void>, _ range: Range<Int>? = nil) throws -> String {
        let content = try #require(label.selectableContent)
        return CopyJoin.copySlice(in: content.displayed, range: range ?? (0..<content.displayed.utf8.count),
                                  uncopied: content.uncopied, source: content.source)
    }

    @Test func unicodeRunsAreAtomicInBothDirections() {
        let m = TextCaseMapping(source: "hi İ ﬁle ΟΔΟΣ", caseRanges: [
            (3..<5, .lowercase), (6..<9, .uppercase), (12..<16, .lowercase), (16..<20, .lowercase),
        ])
        #expect(m.displayed == "hi i\u{307} FIle οδος")
        #expect(!m.hasConcealed)
        #expect(m.displayedOffset(forSourceUTF8Offset: 5) == 6)
        #expect(m.displayedOffset(forSourceUTF8Offset: 6) == 7)
        #expect(m.displayedOffset(forSourceUTF8Offset: 9, up: true) == 9)
        #expect(m.sourceRange(forDisplayedUTF8Range: 0..<m.shownLen) == 0..<m.authored.utf8.count)
        #expect(m.sourceRange(forDisplayedUTF8Range: 7..<8) == 6..<9)
        let caps = TextCaseMapping(source: "aß b", textCase: .uppercase)
        #expect(caps.displayed == "ASS B")
        for up in [false, true] {
            let edge = up ? 3 : 1
            #expect(caps.displayedOffset(forSourceUTF8Offset: 2, up: up) == edge)
            #expect(caps.sourceOffset(forDisplayedUTF8Offset: 2, up: up) == edge)
        }
    }

    @Test func outerAndInteriorConcealmentHaveDifferentCopyEdges() throws {
        let tail = TextCaseMapping(source: "hello\n", concealed: [5..<6])
        #expect(tail.displayed == "hello")
        #expect(tail.hasConcealed)
        #expect(tail.sourceRange(forDisplayedUTF8Range: 0..<5) == 0..<6)
        #expect(tail.sourceRange(forDisplayedUTF8Range: 0..<3) == 0..<3)
        #expect(tail.sourceRange(forDisplayedUTF8Range: 3..<5) == 3..<6)
        #expect(tail.innerSourceRange(forDisplayedUTF8Range: 3..<5) == 3..<5)
        let lead = TextCaseMapping(source: "**hello", concealed: [0..<2])
        #expect(lead.sourceRange(forDisplayedUTF8Range: 0..<5) == 0..<7)
        #expect(lead.innerSourceRange(forDisplayedUTF8Range: 0..<5) == 2..<7)
        #expect(lead.sourceRange(forDisplayedUTF8Range: 2..<5) == 4..<7)
        let hidden = TextCaseMapping(source: "a123b", concealed: [1..<2], replacements: [TextReplacement(2..<4, "")])
        #expect(hidden.displayed == "ab")
        #expect(hidden.sourceRange(forDisplayedUTF8Range: 0..<2) == 0..<5)
        #expect(hidden.sourceRange(forDisplayedUTF8Range: 0..<1) == 0..<1)
        #expect(hidden.sourceRange(forDisplayedUTF8Range: 1..<2) == 4..<5)
        #expect(hidden.sourceRange(forDisplayedUTF8Range: 1..<1) == 1..<1)
        let allHidden = TextCaseMapping(source: "\n", concealed: [0..<1])
        #expect(allHidden.displayed == "")
        #expect(allHidden.sourceRange(forDisplayedUTF8Range: 0..<0) == 0..<1)

        let middle: El<Void> = rich("hi **world**!", [RichSpan(5..<10).bold()])
            .selectable().conceal([3..<5, 10..<12]).link(TextLink(5..<10, id: "world"))
        let resolved = resolve(middle)
        #expect(resolved.displayedText == "hi world!")
        #expect(resolved.spans?.first(where: { $0.weight == 700 })?.text == "world")
        #expect(try copy(middle, 3..<8) == "world")
        #expect(try copy(middle) == "hi **world**!")
        let excluded: El<Void> = text("hello\n").selectable().uncopied(5..<6).conceal([5..<6])
        #expect(try copy(excluded) == "hello")
        #expect(A11ySpokenText.spokenText(for: excluded) == "hello")
    }

    @Test func precedenceAndIsolatesKeepAuthoredRanges() throws {
        let label: El<Void> = text("a -> b != c\n").selectable().textCase(.uppercase)
            .replaceRange(7..<9, "≠").replaceRange(2..<4, "→").conceal([11..<12])
        #expect(resolve(label).displayedText == "A → B ≠ C")
        #expect(try copy(label) == "a -> b != c\n")
        #expect(try copy(label, 2..<5) == "->")
        let precedence: El<Void> = text("abcdef").replaceRange(0..<2, "OLD")
            .replaceRanges([(0..<2, "NEW"), (3..<5, "HIDDEN")]).conceal([2..<4])
        #expect(resolve(precedence).displayedText == "NEWef")
        let isolated: El<Void> = text("run npm now").selectable()
            .isolate(4..<7, .ltr).conceal([7..<11]).applyingIsolates()
        #expect(try copy(isolated) == "run npm now")
        #expect(A11ySpokenText.spokenText(for: isolated) == "run npm now")

        let tagged: El<Void> = text("a -> tag").replaceRange(2..<4, "→").pill(5..<8)
            .inline(at: 8, slot: InlineBox(width: 10, height: 10), child: el())
        let resolved = resolve(tagged)
        #expect(resolved.pills.first?.range == 6..<9)
        #expect(resolved.style.inlineBoxSpacers.first?.offset == 9)
        #expect(tagged._cold?.inlineBoxes?.first?.offset == 8)
    }

    @Test func invalidProjectionsAndUnstableSources() {
        let plain: El<Void> = text("café").textCaseRange(2..<2, .uppercase)
            .textCaseRange(4..<5, .uppercase).textCaseRange(99..<120, .uppercase)
            .conceal([0..<0, 50..<60]).replaceRange(2..<2, "x").replaceRanges([TextReplacement]())
        #expect(!plain.hasStaticRangeProjection)
        let cleared: El<Void> = text("hello").conceal([0..<2]).conceal([]).replaceRange(0..<2, "HI")
            .replaceRanges([TextReplacement]())
        #expect(!cleared.hasStaticRangeProjection)
        let secret: El<Void> = text("secret-token").replaceRange(0..<6, "sensitive").secure()
        #expect(secret.replacementsOverride == nil)
        #expect(!resolve(secret).displayedText.contains("sensitive"))
        let live = LiveText("world")
        let a: El<Void> = text("hello").textCase(.uppercase).liveText(live)
        #expect(a.liveText === live)
        #expect(resolve(a).displayedText == "WORLD")
        let base: El<Void> = text("hello")
        #expect(base.textCaseRange(0..<2, .uppercase).liveText(live).liveText == nil)
        #expect(base.replaceRange(0..<2, "HI").liveText(live).liveText == nil)
        #expect(base.conceal([4..<5]).liveText(live).liveText == nil)
        #expect(!base.liveText(live).conceal([0..<2]).hasStaticRangeProjection)
        struct State { var edit = TextEdit("secret") }
        let input = textInput(key: "edit", \State.edit).textCaseRange(0..<6, .uppercase)
            .secure().conceal([0..<3]).replaceRange(0..<3, "xxx")
        #expect(!input.hasStaticRangeProjection)
    }

    @Test func rangeOverridesParagraphsAndHTML() throws {
        let hello: El<Void> = text("Hello World")
        #expect(resolve(hello.textCase(.uppercase).textCaseRange(6..<11, .lowercase)).displayedText == "HELLO world")
        #expect(resolve(hello.textCaseRange(6..<11, .lowercase).textCase(.uppercase)).displayedText == "HELLO world")
        let later: El<Void> = text("Alpha BETA").textCaseRange(0..<10, .uppercase).textCaseRange(6..<10, .lowercase)
        #expect(resolve(later).displayedText == "ALPHA beta")
        let split: El<Void> = text("שלום\nhello world").textCaseRange(9..<14, .uppercase).dirByParagraph()
        let second = try #require(split.children.last)
        #expect(resolve(second).displayedText == "HELLO world")
        #expect(resolve(second).authoredText == "hello world")
        let whole: El<Void> = text("שלום\nhello\n").conceal([14..<15]).dirByParagraph()
        #expect(whole.children.isEmpty)
        #expect(resolve(whole).displayedText == "שלום\nhello")
        let html: El<Void> = text("hello Straße").textCaseRange(6..<13, .uppercase)
        #expect(HTMLCSSExporter.textHTML(html) == #"hello <span style="text-transform:uppercase">Straße</span>"#)
    }

    @MainActor @Test func runtimeMeasuresProjectedGlyphsAndCopiesAuthoredLabels() throws {
        let raw = "İ link ﬁle Straße"
        let displayed = "i\u{307} link FIle STRASSE"
        let rt = Runtime<Void>(state: (), viewport: Vec2(420, 320), pixelScale: 1) { _, _ in
            let mixed: El<Void> = rich(raw, [RichSpan(3..<7).color(.white)])
                .key("mixed").selectable().textCaseRange(0..<2, .lowercase)
                .textCaseRanges([(8..<11, .uppercase), (14..<21, .uppercase)])
                .link(TextLink(3..<7, id: "link"))
            let typed: El<Void> = rich(displayed).key("typed").link(TextLink(4..<8, id: "typedLink"))
            return col().gap(4).child(mixed).child(typed)
                .child(text("hello\n").key("suppressed").selectable().conceal([5..<6]))
                .child(text("hello").key("plain"))
                .child(text("\n").key("allHidden").conceal([0..<1]))
        }
        _ = rt.frame(at: 0)
        func info(_ key: String) throws -> ElementInfo { try #require(rt.element(byKey: key)) }
        let mixed = try info("mixed"), typed = try info("typed")
        #expect(mixed.text == raw)
        #expect(mixed.rect[2] == typed.rect[2])
        let link = try info("link"), typedLink = try info("typedLink")
        #expect(link.text == "link")
        #expect(link.rect[0] == typedLink.rect[0])
        #expect(link.rect[2] == typedLink.rect[2])
        #expect(try info("suppressed").rect[3] == info("plain").rect[3])
        #expect(try info("suppressed").text == "hello\n")
        #expect(try info("allHidden").text == "\n")
        func spoken(_ id: String, _ root: AccessibilityNode) -> String? {
            if root.id == id { return root.value }
            for node in root.children { if let value = spoken(id, node) { return value } }
            return nil
        }
        let tree = rt.accessibilitySnapshot()
        #expect(spoken("mixed", tree) == raw)
        #expect(spoken("suppressed", tree) == "hello\n")
        #expect(spoken("allHidden", tree) == "\n")
        for (i, selection) in [("mixed", 0..<displayed.utf8.count, raw), ("mixed", 14..<21, "Straße"),
                               ("suppressed", 0..<5, "hello\n"), ("suppressed", 0..<3, "hel")].enumerated() {
            rt.update { _, tx in tx.selectText(selection.0, range: selection.1) }
            _ = rt.frame(at: Double(i + 1) * 0.01)
            let snapshot = try #require(rt.currentTextSelection()?.texts.first)
            #expect(snapshot.range == selection.1)
            #expect(snapshot.text == selection.2)
        }
    }
}
