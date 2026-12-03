import Testing
@testable import Rune

// Ports `crates/rune-edit/src/display_map/tests.rs` (upstream 226090a5e, 59a3a6b1e, 17b7cc5ac,
// 888cd328d): concealed byte ranges, replacement text, byte-order mode, and rebasing display
// transforms on undo/redo.

private func key(_ k: Key) -> KeyEvent { KeyEvent(key: k) }
private func keyShift(_ k: Key) -> KeyEvent { KeyEvent(key: k, mods: Mods(shift: true)) }
private func keyWord(_ k: Key) -> KeyEvent {
    KeyPlatform.current.isMac ? KeyEvent(key: k, mods: Mods(alt: true)) : KeyEvent(key: k, mods: Mods(ctrl: true))
}
private func reps(_ e: TextEdit) -> [TextReplacement] { e.replacements }
private func rep(_ r: Range<Int>, _ s: String) -> TextReplacement { TextReplacement(r, s) }

@Suite("Sync3355 rune-edit DisplayMap: concealed ranges, replacements, undo rebase")
struct Sync3355GraphicsEditDisplayMapTests {
    @Test("identity map fast path has no spans")
    func identityMapFastPathHasNoSpans() {
        let e = TextEdit("plain text")
        let map = e.displayMap()
        #expect(map.isIdentity)
        #expect(map.spans.isEmpty)
        #expect(map.modelLen == 10)
        #expect(map.displayLen == 10)
        for i in 0...10 {
            #expect(map.modelToDisplay(i) == i)
            #expect(map.displayToModel(i) == i)
            #expect(e.displayIndex(forUTF8Offset: i) == i)
            #expect(e.modelIndex(i) == i)
        }
    }

    @Test("canonicalize sorts, merges and clamps UTF-8 boundaries")
    func canonicalizeSortsMergesAndClampsUtf8Boundaries() {
        // "hé🙂**ok**" => h(0..1), é(1..3), 🙂(3..7), **(7..9), ok(9..11), **(11..13)
        var e = TextEdit("hé🙂**ok**")
        // Out-of-order, mid-UTF-8, touching, overlapping, empty, past-end. (Swift `Range` cannot
        // hold the upstream inverted `6..2` entry.)
        e.setConcealed([11..<99, 8..<9, 7..<8, 5..<5, 2..<4])
        // 2..4 floors to 1..3 ("é"); 7..8 + 8..9 merge to 7..9; 11..99 clamps to 11..13.
        #expect(e.concealed == [1..<3, 7..<9, 11..<13])
        #expect(e.display().text == "h🙂ok")

        let map = e.displayMap()
        #expect(map.displayLen == "h🙂ok".utf8.count)
        for d in 0...map.displayLen {
            let mEnd = map.displayToModel(d)
            let mStart = map.displayToModelStart(d)
            #expect(map.modelToDisplay(mEnd) == d, "trailing round-trip at d=\(d)")
            #expect(map.modelToDisplay(mStart) == d, "leading round-trip at d=\(d)")
            #expect(e.modelIndex(d) == mEnd)
            #expect(e.modelIndexStart(d) == mStart)
        }
        for m in 0...e.text.utf8.count {
            #expect(e.displayIndex(forUTF8Offset: m) == map.modelToDisplay(m))
        }
    }

    @Test("display map round trip at start, middle and end of line")
    func displayMapRoundTripStartMiddleEndOfLine() {
        let e = TextEdit("**bold** and ~~strike~~").withConcealed([0..<2, 6..<8, 13..<15, 21..<23])
        let (shown, pre) = e.display()
        #expect(shown == "bold and strike")
        #expect(pre == nil)

        let map = e.displayMap()
        #expect(map.spans.count == 4)
        #expect(map.displayToModel(0) == 2)
        #expect(map.displayToModelStart(0) == 0)
        #expect(map.displayToModel(4) == 8)
        #expect(map.displayToModelStart(4) == 6)
        #expect(map.displayToModel(15) == 23)
        #expect(map.displayToModelStart(15) == 21)
        for d in 0...shown.utf8.count {
            #expect(map.modelToDisplay(map.displayToModel(d)) == d)
            #expect(map.modelToDisplay(map.displayToModelStart(d)) == d)
        }
    }

    @Test("display map supports non-empty replacement spans")
    func displayMapSupportsNonEmptyReplacementSpans() {
        // model "a\\x00b" (6 bytes) -> display "aNULb" (5 bytes).
        let map = DisplayMap.fromReplacements(modelLen: 6, [(1..<5, 3)])
        #expect(map.modelLen == 6)
        #expect(map.displayLen == 5)
        #expect(map.modelToDisplay(0) == 0)
        #expect(map.modelToDisplay(1) == 1)
        #expect(map.modelToDisplay(3) == 1)
        #expect(map.modelToDisplayEnd(3) == 4)
        #expect(map.modelToDisplay(5) == 4)
        #expect(map.modelToDisplay(6) == 5)
        #expect(map.displayToModel(0) == 0)
        #expect(map.displayToModel(1) == 1)
        #expect(map.displayToModel(2) == 5)
        #expect(map.displayToModelStart(2) == 1)
        #expect(map.displayToModel(4) == 5)
        #expect(map.displayToModel(5) == 6)
    }

    @Test("caret steps cleanly over concealed ranges in one step")
    func caretStepsCleanlyOverConcealedRangesInOneStep() {
        var e = TextEdit("a**b**c").withConcealed([1..<3, 4..<6])
        #expect(e.display().text == "abc")
        e.setCaret(0)
        var fwd = [e.cursor]
        for _ in 0..<4 {
            _ = e.handleKey(key(.arrowRight))
            fwd.append(e.cursor)
        }
        #expect(fwd == [0, 3, 6, 7, 7])
        var back = [e.cursor]
        for _ in 0..<4 {
            _ = e.handleKey(key(.arrowLeft))
            back.append(e.cursor)
        }
        #expect(back == [7, 6, 3, 0, 0])
    }

    @Test("caret at leading and trailing concealed syntax, and typing")
    func caretAtLeadingAndTrailingConcealedSyntaxAndTyping() {
        var e = TextEdit("**bold**").withConcealed([0..<2, 6..<8])
        e.setCaret(0)
        for _ in 0..<4 { _ = e.handleKey(key(.arrowRight)) }
        #expect(e.cursor == 8)
        _ = e.handleKey(key(.text("!")))
        #expect(e.text == "**bold**!")
        #expect(e.concealed == [0..<2, 6..<8])
        #expect(e.display().text == "bold!")
        // Programmatic caret inside a concealed range snaps out.
        e.setCaret(1)
        #expect(e.cursor == 0 || e.cursor == 2)
    }

    @Test("word motion and Home/End skip concealed ranges")
    func wordMotionAndHomeEndSkipConcealedRanges() {
        var e = TextEdit("hello **world** today").withConcealed([6..<8, 13..<15])
        #expect(e.display().text == "hello world today")
        e.setCaret(0)
        _ = e.handleKey(keyWord(.arrowRight))
        let afterFirst = e.cursor
        #expect(afterFirst == 5 || afterFirst == 8, "got \(afterFirst)")
        _ = e.handleKey(keyWord(.arrowRight))
        #expect(e.cursor == 15 || e.cursor == 16, "got \(e.cursor)")

        var e2 = TextEdit("### Heading").withConcealed([0..<4])
        e2.setLineHomeEnd(true)
        e2.setCaret(11)
        _ = e2.handleKey(key(.home))
        #expect(e2.cursor == 4)
        _ = e2.handleKey(key(.text("My ")))
        #expect(e2.text == "### My Heading")
    }

    @Test("Backspace and Delete at concealed boundaries are atomic and undoable")
    func backspaceAndDeleteAtConcealedBoundariesAreAtomicAndUndoable() {
        var e = TextEdit("a**b**c").withConcealed([1..<3, 4..<6])
        e.setCaret(3)
        _ = e.handleKey(key(.backspace))
        #expect(e.text == "ab**c")
        #expect(e.cursor == 1)
        e.undo()
        #expect(e.text == "a**b**c")

        e.setConcealed([1..<3, 4..<6])
        e.setCaret(1)
        _ = e.handleKey(key(.delete))
        #expect(e.text == "ab**c")
        #expect(e.cursor == 1)
    }

    @Test("copy and Shift selection preserve the full model text")
    func copyAndShiftSelectionPreserveFullModelText() {
        var e = TextEdit("a**bold**c").withConcealed([1..<3, 7..<9])
        e.setCaret(0)
        for _ in 0..<6 { _ = e.handleKey(keyShift(.arrowRight)) }
        #expect(e.selectedUTF8Range == 0..<10)
        #expect(e.selectedText == "a**bold**c")
        #expect(e.selectedAll() == "a**bold**c")
        #expect(e.copy() == "a**bold**c")
    }

    @Test("IME preedit shifts concealed ranges and spans")
    func imePreeditShiftsConcealedRangesAndSpans() {
        var e = TextEdit("**bold** end").withConcealed([0..<2, 6..<8])
        e.setCaret(8)
        _ = e.applyIme(.preedit("日本", cursorUTF8: 0..<6, clauses: []))
        let (shown, pre) = e.display()
        #expect(shown == "bold日本 end")
        #expect(pre == 4..<10)
        #expect(e.displayPreeditStart() == 4)
        #expect(e.mapRangeToDisplay(0, 12) == [0..<4, 10..<14])
        #expect(e.mapRangeToDisplay(0, 2) == [])
    }

    @Test("folded lines omit hidden newlines and keep visible blocks")
    func foldedLinesOmitHiddenNewlinesAndKeepVisibleBlocks() {
        let src = "fn f() {\n    body\n}\ntail"
        let foldStart = "fn f() {\n".utf8.count
        let foldEnd = "fn f() {\n    body\n}\n".utf8.count
        var e = TextEdit(src)
        // Upstream uses `Block::Heading(1)` for the first line; `.quote` exercises the same
        // per-line mapping.
        e.blocks = [.quote, .code, .code, .paragraph]
        e.setConcealed([foldStart..<foldEnd])
        #expect(e.display().text == "fn f() {\ntail")
        #expect(e.richDisplaySpecs().blocks == [.quote, .paragraph])

        let tailStart = e.modelIndex("fn f() {\n".utf8.count)
        #expect(tailStart == foldEnd)
        e.setCaret(tailStart)
        _ = e.handleKey(key(.text("!")))
        #expect(e.text == "fn f() {\n    body\n}\n!tail")
        #expect(e.display().text == "fn f() {\n!tail")
        e.undo()
        e.clearConcealed()
        #expect(e.text == src)
        #expect(e.display().text == src)
    }

    @Test("secure field clears concealed ranges; equality tracks concealed changes")
    func secureFieldClearsConcealedAndHashTracksConcealedChanges() {
        var e = TextEdit("**hi**")
        let e0 = e
        e.setConcealed([0..<2, 4..<6])
        #expect(e != e0, "changing concealed ranges must invalidate TextEdit equality")
        e.isSecure = true
        #expect(e.concealed.isEmpty)
        e.setConcealed([0..<2])
        #expect(e.concealed.isEmpty)
    }

    @Test("replacement canonicalize keeps touching entries and drops overlapping ones")
    func replacementCanonicalizeKeepsTouchingAndDropsOverlapping() {
        var e = TextEdit(#"\x0d\x0a"#)
        e.setReplacements([
            (4..<8, "LF"),
            (0..<4, "CR"),
            (2..<6, "OVERLAP"),
            (5..<5, "EMPTY"),
        ])
        #expect(reps(e) == [rep(0..<4, "CR"), rep(4..<8, "LF")])
        #expect(e.display().text == "CRLF")
        let map = e.displayMap()
        #expect(map.spans.count == 2)
        #expect(map.spans[0].isReplacement)
        #expect(map.spans[1].isReplacement)
        #expect(map.spans[0] == DisplaySpan(model: 0..<4, display: 0..<2))
        #expect(map.spans[1] == DisplaySpan(model: 4..<8, display: 2..<4))
        #expect(map.displayLen == 4)
        #expect(map.replacementAtDisplay(0) == 0..<4)
        #expect(map.replacementAtDisplay(1) == 0..<4)
        #expect(map.replacementAtDisplay(2) == 4..<8)
        #expect(map.replacementAtDisplay(3) == 4..<8)
        #expect(map.replacementAtDisplay(4) == nil)
    }

    @Test("replacement mapRange styles replacement text and nearest snaps to edges")
    func replacementMapRangeStylesReplacementTextAndNearestSnapsToEdges() {
        let e = TextEdit(#"a\x00b"#).withReplacements([(1..<5, "NUL")])
        #expect(e.display().text == "aNULb")
        let map = e.displayMap()
        #expect(map.displayLen == 5)
        #expect(map.mapRange(1, 5) == [1..<4])
        #expect(map.mapRange(0, 6) == [0..<5])
        #expect(map.mapRange(2, 4) == [1..<4])
        #expect(map.mapRange(0, 1) == [0..<1])
        #expect(map.mapRange(5, 6) == [4..<5])

        #expect(e.modelIndexNearest(1) == 1)
        #expect(e.modelIndexNearest(2) == 1)
        #expect(e.modelIndexNearest(3) == 5)
        #expect(e.modelIndexNearest(4) == 5)
        #expect(e.modelIndexNearest(5) == 6)

        #expect(map.displayToModelStepping(2, forward: true) == 5)
        #expect(map.displayToModelStepping(3, forward: false) == 1)
    }

    @Test("replacement caret stepping is atomic for single and touching replacements")
    func replacementCaretSteppingIsAtomicForSingleAndTouchingReplacements() {
        var e = TextEdit(#"a\x00b"#).withReplacements([(1..<5, "→")])
        #expect(e.display().text == "a→b")
        e.setCaret(0)
        var forward = [e.cursor]
        for _ in 0..<4 {
            _ = e.handleKey(key(.arrowRight))
            forward.append(e.cursor)
        }
        #expect(forward == [0, 1, 5, 6, 6])
        var backward = [e.cursor]
        for _ in 0..<4 {
            _ = e.handleKey(key(.arrowLeft))
            backward.append(e.cursor)
        }
        #expect(backward == [6, 5, 1, 0, 0])

        var crlf = TextEdit(#"\x0d\x0a"#).withReplacements([(0..<4, "CR"), (4..<8, "LF")])
        crlf.setCaret(0)
        _ = crlf.handleKey(key(.arrowRight))
        #expect(crlf.cursor == 4, "Right from 0 crosses CR atomically to 4")
        _ = crlf.handleKey(key(.arrowRight))
        #expect(crlf.cursor == 8, "Right from 4 crosses LF atomically to 8")
        _ = crlf.handleKey(key(.arrowLeft))
        #expect(crlf.cursor == 4, "Left from 8 crosses LF atomically to 4")
        _ = crlf.handleKey(key(.arrowLeft))
        #expect(crlf.cursor == 0, "Left from 4 crosses CR atomically to 0")

        crlf.setCaret(1)
        #expect(crlf.cursor == 0)
        crlf.setCaret(3)
        #expect(crlf.cursor == 4)
    }

    @Test("replacement Backspace, Delete, typing and copy preserve model bytes")
    func replacementBackspaceDeleteTypingAndCopyPreserveModelBytes() {
        var e = TextEdit(#"a\x00b"#).withReplacements([(1..<5, "NUL")])
        e.setCaret(1)
        _ = e.handleKey(keyShift(.arrowRight))
        #expect(e.selectedUTF8Range == 1..<5)
        let shownSel = e.displaySelectionRange(1, 5)
        #expect(shownSel.0 == 1 && shownSel.1 == 4)
        #expect(e.copy() == #"\x00"#)

        e.setCaret(5)
        _ = e.handleKey(key(.text("!")))
        #expect(e.text == #"a\x00!b"#)
        #expect(reps(e) == [rep(1..<5, "NUL")])
        #expect(e.display().text == "aNUL!b")

        e.setCaret(1)
        _ = e.handleKey(key(.text("z")))
        #expect(e.text == #"az\x00!b"#)
        #expect(reps(e) == [rep(2..<6, "NUL")])
        #expect(e.display().text == "azNUL!b")

        e.setCaret(6)
        _ = e.handleKey(key(.backspace))
        #expect(e.text == "az!b")
        #expect(e.replacements.isEmpty)
        e.undo()
        #expect(e.text == #"az\x00!b"#)

        e.setReplacements([(2..<6, "NUL")])
        e.setCaret(2)
        _ = e.handleKey(key(.delete))
        #expect(e.text == "az!b")
    }

    @Test("concealed and replacement ranges compose cleanly")
    func concealedAndReplacementRangesComposeCleanly() {
        var e = TextEdit(#"**\x00**"#)
            .withConcealed([0..<2, 6..<8])
            .withReplacements([(2..<6, "NUL")])
        #expect(e.display().text == "NUL")
        #expect(e.displayMap().displayLen == 3)
        #expect(e.displayIndex(forUTF8Offset: 0) == 0)
        #expect(e.displayIndex(forUTF8Offset: 2) == 0)
        #expect(e.displayIndex(forUTF8Offset: 6) == 3)
        #expect(e.displayIndex(forUTF8Offset: 8) == 3)

        e.setCaret(2)
        _ = e.handleKey(key(.arrowRight))
        #expect(e.cursor == 8)
        _ = e.handleKey(key(.arrowLeft))
        #expect(e.cursor == 2)

        e.setSelection(anchor: 0, focus: 8)
        #expect(e.copy() == #"**\x00**"#)

        // Overlap precedence: concealing a folded block hides any replacement inside it.
        let folded = TextEdit("line0\n\\x00\nline2")
            .withConcealed([6..<11])
            .withReplacements([(6..<10, "NUL")])
        #expect(folded.display().text == "line0\nline2")
        #expect(folded.displayMap().displayLen == folded.display().text.utf8.count)
    }

    @Test("replacement with IME preedit, word motion, equality and byte order")
    func replacementImePreeditAndWordMotionAndHashAndByteOrder() {
        var e = TextEdit(#"hi \x00 ok"#).withReplacements([(3..<7, "[img]")])
        #expect(e.display().text == "hi [img] ok")
        e.setCaret(0)
        var wordStops = [e.cursor]
        for _ in 0..<5 {
            _ = e.handleKey(keyWord(.arrowRight))
            if wordStops.last != e.cursor { wordStops.append(e.cursor) }
        }
        #expect(wordStops.contains(7) || wordStops.contains(3), "word motion stops at replacement boundaries: \(wordStops)")
        #expect(wordStops.last == e.text.utf8.count)

        e.setCaret(0)
        _ = e.applyIme(.preedit("日本語", cursorUTF8: 0..<9, clauses: []))
        let (disp, pre) = e.display()
        #expect(disp == "日本語hi [img] ok")
        #expect(pre == 0..<9)
        #expect(e.displayMap().displayLen == disp.utf8.count)
        #expect(e.mapRangeToDisplay(3, 7) == [12..<17])

        let plain = TextEdit(#"a\x00b"#)
        let withRep = plain.withReplacements([(1..<5, "NUL")])
        #expect(plain != withRep)
        let withBO = plain.byteOrder(true)
        #expect(withBO.isByteOrder)
        #expect(plain != withBO)
        var sec = withRep
        sec.isSecure = true
        #expect(sec.replacements.isEmpty)
        sec.setReplacements([(1..<5, "NUL")])
        #expect(sec.replacements.isEmpty)
    }

    @Test("undo and redo rebase an untouched replacement after insertion before it")
    func undoAndRedoRebaseUntouchedReplacementAfterInsertionBefore() {
        var edit = TextEdit("abcdef").withReplacements([(2..<4, "XX")])
        #expect(edit.display().text == "abXXef")
        edit.setCaret(0)
        edit.insert("z")
        #expect(edit.text == "zabcdef")
        #expect(edit.display().text == "zabXXef")
        #expect(reps(edit) == [rep(3..<5, "XX")])

        edit.undo()
        #expect(edit.text == "abcdef")
        #expect(edit.display().text == "abXXef")
        #expect(reps(edit) == [rep(2..<4, "XX")])

        edit.redo()
        #expect(edit.text == "zabcdef")
        #expect(edit.display().text == "zabXXef")
        #expect(reps(edit) == [rep(3..<5, "XX")])

        // Coalesced typing before the replacement undoes and redoes as one step.
        edit.undo()
        edit.setCaret(0)
        _ = edit.handleKey(key(.text("1")))
        _ = edit.handleKey(key(.text("2")))
        #expect(edit.text == "12abcdef")
        #expect(reps(edit) == [rep(4..<6, "XX")])
        edit.undo()
        #expect(edit.text == "abcdef")
        #expect(edit.display().text == "abXXef")
        #expect(reps(edit) == [rep(2..<4, "XX")])
        edit.redo()
        #expect(edit.text == "12abcdef")
        #expect(edit.display().text == "12abXXef")
        #expect(reps(edit) == [rep(4..<6, "XX")])
    }

    @Test("undo and redo rebase adjacent, touching and overlapping replacements")
    func undoAndRedoRebaseAdjacentTouchingAndOverlappingReplacements() {
        var e = TextEdit("abcdef").withReplacements([(2..<4, "XX")])
        e.setCaret(2)
        e.insert("z")
        #expect(e.text == "abzcdef")
        #expect(reps(e) == [rep(3..<5, "XX")])
        e.undo()
        #expect(e.text == "abcdef")
        #expect(reps(e) == [rep(2..<4, "XX")])
        #expect(e.display().text == "abXXef")
        e.redo()
        #expect(e.text == "abzcdef")
        #expect(reps(e) == [rep(3..<5, "XX")])

        e.undo()
        e.setCaret(4)
        e.insert("!")
        #expect(e.text == "abcd!ef")
        #expect(reps(e) == [rep(2..<4, "XX")])
        e.undo()
        #expect(e.text == "abcdef")
        #expect(reps(e) == [rep(2..<4, "XX")])
        e.redo()
        #expect(e.text == "abcd!ef")
        #expect(reps(e) == [rep(2..<4, "XX")])

        e.undo()
        e.setSelection(anchor: 0, focus: 2)
        _ = e.handleKey(key(.backspace))
        #expect(e.text == "cdef")
        #expect(reps(e) == [rep(0..<2, "XX")])
        e.undo()
        #expect(e.text == "abcdef")
        #expect(reps(e) == [rep(2..<4, "XX")])
        #expect(e.display().text == "abXXef")

        var t = TextEdit("abCDEFg").withReplacements([(2..<4, "CR"), (4..<6, "LF")])
        t.setCaret(4)
        t.insert("_")
        #expect(t.display().text == "abCR_LFg")
        #expect(reps(t) == [rep(2..<4, "CR"), rep(5..<7, "LF")])
        t.undo()
        #expect(t.display().text == "abCRLFg")
        #expect(reps(t) == [rep(2..<4, "CR"), rep(4..<6, "LF")])
        t.redo()
        #expect(t.display().text == "abCR_LFg")
        #expect(reps(t) == [rep(2..<4, "CR"), rep(5..<7, "LF")])

        // A replacement added over newly inserted bytes drops when that insertion is undone.
        var ov = TextEdit("abef")
        ov.setCaret(2)
        ov.insert("cd")
        ov.setReplacements([(2..<4, "XX")])
        #expect(ov.display().text == "abXXef")
        ov.undo()
        #expect(ov.text == "abef")
        #expect(ov.replacements.isEmpty)
        #expect(ov.display().text == "abef")
    }

    @Test("undo and redo rebase concealed ranges over UTF-8 and secondary carets")
    func undoAndRedoRebaseConcealedUtf8AndSecondaryCarets() {
        var e = TextEdit("hé**ok**🙂").withConcealed([3..<5, 7..<9])
        #expect(e.display().text == "héok🙂")
        e.setCaret(0)
        e.insert("日本")
        #expect(e.concealed == [9..<11, 13..<15])
        #expect(e.display().text == "日本héok🙂")
        e.undo()
        #expect(e.text == "hé**ok**🙂")
        #expect(e.concealed == [3..<5, 7..<9])
        #expect(e.display().text == "héok🙂")
        e.redo()
        #expect(e.concealed == [9..<11, 13..<15])
        #expect(e.display().text == "日本héok🙂")

        var split = TextEdit("a**b**c").withConcealed([1..<3, 4..<6])
        split.setSelection(anchor: 3, focus: 4)
        _ = split.handleKey(key(.backspace))
        #expect(split.text == "a****c")
        #expect(split.concealed == [1..<5])
        #expect(split.display().text == "ac")
        split.undo()
        #expect(split.text == "a**b**c")
        #expect(split.concealed == [1..<3, 4..<6])
        #expect(split.display().text == "abc")

        var mc = TextEdit("abcdef").withReplacements([(2..<4, "XX")])
        mc.setCaret(0)
        mc.addCaret(4)
        mc.insert("z")
        #expect(mc.text == "zabcdzef")
        #expect(reps(mc) == [rep(3..<5, "XX")])
        mc.undo()
        #expect(mc.text == "abcdef")
        #expect(reps(mc) == [rep(2..<4, "XX")])
        #expect(mc.carets() == [Caret.caret(0), Caret.caret(4)])
        mc.redo()
        #expect(mc.text == "zabcdzef")
        #expect(reps(mc) == [rep(3..<5, "XX")])
    }

    @Test("lineOfByte, lineRange and isComposing")
    func lineAccessorsAndComposing() {
        var e = TextEdit("ab\ncd")
        #expect(e.lineOfByte(4) == 1)
        #expect(e.lineRange(1) == 3..<5)
        #expect(!e.isComposing)
        _ = e.applyIme(.preedit("x", cursorUTF8: nil, clauses: []))
        #expect(e.isComposing)
    }

    @Test("undo and redo rebase across undo groups, newlines and multi-caret typing")
    func undoAndRedoRebaseAcrossUndoGroupNewlineAndMultiCaret() {
        var g1 = TextEdit("abcdef").withReplacements([(2..<4, "XX")])
        g1.undoGroup { e in
            e.setCaret(2)
            e.insert("c")
        }
        #expect(g1.text == "abccdef")
        #expect(reps(g1) == [rep(3..<5, "XX")])
        g1.undo()
        #expect(g1.text == "abcdef")
        #expect(reps(g1) == [rep(2..<4, "XX")])
        #expect(g1.display().text == "abXXef")
        g1.redo()
        #expect(g1.text == "abccdef")
        #expect(reps(g1) == [rep(3..<5, "XX")])
        #expect(g1.display().text == "abcXXef")

        var g2 = TextEdit("abcdef").withReplacements([(2..<4, "XX")])
        g2.undoGroup { e in
            e.setCaret(0)
            e.insert("1")
            e.setCaret(7)
            e.insert("2")
        }
        #expect(g2.text == "1abcdef2")
        #expect(reps(g2) == [rep(3..<5, "XX")])
        g2.undo()
        #expect(g2.text == "abcdef")
        #expect(reps(g2) == [rep(2..<4, "XX")])
        g2.redo()
        #expect(g2.text == "1abcdef2")
        #expect(reps(g2) == [rep(3..<5, "XX")])

        var nl = TextEdit("a\nb\nc").withConcealed([1..<4])
        nl.setCaret(1)
        _ = nl.handleKey(keyShift(.enter))
        #expect(nl.text == "a\n\nb\nc")
        #expect(nl.concealed == [2..<5])
        nl.undo()
        #expect(nl.text == "a\nb\nc")
        #expect(nl.concealed == [1..<4])
        nl.redo()
        #expect(nl.text == "a\n\nb\nc")
        #expect(nl.concealed == [2..<5])

        var m = TextEdit("a_cd_b").withReplacements([(2..<4, "XX")])
        m.setCaret(0)
        m.addCaret(6)
        _ = m.handleKey(key(.text("1")))
        _ = m.handleKey(key(.text("2")))
        #expect(m.text == "12a_cd_b12")
        #expect(reps(m) == [rep(4..<6, "XX")])
        m.undo()
        #expect(m.text == "a_cd_b")
        #expect(reps(m) == [rep(2..<4, "XX")])
        m.redo()
        #expect(m.text == "12a_cd_b12")
        #expect(reps(m) == [rep(4..<6, "XX")])
    }
}
