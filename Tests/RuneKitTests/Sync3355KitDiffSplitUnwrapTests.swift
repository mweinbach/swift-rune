import Foundation
import Rune
@testable import RuneKit
import Testing

/// Ports of upstream 3be7f0191 + a916e15cb: unwrapped lines in `DiffMode.split`
/// (`crates/rune-kit/src/diff/state/tests.rs`, `tests/integration/diff_split_unwrap.rs`,
/// `tests/integration/diff_scroll_bar.rs`).
@Suite("Sync 3355 Kit — Diff split unwrap & measured widths")
struct Sync3355KitDiffSplitUnwrapTests {
    // MARK: - Helpers

    private struct App {
        var diff: DiffState
        var scrollBar: Bool = false
        var codeFont: TextStyle? = nil
    }

    @MainActor
    private static func mount(_ diff: DiffState, size: Vec2, scrollBar: Bool, codeFont: TextStyle? = nil) -> Runtime<App> {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: App(diff: diff, scrollBar: scrollBar, codeFont: codeFont), viewport: size, pixelScale: 2) { s, cx in
            var view = DiffView<App>(kit: kit, state: \.diff).key("d")
                .annotation { _, a in el().key("note-\(a.id)").wFull().h(48) }
            if s.scrollBar { view = view.scrollBar(true) }
            if let font = s.codeFont { view = view.codeFont(font) }
            return col().wFull().hFull().child(view.build(state: s, cx: cx))
        }
        rt.setPaintKeepStrict(true)
        rt.setSystemScrollBars(.always)
        return rt
    }

    @MainActor
    private static func settle<S>(_ rt: Runtime<S>, time: inout Double, frames: Int = 90) {
        for _ in 0..<frames {
            time += 1.0 / 60.0
            _ = rt.frame(at: time)
        }
    }

    @MainActor
    private static func wheelX<S>(_ rt: Runtime<S>, _ dx: Float, at p: Vec2, time: inout Double) {
        rt.wheel(WheelEvent(dx: dx, dy: 0), at: p, now: time)
        settle(rt, time: &time, frames: 30)
    }

    @MainActor
    private static func find<S>(_ rt: Runtime<S>, _ key: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing element \(key)", sourceLocation: sourceLocation)
    }

    /// The smallest row index `i` for which `<prefix><i>` is a mounted key.
    @MainActor
    private static func firstRow<S>(_ rt: Runtime<S>, _ prefix: String) -> Int? {
        rt.elements().compactMap { e -> Int? in
            guard !e.exiting, let k = e.key, k.hasPrefix(prefix) else { return nil }
            return Int(k.dropFirst(prefix.count))
        }.min()
    }

    private static var mono13: TextStyle {
        var s = Kit.neutral(dark: true).ty.mono
        s.size = 13
        s.lineHeight = 20
        return s
    }

    // MARK: - diff/state/tests.rs

    @Test("wrap setting applies to both unified and split (wrap_setting_applies_to_both_unified_and_split)")
    func wrapSettingAppliesToBothUnifiedAndSplit() {
        let f0 = FileDiff.fromTexts(path: "short.txt", old: "abc\n", new: "abcd\n")
        let f1 = FileDiff.fromTexts(path: "wide.txt", old: String(repeating: "x", count: 120), new: String(repeating: "y", count: 140))
        var s = DiffState(files: [f0, f1])
        let font = Self.mono13
        let w0 = s.fileCodeWidth(file: 0, font: font)
        let w1 = s.fileCodeWidth(file: 1, font: font)
        #expect(w0 > 0 && w1 > w0 * 10, "measured file widths track widest line: w0=\(w0) w1=\(w1)")
        #expect(!s.wrap && !s.wraps)

        s.setMode(.split)
        #expect(!s.wrap && !s.wraps, "split mode respects wrap(false)")

        s.setWrap(true)
        #expect(s.wrap && s.wraps, "split mode wraps when wrap(true)")

        s.setWrap(false)
        #expect(!s.wrap && !s.wraps, "toggling wrap back off unwraps split mode")
    }

    @Test("fileCodeWidth measures actual font metrics, tabs, CJK, and tracking (file_code_width_measures_actual_font_metrics_tabs_cjk_and_tracking)")
    func fileCodeWidthMeasuresActualFontMetrics() {
        let k = Kit.neutral(dark: true)
        let mono = Self.mono13
        var tracked = mono
        tracked.letterSpacing = 4
        var sans = k.ty.ui
        sans.size = 13
        sans.lineHeight = 20

        let ascii = String(repeating: "a line too wide for a split column ", count: 5) + "!"
        let tabbed = "\t\t" + String(repeating: "x", count: 40)
        let cjk = String(repeating: "日本語テスト文字列", count: 12)
        let wideSans = String(repeating: "W", count: 80)
        let narrowSans = String(repeating: "i", count: 100)

        var s = DiffState(files: [
            FileDiff.fromTexts(path: "ascii.txt", old: "short\n", new: ascii),
            FileDiff.fromTexts(path: "tab.txt", old: "short\n", new: tabbed),
            FileDiff.fromTexts(path: "cjk.txt", old: String(repeating: "a", count: 60), new: cjk),
            FileDiff.fromTexts(path: "prop.txt", old: narrowSans, new: wideSans),
            FileDiff.fromTexts(path: "same.txt", old: ascii, new: ascii),
        ])

        func measure(_ text: String, _ font: TextStyle) -> Float {
            var single = font
            single.wrap = .noWrap
            return TextMeasure.measure(text, style: single).x
        }

        let expectedASCII = measure(ascii, mono)
        #expect(s.fileCodeWidth(file: 0, font: mono) == expectedASCII, "ASCII width matches the text system")

        let expectedTracked = measure(ascii, tracked)
        #expect(s.fileCodeWidth(file: 0, font: tracked) == expectedTracked, "tracked font width matches the text system")
        #expect(expectedTracked > expectedASCII + 500, "tracking widens measured width")

        let expectedTab = measure(DiffMeasure.expandTabs(tabbed), mono)
        #expect(s.fileCodeWidth(file: 1, font: mono) == expectedTab, "tabbed line matches expanded measure")

        let expectedCJK = measure(cjk, mono)
        #expect(s.fileCodeWidth(file: 2, font: mono) == expectedCJK, "CJK line beats shorter ASCII upper bound")

        let expectedWideSans = measure(wideSans, sans)
        #expect(s.fileCodeWidth(file: 3, font: sans) == expectedWideSans, "proportional font picks wider W run over longer i run")

        #expect(s.fileCodeWidth(file: 4, font: mono) == 0, "unchanged file with no hunks has zero code width")

        // Replacing files invalidates cached widths.
        s.setFiles([FileDiff.fromTexts(path: "tiny.txt", old: "a\n", new: "ab\n")])
        #expect(s.fileCodeWidth(file: 0, font: mono) == measure("ab", mono))
    }

    @Test("expandTabs matches formattedCode(wrap: false) and monoAdvance falls back sanely (spans::expand_tabs, measure::mono_advance)")
    func expandTabsAndMonoAdvance() {
        for raw in ["", "plain", "\tx", "ab\tc\t\td", "日\t本"] {
            #expect(DiffMeasure.expandTabs(raw) == DiffViewHelpers.formattedCode(raw, tabSize: 4, wrap: false).text, "\(raw.debugDescription)")
            #expect(DiffMeasure.expandTabs(raw, tabSize: 8) == DiffViewHelpers.formattedCode(raw, tabSize: 8, wrap: false).text)
        }
        let adv = DiffMeasure.monoAdvance(Self.mono13)
        #expect(adv.isFinite && adv > 0)
        // A fixed-pitch ASCII line measures to its column count times the digit advance.
        #expect(DiffMeasure.tabbedColumns("\tab".utf8, monoFamily: false) == 6)
        #expect(DiffMeasure.isPrintableASCII("hello world".utf8) && !DiffMeasure.isPrintableASCII("tab\t".utf8))
        #expect(DiffMeasure.isPrintableASCIIOrTab("tab\t".utf8) && !DiffMeasure.isPrintableASCIIOrTab("é".utf8))
        // Upper bounds never undercut the exact measure, so branch-and-bound pruning is safe.
        let metrics = DiffMeasure.asciiMetrics(Self.mono13).map { ($0.advances, $0.widest) }
        for line in ["日本語テスト", "x\ty", "emoji 🎉🎉"] {
            let ub = DiffMeasure.lineUpperBound(line, ascii: metrics, fontSize: 13, monoFamily: true)
            #expect(ub >= DiffMeasure.measureLine(line, font: Self.mono13), "\(line)")
        }
    }

    // MARK: - tests/integration/diff_split_unwrap.rs

    @Test("split unwrapped keeps single-line height, aligns panes, and reaches horizontal end")
    @MainActor
    func splitUnwrappedSingleLineAlignedAndReachesEnd() throws {
        let long = String(repeating: "a line too wide for a split column ", count: 5)
        var s = DiffState(files: [FileDiff.fromTexts(path: "wide.txt", old: long, new: long + "!")])
        s.setMode(.split)
        s.setWrap(false)

        let rt = Self.mount(s, size: Vec2(400, 300), scrollBar: true)
        var t = 0.0
        _ = rt.frame(at: t)
        Self.settle(rt, time: &t)

        let i = try #require(Self.firstRow(rt, "d-srow-"))
        let row = try Self.find(rt, "d-srow-\(i)")
        let divider = try Self.find(rt, "d-srow-\(i)-divider")
        let oldCode = try Self.find(rt, "d-scode-o-\(i)")
        let newCode = try Self.find(rt, "d-scode-n-\(i)")
        let oldText = try Self.find(rt, "d-scode-o-\(i)-text")
        let newText = try Self.find(rt, "d-scode-n-\(i)-text")
        let oldNum = try Self.find(rt, "d-so-\(i)")
        let newNum = try Self.find(rt, "d-sn-\(i)")

        // Unwrapped text stays one line tall instead of wrapping into multiple lines.
        #expect(oldText.rect[3] <= DiffLayout.lineHeight + 0.5, "old text does not wrap: \(oldText.rect)")
        #expect(newText.rect[3] <= DiffLayout.lineHeight + 0.5, "new text does not wrap: \(newText.rect)")
        #expect(newText.rect[2] > 400, "long line keeps its full unwrapped width: \(newText.rect)")
        #expect(row.rect[3] < 3 * DiffLayout.lineHeight, "unwrapped split row stays short: \(row.rect)")
        #expect(oldCode.rect[1] == newCode.rect[1] && oldCode.rect[3] == newCode.rect[3], "halves vertically aligned")

        // Both panes sit side by side inside the viewport, separated by the 1 pt divider.
        #expect(abs(divider.rect[2] - 1) < 0.5)
        #expect(abs(oldCode.rect[0] + oldCode.rect[2] - divider.rect[0]) < 0.5)
        #expect(abs(divider.rect[0] + divider.rect[2] - (newNum.rect[0] - DiffLayout.barWidthForTests)) < 0.5)
        #expect(newCode.rect[0] + newCode.rect[2] <= row.rect[0] + row.rect[2] + 0.5)
        #expect(row.rect[0] + row.rect[2] <= 400.5, "row stays inside the viewport: \(row.rect)")

        let oldX0 = oldText.rect[0], newX0 = newText.rect[0], divX0 = divider.rect[0]

        // Scroll horizontally right: both sides shift by the same delta while gutters and divider stay pinned,
        // with zero view commits.
        rt.checkLiveOnly(false)
        let commits = rt.viewCommitCount
        Self.wheelX(rt, -240, at: Vec2(200, 100), time: &t)
        let oldMid = try Self.find(rt, "d-scode-o-\(i)-text")
        let newMid = try Self.find(rt, "d-scode-n-\(i)-text")
        let oldDx = oldX0 - oldMid.rect[0]
        let newDx = newX0 - newMid.rect[0]
        #expect(oldDx > 100, "old text scrolled horizontally: \(oldDx)")
        #expect(abs(oldDx - newDx) < 0.5, "both sides scroll identically: old=\(oldDx) new=\(newDx)")
        #expect(abs(try Self.find(rt, "d-so-\(i)").rect[0] - oldNum.rect[0]) < 0.5, "old gutter stays pinned")
        #expect(abs(try Self.find(rt, "d-sn-\(i)").rect[0] - newNum.rect[0]) < 0.5, "new gutter stays pinned")
        #expect(abs(try Self.find(rt, "d-srow-\(i)-divider").rect[0] - divX0) < 0.5, "divider stays pinned")
        #expect(rt.viewCommitCount == commits, "horizontal scroll runs zero view commits")

        // Scroll all the way to the right end: the end of the long line enters the right pane.
        for _ in 0..<20 { Self.wheelX(rt, -400, at: Vec2(200, 100), time: &t) }
        let endText = try Self.find(rt, "d-scode-n-\(i)-text")
        let endCode = try Self.find(rt, "d-scode-n-\(i)")
        let textRight = endText.rect[0] + endText.rect[2]
        #expect(textRight <= endCode.rect[0] + endCode.rect[2] + 1 && textRight >= endCode.rect[0],
                "trailing end of long line is reachable inside right pane: text=\(endText.rect) pane=\(endCode.rect)")
    }

    @Test("split unwrapped toggles wrap, resizes cleanly, and swaps the horizontal scroll bar")
    @MainActor
    func splitUnwrappedTogglesWrapAndResizes() throws {
        let long = String(repeating: "token_alpha.token_beta(token_gamma, token_delta) ", count: 6)
        var s = DiffState(files: [FileDiff.fromTexts(path: "toggle.rs", old: long + "\n", new: long + "// end\n")])
        s.setMode(.split)
        s.setWrap(false)

        let rt = Self.mount(s, size: Vec2(420, 320), scrollBar: true)
        var t = 0.0
        _ = rt.frame(at: t)
        Self.settle(rt, time: &t)

        let i = try #require(Self.firstRow(rt, "d-srow-"))
        #expect(abs(try Self.find(rt, "d-srow-\(i)").rect[3] - DiffLayout.lineHeight) < 0.5, "unwrapped split starts at one line")
        #expect(rt.element(byKey: "scroll-bar-x") != nil, "unwrapped split mounts horizontal bar")

        // Scroll horizontally, then resize: the row and divider track the new width.
        Self.wheelX(rt, -180, at: Vec2(200, 100), time: &t)
        for w: Float in [640, 360, 420] {
            rt.setViewport(Vec2(w, 320), pixelScale: 2)
            Self.settle(rt, time: &t, frames: 4)
            let row = try Self.find(rt, "d-srow-\(i)")
            let div = try Self.find(rt, "d-srow-\(i)-divider")
            let body = try Self.find(rt, "d-body")
            #expect(abs(row.rect[0] - body.rect[0]) < 0.5, "row stays pinned at \(w): \(row.rect)")
            #expect(row.rect[2] <= body.rect[2] + 0.5 && row.rect[2] > body.rect[2] - 20, "row tracks resize to \(w): \(row.rect)")
            let mid = row.rect[0] + (row.rect[2] - 1) / 2
            #expect(abs(div.rect[0] - mid) < 1, "divider stays centred at \(w): \(div.rect)")
        }

        // Unwrapped split lines omit wrap-only U+200B break opportunities.
        #expect(!(try Self.find(rt, "d-scode-o-\(i)-text").text ?? "").contains("\u{200B}"))

        // Enabling wrap grows rows vertically and drops the horizontal bar.
        rt.update(at: t) { s, _ in s.diff.setWrap(true) }
        Self.settle(rt, time: &t)
        let wrappedRow = try Self.find(rt, "d-srow-\(i)")
        let wrappedOld = try Self.find(rt, "d-scode-o-\(i)")
        let wrappedNew = try Self.find(rt, "d-scode-n-\(i)")
        #expect(wrappedRow.rect[3] >= 3 * DiffLayout.lineHeight, "wrapped split grows vertically: \(wrappedRow.rect)")
        #expect(wrappedOld.rect[1] == wrappedNew.rect[1])
        #expect(rt.element(byKey: "scroll-bar-x") == nil, "wrapped split has no horizontal bar")

        // Disabling wrap returns to single-line rows and restores horizontal scrolling.
        rt.update(at: t) { s, _ in s.diff.setWrap(false) }
        Self.settle(rt, time: &t)
        #expect(abs(try Self.find(rt, "d-srow-\(i)").rect[3] - DiffLayout.lineHeight) < 0.5, "unwrapping split restores one-line height")
        #expect(rt.element(byKey: "scroll-bar-x") != nil, "unwrapping split restores horizontal bar")
    }

    @Test("split unwrapped preserves virtual-row alignment and horizontal offset across vertical scroll")
    @MainActor
    func splitUnwrappedVirtualRowsInheritScrollX() throws {
        let pad = String(repeating: "a", count: 120)
        let old = (1...300).map { String(format: "let line_%03d = \"%@_OLD_%03d\";\n", $0, pad, $0) }.joined()
        let new = (1...300).map { i in
            i % 5 == 0
                ? String(format: "let line_%03d = \"%@_NEW_%03d\";\nlet extra_%03d = \"%@_ADD_%03d\";\n", i, pad, i, i, pad, i)
                : String(format: "let line_%03d = \"%@_OLD_%03d\";\n", i, pad, i)
        }.joined()
        var s = DiffState(files: [FileDiff.fromTexts(path: "big.rs", old: old, new: new)])
        s.setMode(.split)
        s.setWrap(false)

        let rt = Self.mount(s, size: Vec2(500, 300), scrollBar: false)
        var t = 0.0
        _ = rt.frame(at: t)
        Self.settle(rt, time: &t)
        let mounted = rt.elements().filter { !$0.exiting && ($0.key?.hasPrefix("d-crow-") ?? false) }.count
        #expect(mounted < 120, "virtual rows build only the visible window, got \(mounted)")

        let first = try #require(Self.firstRow(rt, "d-ccode-o-"))
        let beforeX = try Self.find(rt, "d-ccode-o-\(first)-text").rect[0]
        Self.wheelX(rt, -300, at: Vec2(250, 150), time: &t)
        let scrolledX = try Self.find(rt, "d-ccode-o-\(first)-text").rect[0]
        #expect(beforeX - scrolledX > 150, "horizontal scroll shifted code: \(beforeX - scrolledX)")

        // Scroll vertically so new virtual rows realize: they inherit the live horizontal shift.
        for _ in 0..<8 {
            rt.wheel(WheelEvent(dx: 0, dy: -400), at: Vec2(250, 150), now: t)
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
        Self.settle(rt, time: &t)
        var checked = 0
        for e in rt.elements() where !e.exiting {
            guard let k = e.key, k.hasPrefix("d-ccode-o-"), !k.hasSuffix("-text"), let idx = Int(k.dropFirst("d-ccode-o-".count)),
                  idx > first + 20 else { continue }
            let oldT = try Self.find(rt, "d-ccode-o-\(idx)-text")
            let newT = try Self.find(rt, "d-ccode-n-\(idx)-text")
            let oldC = try Self.find(rt, "d-ccode-o-\(idx)")
            let newC = try Self.find(rt, "d-ccode-n-\(idx)")
            guard oldC.rect[1] > 0, oldC.rect[1] < 300 else { continue }
            #expect(oldC.rect[1] == newC.rect[1] && oldC.rect[3] == newC.rect[3], "row \(idx) misaligned")
            #expect(oldT.rect[3] <= DiffLayout.lineHeight + 0.5, "row \(idx) wrapped unexpectedly")
            #expect(abs(oldT.rect[0] - scrolledX) < 1, "newly realized row \(idx) inherits horizontal scroll: \(oldT.rect[0]) vs \(scrolledX)")
            #expect(abs(oldT.rect[0] - oldC.rect[0] - (newT.rect[0] - newC.rect[0])) < 0.5, "row \(idx) panes share the shift")
            checked += 1
        }
        #expect(checked >= 5, "verified multiple newly realized rows: \(checked)")
    }

    @Test("split unwrapped copies the visible side, selects pinned gutters and keeps annotations in their halves")
    @MainActor
    func splitUnwrappedPinsAnnotationsAndSingleColumnFiles() throws {
        let prefix = "let padding_prefix_for_side_by_side_scroll = "
        let old = "fn f() {\n\t\(prefix)\"OLD_MARK\";\n}\n"
        let new = "fn f() {\n\t\(prefix)\"NEW_MARK\";\n}\n"
        let added = "const ADDED_LINE: &str = \"\(String(repeating: "z", count: 120))\";\n"

        var s = DiffState(files: [
            FileDiff.fromTexts(path: "pair.rs", old: old, new: new),
            FileDiff.fromTexts(path: "added.rs", old: "", new: added),
        ])
        s.setMode(.split)
        s.setWrap(false)
        s.annotations = [
            DiffAnnotation(id: "a_old", file: 0, side: .old, line: 2, body: "old"),
            DiffAnnotation(id: "a_new", file: 0, side: .new, line: 2, body: "new"),
        ]

        let rt = Self.mount(s, size: Vec2(460, 420), scrollBar: false)
        var t = 0.0
        _ = rt.frame(at: t)
        Self.settle(rt, time: &t)

        // The single-column added file spans the full width and keeps single-line height.
        let a = try #require(Self.firstRow(rt, "d-f1-arow-"))
        let addedRow = try Self.find(rt, "d-f1-arow-\(a)")
        let addedX0 = try Self.find(rt, "d-f1-acode-\(a)-text").rect[0]
        let addedNum0 = try Self.find(rt, "d-f1-an-\(a)").rect[0]
        #expect(abs(addedRow.rect[3] - DiffLayout.lineHeight) < 0.5)
        #expect(addedRow.rect[2] > 440, "single-column added file spans viewport: \(addedRow.rect)")
        #expect(rt.elements().first { $0.key == "d-f1-aempty-\(a)" } == nil, "single-column file has no empty half")

        for _ in 0..<2 { Self.wheelX(rt, -160, at: Vec2(200, 80), time: &t) }

        // Both annotations stay pinned inside their respective halves.
        let aOld = try Self.find(rt, "note-a_old").rect
        let aNew = try Self.find(rt, "note-a_new").rect
        #expect(aOld[0] >= -0.5 && aOld[0] + aOld[2] <= 231, "old annotation stays in left half: \(aOld)")
        #expect(aNew[0] >= 229 && aNew[0] + aNew[2] <= 460.5, "new annotation stays in right half: \(aNew)")

        // The single-column file scrolled horizontally while its gutter stayed put.
        let addedX1 = try Self.find(rt, "d-f1-acode-\(a)-text").rect[0]
        #expect(addedX1 < addedX0 - 100, "single-column added file scrolls horizontally: \(addedX0) -> \(addedX1)")
        #expect(abs(try Self.find(rt, "d-f1-an-\(a)").rect[0] - addedNum0) < 0.5, "single-column gutter stays pinned")

        let changed = try #require(Self.firstRow(rt, "d-srow-"))
        func tick() {
            t += 1 / 60
            _ = rt.frame(at: t)
        }
        let copy = try Chord.parse("mod+c")
        for (side, expected, forbidden) in [("o", "OLD_MARK", "NEW_MARK"), ("n", "NEW_MARK", "OLD_MARK")] {
            let pane = try Self.find(rt, "d-scode-\(side)-\(changed)").rect
            let glyphs = try Self.find(rt, "d-scode-\(side)-\(changed)-text").visible
            #expect(abs(glyphs[0] - pane[0]) < 0.5)
            #expect(glyphs[2] > 0 && glyphs[0] + glyphs[2] <= pane[0] + pane[2] + 0.5)
            let start = Vec2(pane[0] + 6, pane[1] + 10)
            let end = Vec2(pane[0] + pane[2] - 4, start.y)
            rt.pointerMove(to: start, at: t)
            tick()
            rt.pointerDown(at: start, at: t)
            tick()
            for step in 1...8 {
                let x = start.x + (end.x - start.x) * Float(step) / 8
                rt.pointerMove(to: Vec2(x, start.y), at: t)
                tick()
            }
            rt.pointerUp(at: end, at: t)
            tick()
            let handled = rt.keyDown(KeyEvent(key: copy.key, mods: copy.mods), at: t)
            tick()
            #expect(handled)
            let text = rt.clipboard.text
            #expect(text.contains(expected))
            #expect(!text.contains(forbidden))
        }

        let gutter = try Self.find(rt, "d-so-\(changed)").rect
        let point = Vec2(gutter[0] + gutter[2] / 2, gutter[1] + gutter[3] / 2)
        rt.pointerMove(to: point, at: t)
        tick()
        rt.pointerDown(at: point, at: t)
        rt.pointerUp(at: point, at: t)
        tick()
        #expect(rt.state.diff.selectedRange == .line(DiffLineRef(side: .old, line: 2)))
        #expect(rt.selectedText() == nil)
        #expect(rt.paintKeepMismatches == 0)
    }

    @Test("split unwrapped reaches trailing end with wide font metrics, proportional fonts, and CJK")
    @MainActor
    func splitUnwrappedReachesEndWithWideMetrics() throws {
        let k = Kit.neutral(dark: true)
        var trackedMono = Self.mono13
        trackedMono.letterSpacing = 3
        var proportional = k.ty.ui
        proportional.size = 13
        proportional.lineHeight = 20

        let cases: [(String, String, TextStyle?)] = [
            ("tracked mono (wider than 0.6em)", String(repeating: "a line too wide for a split column ", count: 5) + "!", trackedMono),
            ("proportional wide glyphs", String(repeating: "W", count: 120) + "!", proportional),
            ("wide CJK characters", String(repeating: "日本語の長いコード行を確認します", count: 8) + "!", nil),
        ]
        for (label, long, codeFont) in cases {
            var s = DiffState(files: [FileDiff.fromTexts(path: "wide.txt", old: "short\n", new: long + "\n")])
            s.setMode(.split)
            s.setWrap(false)
            let rt = Self.mount(s, size: Vec2(400, 300), scrollBar: true, codeFont: codeFont)
            var t = 0.0
            _ = rt.frame(at: t)
            Self.settle(rt, time: &t)
            for _ in 0..<30 { Self.wheelX(rt, -400, at: Vec2(200, 100), time: &t) }
            let i = try #require(Self.firstRow(rt, "d-srow-"), "\(label)")
            let text = try Self.find(rt, "d-scode-n-\(i)-text")
            let pane = try Self.find(rt, "d-scode-n-\(i)")
            let right = text.rect[0] + text.rect[2]
            #expect(right <= pane.rect[0] + pane.rect[2] + 1 && right >= pane.rect[0],
                    "\(label): trailing end reachable inside right pane: text=\(text.rect) pane=\(pane.rect)")
        }
    }

    // MARK: - tests/integration/diff_scroll_bar.rs

    @Test("split mode respects wrap for scroll bars: unwrapped mounts both, wrapped drops horizontal")
    @MainActor
    func splitScrollBarsFollowWrap() throws {
        let long = "let very_long_identifier_for_horizontal_overflow = compute_something_with_many_arguments(alpha, beta, gamma, delta, epsilon, zeta, eta);"
        let old = (1...60).map { String(format: "fn line_%02d() { %@ }\n", $0, long) }.joined()
        let new = old.replacingOccurrences(of: "fn line_05()", with: "fn line_05_changed()")
        var s = DiffState(files: [FileDiff.fromTexts(path: "src/wide.rs", old: old, new: new)])
        s.setMode(.split)
        let rt = Self.mount(s, size: Vec2(480, 260), scrollBar: true)
        var t = 0.0
        Self.settle(rt, time: &t, frames: 40)
        #expect(rt.element(byKey: "scroll-bar") != nil)
        let splitH = try #require(rt.element(byKey: "scroll-bar-x"), "unwrapped split mounts horizontal bar").rect
        #expect(splitH[2] > 200, "unwrapped split horizontal track overflows: \(splitH)")

        rt.update(at: t) { s, _ in s.diff.setWrap(true) }
        Self.settle(rt, time: &t, frames: 40)
        #expect(rt.element(byKey: "scroll-bar") != nil)
        #expect(rt.element(byKey: "scroll-bar-x") == nil, "wrapped split drops horizontal bar")

        rt.update(at: t) { s, _ in s.diff.setWrap(false) }
        Self.settle(rt, time: &t, frames: 40)
        #expect(rt.element(byKey: "scroll-bar-x") != nil, "unwrapping split restores horizontal bar")
    }
}

extension DiffLayout {
    /// The 3 pt change bar at the left of each split pane (`BAR`).
    static var barWidthForTests: Float { 3 }
}

extension DiffMeasure {
    /// One line-number column for `digits`-digit numbers in `font` (`Look::number_w` with
    /// `Look::adv = mono_advance(font)`).
    static func numberColumnWidthForTests(_ digits: Int, font: TextStyle) -> Float {
        (Float(max(3, digits)) * monoAdvance(font) + 16).rounded(.up)
    }
}
