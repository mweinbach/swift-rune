#if !RuneKitCoreOnly || RuneKitAnsiLog
import Rune
import RuneKit
import Testing

@Suite struct AnsiLogTests {
    @Test func plainLinesAndBlankLinesHaveNoStyleStorage() {
        func isSendable<T: Sendable>(_: T.Type) {}
        isSendable(AnsiLog.self)
        isSendable(AnsiLine.self)
        isSendable(AnsiPalette.self)
        let sample = "alpha\nbeta\n\ngamma\n"
        let log = AnsiLog.parse(sample)
        #expect(log.lineCount == 4)
        #expect(log.hasTrailingNewline)
        #expect(log.plainText() == sample)
        #expect(log.lines.allSatisfy { $0.isPlain && $0.runs.capacity == 0 })
    }

    @Test func incrementalChunksIncludeUTF8ControlSequenceAndCarriageReturnBoundaries() {
        let sample = "\u{1b}[1;32mPASS\u{1b}[0m café "
            + "\u{1b}[38;5;196m256-red\u{1b}[39m "
            + "\u{1b}[38;2;12;180;255;48;2;10;20;30mrgb\u{1b}[0m\r\n"
            + "\u{1b}[3;4;9;53mdecor\u{1b}[23;24;29;55m plain\n"
            + "\u{1b}[4:2;58:2::255:128:0mdbl\u{1b}[0m "
            + "\u{1b}]8;;https://example.com/path?a=1&b=2\u{7}click\u{1b}]8;;\u{7} "
            + "\u{1b}]8;;https://example.org\u{1b}\\st-link\u{1b}]8;;\u{1b}\\\n"
            + "progress 10%\rprogress 50%\r\u{1b}[36mdone!\u{1b}[0m\r\n"
            + "\u{1b}[31mcross-line\nstill-red\u{1b}[0m tail 😀\n"
            + "trailing \u{1b}[33myellow \u{1b}[38;5;"
        let single = AnsiLog(sample)
        func check(_ log: AnsiLog) {
            #expect(log.plainText() == single.plainText())
            #expect(log.map(\.runs) == single.map(\.runs))
            #expect(log.hasTrailingNewline == single.hasTrailingNewline)
            #expect(!log.hasPendingEscape)
        }
        for index in sample.unicodeScalars.indices {
            var log = AnsiLog()
            log.push(String(sample[..<index]))
            log.push(String(sample[index...]))
            log.finish()
            check(log)
        }
        var bytes = AnsiLog()
        for byte in sample.utf8 { bytes.pushBytes([byte]) }
        bytes.finish()
        check(bytes)
    }

    @Test func replacementCharactersAreIndependentOfChunking() {
        let bytes: [UInt8] = [111, 107, 32, 0xe2, 0x82, 97, 32, 0xff, 32, 0xf0, 0x9f, 0x98, 0x80, 32, 0xe2, 0x82]
        let single = AnsiLog.parseBytes(bytes)
        #expect(single.plainText() == "ok \u{fffd}a \u{fffd} 😀 \u{fffd}")
        for split in 0...bytes.count {
            var log = AnsiLog()
            log.pushBytes(bytes.prefix(split))
            log.pushBytes(bytes.dropFirst(split))
            log.finish()
            #expect(log.plainText() == single.plainText())
        }
        for malformed: [UInt8] in [[0xe0, 0x80], [0xf4, 0x90, 0x90, 0x90], [0xed, 0xa0, 0x80], [0xc0, 0x80]] {
            var log = AnsiLog()
            for byte in malformed { log.pushBytes([byte]) }
            log.finish()
            #expect(log.plainText() == String(decoding: malformed, as: UTF8.self))
        }
    }

    @Test func colorsAndAttributesUseIndexedRGBAndColonParameters() throws {
        let text = "\u{1b}[31mred\u{1b}[91mbred\u{1b}[42mbg\u{1b}[104mbbg\u{1b}[0m"
            + "\u{1b}[38;5;16mblk\u{1b}[38;5;208morg\u{1b}[38;5;244mgry\u{1b}[0m"
            + "\u{1b}[38;2;255;128;0;48;2;16;32;64mtrue\u{1b}[0m"
            + "\u{1b}[1;2;3;4;7;9;53mall\u{1b}[22;23;24;27;29;55mnone"
            + "\u{1b}[21mdbl\u{1b}[58;5;201mpinkul\u{1b}[59;24m"
            + "\u{1b}[38:2::10:20:30;48:5:232mcolon\u{1b}[0m"
            + "\u{1b}[38:2:40:50:60mshort\u{1b}[0m"
            + "\u{1b}[;1memptyreset\u{1b}[mplain"
        let line = try #require(AnsiLog(text).first)
        #expect(line.text == "redbredbgbbgblkorggrytrueallnonedblpinkulcolonshortemptyresetplain")
        let styles = line.runs.map(\.style)
        try #require(styles.count == 14)
        #expect(styles[0].fg == .indexed(1))
        #expect(styles[1].fg == .indexed(9))
        #expect(styles[2].bg == .indexed(2))
        #expect(styles[3].bg == .indexed(12))
        #expect(styles[4].fg == .indexed(16))
        #expect(styles[5].fg == .indexed(208))
        #expect(styles[6].fg == .indexed(244))
        #expect(styles[7].fg == .rgb(255, 128, 0))
        #expect(styles[7].bg == .rgb(16, 32, 64))
        let all = styles[8]
        #expect(all.bold && all.dim && all.italic && all.inverse && all.strikethrough && all.overline)
        #expect(all.underline == .single)
        #expect(styles[9].underline == .double)
        #expect(styles[10].underline == .double)
        #expect(styles[10].underlineColor == .indexed(201))
        #expect(styles[11].fg == .rgb(10, 20, 30))
        #expect(styles[11].bg == .indexed(232))
        #expect(styles[12].fg == .rgb(40, 50, 60))
        #expect(styles[13].bold && styles[13].fg == nil)
    }

    @Test func xtermCubeGreyRampAndThemedPalette() throws {
        let dark = AnsiPalette.neutral(dark: true), light = AnsiPalette.fromKit(.neutral(dark: false))
        #expect(dark.colors != light.colors)
        #expect(dark.defaultFG != light.defaultFG)
        #expect(dark.defaultBG != light.defaultBG)
        let custom = dark.withColor(1, .white).withDimAlpha(0.4)
        #expect(custom.colors[1] == .white)
        #expect(custom.dimAlpha == 0.4)
        #expect(Set([dark.withDimAlpha(0), dark.withDimAlpha(-0.0)]).count == 1)
        #expect(AnsiPalette.xtermRGB(0) == nil)
        #expect(AnsiPalette.xtermRGB(15) == nil)
        let fixtures: [(UInt8, UInt8, UInt8, UInt8)] = [
            (16, 0, 0, 0), (196, 255, 0, 0), (208, 255, 135, 0), (231, 255, 255, 255),
            (232, 8, 8, 8), (255, 238, 238, 238)
        ]
        for (index, r, g, b) in fixtures {
            let channels = try #require(AnsiPalette.xtermRGB(index))
            #expect(channels.0 == r && channels.1 == g && channels.2 == b)
            #expect(dark.resolveIndex(index) == light.resolve(.rgb(r, g, b)))
        }
        let decoded = dark.resolve(.rgb(0x38, 0xbd, 0xf8)), expected = try #require(hex("#38bdf8"))
        #expect(abs(decoded.r - expected.r) < 1e-6)
        #expect(abs(decoded.g - expected.g) < 1e-6)
        #expect(abs(decoded.b - expected.b) < 1e-6)
    }

    @Test func decorationsAndHiddenTextSurvivePaletteChangesAndCopy() throws {
        let palette = AnsiPalette.neutral(dark: true).withDefaultFG(.white).withDefaultBG(.black).withDimAlpha(0.5)
        let log = AnsiLog("\u{1b}[7minv\u{1b}[0m\u{1b}[2mdim\u{1b}[0m\u{1b}[8mhid\u{1b}[0m\u{1b}[9;53;21mdec\u{1b}[0m")
        let (plain, result) = log.resolve(palette)
        #expect(plain == "invdimhiddec")
        try #require(result.spans.count == 3)
        #expect(result.spans[0].byteRange == 0..<3)
        #expect(result.spans[0].color == .black)
        #expect(result.spans[0].background == .white)
        #expect(result.spans[1].byteRange == 3..<6)
        #expect(result.spans[1].color == Color.white.alpha(0.5))
        #expect(result.spans[2].color == .transparent)
        for decorations in [result.strikes, result.overlines, result.doubleUnderlines] {
            try #require(decorations.count == 1)
            #expect(decorations[0].start == 9 && decorations[0].end == 12)
            #expect(decorations[0].color == nil)
        }
        let multiline = AnsiLog("é\n\u{1b}[1m界")
        let (_, bold) = multiline.resolveWithBold(palette, boldWeight: 700)
        #expect(bold.spans.first?.weight == 700)
        #expect(bold.spans.first?.byteRange == 3..<6)
    }

    @Test func activeStyleSpansChunksAndLines() throws {
        var log = AnsiLog()
        log.push("\u{1b}[1;34mline ")
        log.push("one\nline two\n")
        #expect(log.activeStyle.bold)
        log.push("\u{1b}[0mplain")
        log.finish()
        try #require(log.map(\.text) == ["line one", "line two", "plain"])
        let style = AnsiStyle(fg: .indexed(4), bold: true)
        #expect(log[0].runs == [AnsiRun(start: 0, end: 8, style: style)])
        #expect(log[0].runs == log[1].runs)
        #expect(log[2].isPlain)
        log.push("\u{1b}[1m")
        log.resetStyle()
        #expect(log.activeStyle.isDefault)
    }

    @Test func controlsAndNonSGREscapesAreStripped() {
        let input = "\u{1b}]0;Window Title\u{7}"
            + "\u{1b}]8;id=1;https://example.com\u{7}link-bel\u{1b}]8;;\u{7} "
            + "\u{1b}]8;;https://example.com\u{1b}\\link-st\u{1b}]8;;\u{1b}\\ "
            + "\u{1b}[2J\u{1b}[H\u{1b}[?25l\u{1b}[1A\u{1b}[3B\u{1b}(B"
            + "\u{1b}P1$r0m\u{1b}\\\u{1b}_Gi=1;AAAA\u{1b}\\"
            + "\u{1b}7saved\u{1b}8\u{1b}[?4m\u{1b}[>4;2mclean"
        #expect(AnsiLog(input).plainText() == "link-bel link-st savedclean")
    }

    @Test func boundedMalformedAndUnterminatedControlsRecover() {
        for prefix in ["\u{1b}[", "\u{1b}]8;;", "\u{1b}P"] {
            var log = AnsiLog().maxEscapeBytes(16)
            log.push(prefix)
            #expect(log.hasPendingEscape)
            for _ in 0..<500 {
                log.push("1;")
                #expect(log.pendingEscapeBytes <= 16)
            }
            log.finish()
            #expect(!log.hasPendingEscape)
            #expect(!log.plainText().contains("\u{1b}"))
        }
        #expect(AnsiLog("before\u{1b}]0;broken\nafter\n").map(\.text).last == "after")
        let bad = AnsiLog("\u{1b}[38;2;300;1;2mnormal\u{1b}[38;5;999mstill\u{1b}[38;2;1mtrunc\u{1b}[999999999999999999mhi")
        #expect(bad.plainText() == "normalstilltrunchi")
        #expect(bad.first?.isPlain == true)
        let cancel = AnsiLog("\u{1b}[31\u{1b}[32mok")
        #expect(cancel.plainText() == "ok")
        #expect(cancel.first?.runs.first?.style.fg == .indexed(2))
        let can = AnsiLog("a\u{1b}[31\u{18}b")
        #expect(can.plainText() == "ab")
        #expect(can.first?.isPlain == true)
        var tail = AnsiLog()
        tail.push("hi \u{1b}[31")
        #expect(tail.plainText() == "hi ")
        #expect(tail.hasPendingEscape)
        tail.finish()
        #expect(!tail.hasPendingEscape)
        #expect(tail.plainText() == "hi [31")
    }

    @Test func carriageReturnsDelayOverwriteUntilTextOrClear() {
        var log = AnsiLog()
        log.push("Downloading 10%\r")
        #expect(log.first?.text == "Downloading 10%")
        log.push("Downloading 50%\r")
        log.push("\u{1b}[32mDone\u{1b}[0m\r")
        log.push("\nNext line\r\u{1b}[0m\n")
        log.push("Erase me\u{1b}[2KFresh\n")
        log.push("Clear after cr\r\u{1b}[K")
        log.finish()
        #expect(log.map(\.text) == ["Done", "Next line", "Fresh", ""])
        #expect(log.first?.runs.first?.style.fg == .indexed(2))
        #expect(AnsiLog("keep me\r").plainText() == "keep me")
        var bare = AnsiLog().overwriteCR(false)
        bare.push("foo\rbar\r\nbaz")
        bare.finish()
        #expect(bare.map(\.text) == ["foobar", "baz"])
    }

    @Test func evictionStableKeysAndStructureVersions() {
        var log = AnsiLog.withMaxLines(3)
        let v0 = log.structureVersion
        log.push("line 1\nline 2\nline 3\n")
        #expect(log.structureVersion == v0)
        #expect(log.evictedLines == 0)
        let firstThree = log
        log.push("temp 4\rfinal 4\n")
        #expect(log.count == 3 && log.evictedLines == 1)
        #expect(log.structureVersion > v0)
        #expect(log.map(\.lineNumber) == [2, 3, 4])
        #expect(log.map(\.text) == ["line 2", "line 3", "final 4"])
        #expect(firstThree.map(\.text) == ["line 1", "line 2", "line 3"])
        #expect(log.rowKey(0) == "l-1")
        let v1 = log.structureVersion
        log.setMaxLines(1)
        #expect(log.count == 1 && log.evictedLines == 3)
        #expect(log.structureVersion > v1)
        #expect(log.first?.text == "final 4" && log.first?.lineNumber == 4)
        log.setMaxLines(nil)
        log.push("line 5\n")
        #expect(log.map(\.lineNumber) == [4, 5])
        log.clear()
        #expect(log.isEmpty && log.totalLines == 0 && log.evictedLines == 0)
        var zero = AnsiLog.withMaxLines(0)
        zero.push("ignored\nlines\n")
        #expect(zero.isEmpty && zero.evictedLines == 2)
    }

    @Test func sliceLinesClampsOffsetsAndFindMatchesFoldsAccents() {
        let log = AnsiLog("\u{1b}[32mHello café\u{1b}[0m\nMiddle LINE\n\u{1b}[31mEnd line\u{1b}[0m\n")
        #expect(log.sliceLines(startLine: 0, startByte: 6, endLine: 0, endByte: 11) == "café")
        #expect(log.sliceLines(startLine: 0, startByte: 6, endLine: 2, endByte: 3) == "café\nMiddle LINE\nEnd")
        #expect(log.sliceLines(startLine: 3, startByte: 0, endLine: 3, endByte: 0) == nil)
        #expect(log.sliceLines(startLine: 0, startByte: 10, endLine: 0, endByte: 11) == "é")
        let first = AnsiMatch(line: 1, range: 7..<11)
        #expect(log.findMatches("line") == [first, AnsiMatch(line: 2, range: 4..<8)])
        #expect(log.findMatches("LINE", caseSensitive: true) == [first])
        #expect(log.findMatches("cafe") == [AnsiMatch(line: 0, range: 6..<11)])
        #expect(log.findMatches("").isEmpty)
    }
}
#endif
