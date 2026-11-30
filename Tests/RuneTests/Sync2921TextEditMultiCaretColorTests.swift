import Foundation
import Testing
@testable import Rune

@Suite("Sync2921TextEdit: Multi-Caret, HTML Color, ReadOnly, LineHomeEnd, MediaKey & Chords")
struct Sync2921TextEditMultiCaretColorTests {

    // MARK: - 1. Multi-Caret Editing (`crates/rune-edit/src/edit/multi.rs`)

    @Test("Multi-caret add, normalize/merge overlaps, insert, backspace, delete, escape, undo/redo")
    func multiCaretEditingLifecycle() {
        var ed = TextEdit("foo bar foo baz foo")
        ed.setSelectionRaw(anchor: 0, cursor: 3) // "foo"
        #expect(!ed.hasExtraCarets)
        #expect(ed.carets().count == 1)

        // Add next occurrence twice -> selects all 3 "foo"s.
        let added1 = ed.addNextOccurrence()
        let added2 = ed.addNextOccurrence()
        let added3 = ed.addNextOccurrence()
        #expect(added1)
        #expect(added2)
        #expect(!added3) // no 4th occurrence
        #expect(ed.hasExtraCarets)
        #expect(ed.carets().count == 3)
        #expect(ed.selectedAll() == "foo\nfoo\nfoo")

        // Typing replaces every caret simultaneously!
        ed.insert("QUX")
        #expect(ed.text == "QUX bar QUX baz QUX")
        #expect(ed.carets().count == 3)
        #expect(ed.carets().allSatisfy { $0.isEmpty })

        // Backspace deletes one character before each caret.
        _ = ed.handleKey(KeyEvent(key: .backspace, mods: .none))
        #expect(ed.text == "QU bar QU baz QU")
        #expect(ed.carets().count == 3)

        // Undo restores the multi-caret snapshot cleanly.
        let undone = ed.undo()
        #expect(undone)
        #expect(ed.text == "QUX bar QUX baz QUX")
        #expect(ed.carets().count == 3)

        // Escape collapses back to primary caret.
        let outcome = ed.handleKey(KeyEvent(key: .escape, mods: .none))
        #expect(outcome != .ignored)
        #expect(!ed.hasExtraCarets)
        #expect(ed.carets().count == 1)
    }

    @Test("Multi-caret vertical addCaretAbove/Below and line-split paste")
    func multiCaretVerticalAndPaste() {
        var ed = TextEdit("aaa\nbbb\nccc")
        ed.setCursor(utf8Offset: 1)
        let down1 = ed.addCaretBelow()
        let down2 = ed.addCaretBelow()
        let down3 = ed.addCaretBelow()
        #expect(down1)
        #expect(down2)
        #expect(!down3)
        #expect(ed.carets().count == 3)

        // 3 lines pasted across 3 carets distributes one line per caret!
        ed.paste("1\n2\n3")
        #expect(ed.text == "a1aa\nb2bb\nc3cc")

        // Secure field clears extra carets and redacts cursor/anchor in debugDescription.
        var sec = TextEdit("secret123")
        sec.isSecure = true
        sec.setCursor(utf8Offset: 2)
        sec.addCaret(5)
        #expect(!sec.hasExtraCarets)
        let dbg = String(reflecting: sec)
        #expect(!dbg.contains("secret123"))
        #expect(dbg.contains("redacted"))
    }

    // MARK: - 2. HTML Color Marks & CSS Color Parser (`html/color.rs`, `rich.rs`)

    @Test("HTMLColor CSS parser handles hex 3/4/6/8, rgb/rgba, hsl/hsla, !important, named colors, font color")
    func htmlColorParsing() {
        #expect(HTMLColor.normalizeHex("#f0a") == "#ff00aa")
        #expect(HTMLColor.normalizeHex("#AABBCC") == "#aabbcc")
        #expect(HTMLColor.normalizeHex("red") == nil)

        #expect(HTMLColor.parseCSSColor("#09c") == "#0099cc")
        #expect(HTMLColor.parseCSSColor("#112233") == "#112233")
        #expect(HTMLColor.parseCSSColor("#112233ff") == "#112233")
        #expect(HTMLColor.parseCSSColor("#11223300") == nil) // transparent
        #expect(HTMLColor.parseCSSColor("rgb(255, 128, 0)") == "#ff8000")
        #expect(HTMLColor.parseCSSColor("rgba(0 128 255 / 50%)") == "#0080ff")
        #expect(HTMLColor.parseCSSColor("rgba(0, 0, 0, 0)") == nil)
        #expect(HTMLColor.parseCSSColor("hsl(120, 100%, 50%)") == "#00ff00")
        #expect(HTMLColor.parseCSSColor("hsl(240 100% 50% / 1) !important") == "#0000ff")
        #expect(HTMLColor.parseCSSColor("rebeccapurple") == "#663399")
        #expect(HTMLColor.parseCSSColor("cornflowerblue") == "#6495ed")
        #expect(HTMLColor.parseCSSColor("transparent") == nil)
        #expect(HTMLColor.parseFontColor("FF00AA") == "#ff00aa")
        #expect(HTMLColor.parseFontColor("crimson") == "#dc143c")
    }

    @Test("Rich text color marks: opt-in allowColor, setColor, activeColor, HTML round-trip, AllowMask")
    func richColorMarksAndHTML() {
        let html = #"<p>Hello <span style="color: rgb(255, 0, 0)"><b>red</b></span> <font color="00ff00">green</font></p>"#

        // Default fromHTML strips color marks unless opted in.
        let stripped = TextEdit.fromHTML(html)
        #expect(stripped.text == "Hello red green")
        #expect(!stripped.richMarks.contains(where: { if case .color = $0.mark { return true }; return false }))

        // fromHTMLWithColor enables color marks and preserves normalized hex.
        var colored = TextEdit.fromHTMLWithColor(html)
        #expect(colored.allowColor)
        colored.setSelectionRaw(anchor: 6, cursor: 9) // "red"
        #expect(colored.activeColor == "#ff0000")
        colored.setSelectionRaw(anchor: 10, cursor: 15) // "green"
        #expect(colored.activeColor == "#00ff00")

        // HTML serialization emits <span style="color:#rrggbb">.
        let outHTML = colored.toHTML()
        #expect(outHTML.contains(#"style="color:#ff0000""#))
        #expect(outHTML.contains(#"style="color:#00ff00""#))

        // setColor(nil) clears color over selection; setColor("#123456") applies it.
        colored.setColor("#123456")
        #expect(colored.activeColor == "#123456")
        colored.setColor(nil)
        #expect(colored.activeColor == nil)

        // AllowMask defaults exclude color; AllowMask.all includes it.
        #expect(!RichMark.AllowMask.default.contains(.color))
        #expect(RichMark.AllowMask.all.contains(.color))
    }

    // MARK: - 3. lineHomeEnd, keyInReadOnly, MediaKey, Command Chords, selectedWithPills

    @Test("lineHomeEnd, handleKeyReadOnly, MediaKey, isCommandChordOn/editCommandOn, selectedWithPills")
    func editErgonomicsAndChords() {
        // lineHomeEnd on macOS: Home/End jump to line start/end instead of document start/end.
        var ed = TextEdit("first line\nsecond line").withLineHomeEnd(true)
        ed.setCursor(utf8Offset: 15) // inside "second line"
        _ = ed.handleKey(KeyEvent(key: .home, mods: .none))
        #expect(ed.cursor == 11)
        _ = ed.handleKey(KeyEvent(key: .end, mods: .none))
        #expect(ed.cursor == ed.text.utf8.count)

        // handleKeyReadOnly allows navigation & Copy, rejects mutations.
        var ro = TextEdit("readonly text")
        ro.setSelectionRaw(anchor: 0, cursor: 8)
        let copyMods: Mods = KeyPlatform.current == .mac ? Mods(cmd: true) : Mods(ctrl: true)
        let copyOut = ro.handleKeyReadOnly(KeyEvent(key: .command("c"), mods: copyMods))
        #expect(copyOut == .copy("readonly"))
        let typeOut = ro.handleKeyReadOnly(KeyEvent(key: .text("x"), mods: .none))
        #expect(typeOut == .ignored)
        #expect(ro.text == "readonly text")

        // MediaKey W3C round-trip.
        #expect(MediaKey.fromKeyName("MediaPlayPause") == .playPause)
        #expect(MediaKey.next.w3cKeyName == "MediaTrackNext")
        #expect(MediaKey.fromKeyName("UnknownKey") == nil)

        // Command chords & AltGr XOR rule off macOS + Shift+Insert paste.
        let altF = KeyEvent(key: .text("f"), mods: Mods(alt: true))
        #expect(altF.isCommandChordOn(.linux))
        #expect(!altF.isCommandChordOn(.mac))
        let altGr = KeyEvent(key: .text("€"), mods: Mods(ctrl: true, alt: true))
        #expect(!altGr.isCommandChordOn(.windows))
        #expect(TextEdit.isNonAppleAltGrText(altGr, on: .windows))
        #expect(TextEdit.isNonAppleAltGrText(altGr, on: .linux))
        #expect(!TextEdit.isNonAppleAltGrText(altGr, on: .mac))
        #expect(!TextEdit.isNonAppleAltGrText(KeyEvent(key: .arrowLeft, mods: Mods(ctrl: true, alt: true)), on: .linux))
        #expect(!TextEdit.isNonAppleAltGrText(KeyEvent(key: .text("€"), mods: Mods(ctrl: true, alt: true, cmd: true)), on: .linux))
        let shiftInsert = KeyEvent(key: .insert, mods: Mods(shift: true))
        #expect(shiftInsert.editCommandOn(.linux) == "v")
        #expect(shiftInsert.editCommandOn(.mac) == nil)

        // selectedWithPills substitutes custom pill representation.
        var pilled = TextEdit("hi @alice!").rich()
        pilled.setSelectionRaw(anchor: 3, cursor: 9)
        pilled.setMark(.pill("u_42"))
        pilled.selectAll()
        let expanded = pilled.selectedWithPills { id in "<\(id)>" }
        #expect(expanded == "hi <u_42>!")

        // ClipboardContent.hasOwnPills.
        var clip = ClipboardContent("hi @alice")
        #expect(!clip.hasOwnPills)
        clip.hasOwnPills = true
        #expect(clip.hasOwnPills)
    }
}
