import Foundation
import Testing
@testable import Rune

@Suite("Primary visual caret stops")
struct PrimaryCaretStopsTests {
    private func verifyWalk(_ shaped: ShapedText, using system: TextSystem, scale: Float) throws {
        let left = [0, 2, 4, 3, 5]
        for right in [false, true] {
            let walk = right ? Array(left.reversed()) : left
            for (current, expected) in zip(walk, walk.dropFirst()) {
                let next = try #require(system.visualStep(in: shaped, at: current, right: right))
                #expect(next == TextCursorMove(utf8Offset: expected))
                let x = system.primaryCaretRect(in: shaped, at: current, pixelScale: scale).x
                let to = system.primaryCaretRect(in: shaped, at: next.utf8Offset, pixelScale: scale).x
                #expect(right ? to > x + 0.25 : to < x - 0.25)
            }
            let end = try #require(walk.last)
            #expect(system.visualStep(in: shaped, at: end, right: right) == nil)
        }
    }

    @Test func visualStopsResolveOppositeTerminalRun() throws {
        var shaped = ShapedText(size: Vec2(44, 16), lineCount: 1, lineHeight: 16,
                                glyphs: [], underlines: [], backgrounds: [],
                                portableLines: [(0, "و123", 0, 4, [40, 40, 0, 10, 20, 30])])
        shaped.portableBidiCells[0] = [
            .init(range: 2..<3, left: 0, width: 10, rtl: false, space: false),
            .init(range: 3..<4, left: 10, width: 10, rtl: false, space: false),
            .init(range: 4..<5, left: 20, width: 10, rtl: false, space: false),
            .init(range: 0..<2, left: 30, width: 10, rtl: true, space: false),
        ]
        let system = TextSystem()
        try verifyWalk(shaped, using: system, scale: 1)
        #expect(system.primaryCaretRect(in: shaped, at: 1, pixelScale: 1).x == 44)
        #expect(system.primaryCaretRect(in: shaped, at: 5, pixelScale: 1).x == 4)
        #expect(system.visualStep(in: shaped, at: 1, right: false)?.utf8Offset == 2)
        // Primary movement leaves native dual-carets available at the same boundary.
        #expect(system.caretRect(in: shaped, utf8Offset: 2, affinity: .upstream, pixelScale: 1).x == 34)
        #expect(system.caretRect(in: shaped, utf8Offset: 2, affinity: .downstream, pixelScale: 1).x == 4)
    }

    #if canImport(CoreText) || os(Linux) || os(Windows)
    @Test func nativeWalkIsStrictlyMonotonicInBothDirections() throws {
        let system = TextSystem()
        let shaped = system.shape(text: "و123", style: TextStyle(size: 15),
                                  maxWidth: 400, pixelScale: 2, emitGlyphs: false)
        try verifyWalk(shaped, using: system, scale: 2)
        let y = shaped.lineHeight * 0.5
        #expect(system.hitTestUTF8Offset(in: shaped, localX: -10, localY: y, pixelScale: 2) == 5)
        #expect(system.hitTestUTF8Offset(in: shaped, localX: 410, localY: y, pixelScale: 2) == 0)
        var edit = TextEdit("و123")
        edit.setCursor(utf8Offset: 0)
        for expected in [2, 4, 3, 5] {
            _ = edit.handleKey(KeyEvent(key: .arrowLeft), layout: shaped)
            #expect(edit.cursor == expected)
        }
        for expected in [3, 4, 2, 0] {
            _ = edit.handleKey(KeyEvent(key: .arrowRight), layout: shaped)
            #expect(edit.cursor == expected)
        }
    }
    #endif

    @Test func wordBoundariesSpacesAndLineOffsets() {
        let system = TextSystem()
        let shaped = system.shapePortable(text: "🌶\ntwo\u{A0}dogs!", style: TextStyle(size: 14),
                                          maxWidth: nil, pixelScale: 1, emitGlyphs: false)
        #expect(system.visualStep(in: shaped, at: 5, right: true, word: true)?.utf8Offset == 8)
        #expect(system.spaceAhead(in: shaped, at: 8, right: true))
        #expect(!system.spaceAhead(in: shaped, at: 10, right: false))
        #expect(system.visualStep(in: shaped, at: 8, right: true, word: true)?.utf8Offset == 14)
        #expect(system.visualStep(in: shaped, at: 14, right: false, word: true)?.utf8Offset == 10)
        #expect(system.visualStep(in: shaped, at: 10, right: false, word: true)?.utf8Offset == 5)
        #expect(system.visualStep(in: shaped, at: 4, right: true) == nil)
        #expect(system.visualStep(in: shaped, at: 5, right: false) == nil)
    }

    @Test func retainSoftWrapSideAndSkipHardBreakClusters() {
        let system = TextSystem()
        let shaped = system.shapePortable(text: "éé\r\nx", style: TextStyle(size: 16, wrap: .wrap, wrapAnywhere: true),
                                          maxWidth: 1, pixelScale: 2, emitGlyphs: false)
        #expect(system.visualStep(in: shaped, at: 1, right: true) ==
                TextCursorMove(utf8Offset: 2, affinity: .upstream))
        #expect(system.visualStep(in: shaped, at: 2, side: .upstream, right: true) == nil)
        #expect(system.visualStep(in: shaped, at: 2, side: .downstream, right: true) ==
                TextCursorMove(utf8Offset: 4))
        #expect(system.visualStep(in: shaped, at: 4, right: true) == nil)
        #expect(system.visualStep(in: shaped, at: 5, right: true) == nil)
        #expect(system.visualStep(in: shaped, at: 6, right: true)?.utf8Offset == 7)
    }
}
