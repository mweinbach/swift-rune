import Foundation
import Testing
@testable import Rune

@Suite("Isolated font configuration and host text measurement")
struct TextMeasurerParityTests {
    /// A grid host owns cell widths. It declines Hebrew to exercise native fallback.
    private final class Grid: TextMeasurer, @unchecked Sendable {
        private let lock = NSLock()
        private var width: Float
        private var displays = [String]()
        var seen: [String] { lock.withLock { displays } }
        let height: Float

        init(_ width: Float = 10, _ height: Float = 20) {
            self.width = width
            self.height = height
        }

        func resize(_ width: Float) { lock.withLock { self.width = width } }

        func layout(_ request: TextMeasureRequest) -> MeasuredText? {
            lock.withLock { displays.append(request.display) }
            if request.display.unicodeScalars.contains(where: { (0x590...0x5ff).contains($0.value) }) {
                return nil
            }
            let cell = lock.withLock { width }
            let available: Float
            switch request.width {
            case .maxContent: available = .infinity
            case .minContent: available = cell
            case .atMost(let n): available = n
            }
            var result = [MeasuredLine]()
            var start = 0, byte = 0, column = 0
            var clusters = [VisualCluster]()
            var carets = [CaretStop(byte: 0, x: 0)]
            var x: Float = 0, visible: Float = 0
            func finish(_ end: LineEnd) {
                let top = Float(result.count) * height
                if end == .softWrap { carets[carets.count - 1].side = .upstream }
                result.append(MeasuredLine(bytes: start..<byte, end: end, top: top, height: height,
                                           baseline: top + height * 0.8, advance: visible, fullAdvance: x,
                                           clusters: clusters, carets: carets))
                start = byte
                x = 0
                visible = 0
                column = 0
                clusters = []
                carets = [CaretStop(byte: start, x: 0)]
            }
            for ch in request.display {
                if ch == "\n" {
                    finish(.hardBreak)
                    byte += 1
                    start = byte
                    carets = [CaretStop(byte: byte, x: 0)]
                    continue
                }
                let columns = ch == "\t" ? request.tabColumns - column % request.tabColumns
                    : (ch == "中" || ch == "👩‍🚀" ? 2 : 1)
                let width = Float(columns) * cell
                if (request.wrap != .noWrap || request.width == .minContent)
                    && x > 0 && x + width > available && ch != " " { finish(.softWrap) }
                let end = byte + ch.utf8.count
                clusters.append(.init(bytes: byte..<end, x: x..<(x + width)))
                byte = end
                x += width
                column += columns
                if ch != " " { visible = x }
                carets.append(.init(byte: byte, x: x))
            }
            finish(.endOfText)
            return MeasuredText(lines: result)
        }
    }

    @Test func gridOwnsPlainGeometryAndUnicodeBoundaries() throws {
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Grid()))
        let style = TextStyle(size: 14, wrap: .wrap, wrapAnywhere: true).monoTabColumns(4)
        func custom(_ text: String, width: Float? = nil, scale: Float = 1) throws -> CustomTextLayout {
            let box = system.layoutKeyed(text: text, style: style, maxWidth: width, pixelScale: scale, emitGlyphs: true)
            #expect(box.shaped.glyphs.isEmpty)
            return try #require(box.custom)
        }
        let empty = try custom("", scale: 2)
        #expect(empty.width == 0)
        #expect(empty.height == 40)
        #expect(empty.atVisualEdge(at: 0, top: true))
        #expect(empty.atVisualEdge(at: 0, top: false))
        #expect(empty.hit(x: 5, y: 5).index == 0)
        let nl = try custom("a\n")
        #expect(nl.measured.lines.count == 2)
        #expect(nl.measured.lines.first?.end == .hardBreak)
        #expect(nl.visualLine(at: 1).index == 0)
        #expect(nl.visualLine(at: 2).index == 1)
        #expect(nl.moveLine(at: 1, down: true)?.index == 2)
        #expect(nl.moveLine(at: 2, down: false, goal: 10)?.index == 1)
        let spaces = try custom("ab  ", width: 100)
        #expect(spaces.width == 20)
        #expect(spaces.fullWidth == 40)
        #expect(try custom("a\tb").fullWidth == 50)
        let unicode = try custom("中e\u{0301}👩‍🚀")
        #expect(unicode.fullWidth == 50)
        for x in 0...50 {
            let hit = unicode.hit(x: Float(x), y: 10)
            #expect([0, 3, 6, 17].contains(hit.index))
        }
        #expect(unicode.rangeBoxes(3..<6).first?.rect == SIMD4(20, 0, 10, 20))
        let sw = try custom("abcde", width: 30, scale: 2)
        #expect(sw.measured.lines.count == 2)
        #expect(sw.measured.lines[0].end == .softWrap)
        #expect(sw.visualLine(at: 3, side: .upstream).index == 0)
        #expect(sw.visualLine(at: 3, side: .downstream).index == 1)
        #expect(sw.lineEdgeWithAffinity(at: 1, side: .downstream, end: true).side == .upstream)
        #expect(sw.lineEdgeWithAffinity(at: 4, side: .downstream, end: false).side == .downstream)
        #expect(sw.caret(at: 3, side: .upstream, size: 2) == SIMD4(60, 0, 2, 40))
        #expect(sw.caret(at: 3, side: .downstream, size: 2) == SIMD4(0, 40, 2, 40))
        #expect(sw.firstBaseline == 32)
        #expect(sw.extent?.0 == 0)
        #expect(sw.extent?.1 == 60)
        #expect(sw.lineSpan(0..<5, linePx: 40)?.1 == 80)
        #expect(sw.blockLines(linePx: 40).count == 2)
        #expect(sw.visibleByteRange(top: 41, bottom: 55) == 3..<6)
        let shape = system.shape(text: "abcde", style: style, maxWidth: 30, pixelScale: 2)
        #expect(system.caretRect(in: shape, utf8Offset: 3, affinity: .upstream, pixelScale: 2) == SIMD4(30, 0, 1.5, 20))
        #expect(system.caretRect(in: shape, utf8Offset: 3, affinity: .downstream, pixelScale: 2) == SIMD4(0, 20, 1.5, 20))
        #expect(system.hitTestUTF8Offset(in: shape, localX: 13, localY: 25, pixelScale: 2) == 4)
        #expect(system.lineEdge(in: shape, utf8Offset: 2, toEnd: true) == TextCursorMove(utf8Offset: 3, affinity: .upstream))
        #expect(system.moveLine(in: shape, utf8Offset: 1, delta: 1)?.utf8Offset == 4)
        #expect(system.selectionRects(in: shape, utf8Range: 2..<4, pixelScale: 2) == [SIMD4(20, 0, 10, 20), SIMD4(0, 20, 10, 20)])
        #expect(system.shapedCount == 0)
    }

    @Test func runtimeMeasurementInvalidationUpdatesIntrinsicLeafSizes() throws {
        let grid = Grid(10, 20)
        let system = TextSystem(config: FontConfig().bundledFonts(false).measurer(grid))
        let rt = Runtime(state: 0, viewport: Vec2(300, 200), pixelScale: 2, textSystem: system) { _, _ in
            row().itemsStart().sizeFull().child(text("hello").key("field"))
        }
        _ = rt.frame(at: 0)
        let first = try #require(rt.element(byKey: "field"))
        #expect(first.rect[2] == 50)
        let oldCount = rt.commitCount
        grid.resize(14)
        rt.invalidateTextMeasurements()
        #expect(rt.hasPendingCommit)
        #expect(rt.element(byKey: "field")?.rect == first.rect)
        _ = rt.frame(at: 0.1)
        #expect(rt.element(byKey: "field")?.target[2] == 70)
        #expect(rt.element(byKey: "field")?.rect[2] == 70)
        #expect(rt.commitCount > oldCount)
        grid.resize(8)
        system.invalidateMeasurements()
        #expect(rt.hasPendingCommit)
        _ = rt.frame(at: 0.2)
        #expect(rt.element(byKey: "field")?.target[2] == 40)
        #expect(rt.element(byKey: "field")?.rect[2] == 40)
        let newCount = rt.commitCount
        _ = rt.frame(at: 0.3)
        #expect(rt.commitCount == newCount)
    }

    @Test func lentMeasurementsHonorProviderFallbackAndInvalidation() throws {
        let grid = Grid(8, 16)
        let s = TextSystem(config: FontConfig().measurer(grid))
        let native = TextSystem(config: FontConfig())
        let style = TextStyle(size: 14)
        #expect(s.hasMeasurer)
        #expect(!native.hasMeasurer)
        let old = s.lend {
            #expect(TextMeasure.measure("hello", style: style) == Vec2(40, 16))
            #expect(TextMeasure.advance("hello", style: style) == 40)
            let widths = TextMeasure.contentWidths("abcd", style: style)
            #expect(widths.min == 8)
            #expect(widths.max == 32)
            let lines = TextMeasure.measureLinesWith("abcdef", style: style, maxWidth: 24,
                                                     options: RichLayoutOptions().wrappingAnywhere())
            #expect(lines.map(\.0) == [0..<3, 3..<6])
            #expect(lines.map(\.1) == [12.8, 28.8])
            return fontEpoch()
        }
        #expect(s.shapedCount == 0)
        let fallback = s.lend { TextMeasure.measure("שלום", style: style) }
        let expected = native.lend { TextMeasure.measure("שלום", style: style) }
        #expect(fallback == expected)
        #expect(s.measure("same", style: style, maxWidth: nil, pixelScale: 1).x == 32)
        grid.resize(12)
        s.invalidateMeasurements()
        #expect(s.measure("same", style: style, maxWidth: nil, pixelScale: 1).x == 48)
        s.lend {
            #expect(TextMeasure.measure("hello", style: style).x == 60)
            #expect(fontEpoch() != old)
            #expect(fontEpoch() != native.lend { fontEpoch() })
        }
        var rich = style
        rich.textIndent = 4
        #expect(s.shape(text: "ab", style: rich, maxWidth: nil, pixelScale: 1).custom == nil)
        let runs = [TextSpan("ab", color: .white)]
        #expect(s.shape(text: "ab", spans: runs, style: style, maxWidth: nil, pixelScale: 1).custom == nil)
        s.setMeasurer(nil)
        #expect(!s.hasMeasurer)
    }

    #if !os(WASI)
    @Test func isolatedCollectionsKeepNamesLanguagesAndEpochsLocal() throws {
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        let plex = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular")))
        withFonts([], sans: "Outer", mono: "Outside") {
            let epoch = fontEpoch()
            let a = TextSystem.withConfig(FontConfig().fonts([inter]).families("Inter", "ui-monospace")
                .systemFonts(false).emojiFamily("MockEmojiA").scriptFallback("Hebr", "MockA").language("ja"))
            let b = TextSystem.withConfig(FontConfig().withFont(plex).families("IBM Plex Mono", "IBM Plex Mono")
                .systemFonts(false).emojiFamily("MockEmojiB").scriptFallback("Hebr", "MockB").language("ko"))
            #expect(a.isIsolated && b.isIsolated)
            #expect(!a.systemFontsAllowed && !b.systemFontsAllowed)
            #expect(a.families().sans == "Inter")
            #expect(b.families().mono == "IBM Plex Mono")
            #expect(a.emojiFamily == "MockEmojiA" && b.emojiFamily == "MockEmojiB")
            #expect(a.scriptFallback("Hebr") == ["MockA"])
            #expect(b.scriptFallback("Hebr") == ["MockB"])
            #expect(a.language == "ja")
            #expect(b.language == "ko")
            func width(_ system: TextSystem, _ text: String, _ family: FontFamily = .systemUI) -> Float {
                system.measure(text, style: .init(size: 14, family: family), maxWidth: nil, pixelScale: 1).x
            }
            #expect(width(a, "mmmm") > width(a, "iiii"))
            #expect(abs(width(b, "mmmm") - width(b, "iiii")) < 0.05)
            #expect(a.setFamilies(sans: "Inter", mono: "Inter"))
            #expect(a.setEmojiFamily("Changed"))
            #expect(a.setScriptFallback("Arab", "MockArabic"))
            #expect(b.families().sans == "IBM Plex Mono")
            #expect(b.emojiFamily == "MockEmojiB")
            #expect(b.scriptFallback("Arab").isEmpty)
            #expect(width(a, "iiii mmmm") == width(a, "iiii mmmm", .systemMono))
            #expect(width(a, "iiii mmmm") == width(a, "iiii mmmm", .custom("Courier New")))
            #expect(a.addFontBytes(plex) == ["IBM Plex Mono"])
            #expect(a.addFontBytes(Data("wOF2corrupt".utf8)).isEmpty)
            #expect(a.setFamilies(sans: "Inter", mono: "IBM Plex Mono"))
            #expect(abs(width(a, "mmmm", .monospace) - width(a, "iiii", .monospace)) < 0.05)
            #expect(a.resolvedFamily(for: .monospace) == "IBM Plex Mono")
            #expect(fontEpoch() == epoch)
            #expect(FontFamiliesRegistry.currentFamilies().sans == "Outer")
        }
    }

    @Test func lazyPUARangesAndLateRegistration() throws {
        let inter = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular")))
        let plex = try Data(contentsOf: #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular")))
        let lazy = LazyPUAFonts()
        #expect(lazy.register([inter, inter, Data()]))
        #expect(!lazy.register([inter]))
        let generation = lazy.epoch
        lazy.materialize { _ in
            #expect(lazy.register([plex]))
            return ["A"]
        }
        #expect(lazy.hasPending)
        #expect(lazy.epoch == generation + 1)
        #expect(lazy.materializedFamilies == ["A"])
        lazy.materialize { _ in ["A", "B"] }
        #expect(!lazy.hasPending)
        #expect(lazy.materializedFamilies == ["A", "B"])
        let text = "a\u{E000}\u{F8ff}b\u{F0000}\u{10FFFD}"
        #expect(puaRanges(text) == [1..<7, 8..<16])
        #expect(!containsPUA("abc\u{10FFFF}"))
        let s = TextSystem(config: FontConfig().fonts([inter]).lazyPUAFonts([plex]).systemFonts(false))
        let before = s.currentFontEpoch
        _ = s.measure("abc", style: .init(size: 14), maxWidth: nil, pixelScale: 1)
        #expect(s.currentFontEpoch == before)
        _ = s.measure(text, style: .init(size: 14), maxWidth: nil, pixelScale: 1)
        #expect(s.currentFontEpoch != before)
        #expect(s.lazyPUAFamilies(for: text).names == ["IBM Plex Mono"])
        #expect(s.lazyPUAFamilies(for: "abc").names.isEmpty)
    }
    #endif
}

extension TextMeasurerParityTests {
    @MainActor @Test func snapshotUsesLogicalHostMetricsAndClampedRows() throws {
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Grid()))
        let rt = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 2, textSystem: system) { _, _ in
            col().size(200, 200)
                .child(text("hello").key("plain").color(.white))
                .child(text("hi").key("centered").size(100, 20).textAlign(.center))
                .child(text("line1\nline2\nline3").key("clamped").size(120, 80).maxLines(2))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        #expect(system.glyphAtlas.rasterized == 0)
        let run = try #require(snap.textRuns("plain").first)
        #expect(run.display == "hello")
        #expect(run.bytes == 0..<5)
        #expect(run.baselineOrigin == Vec2(0, 16))
        #expect(run.color == .white)
        #expect(!run.rtl && !run.redacted && !run.placeholder)
        #expect(!run.resolvedFamily.isEmpty)
        #expect(run.clusters.count == 5)
        for (index, cluster) in run.clusters.enumerated() {
            #expect(cluster.bytes == index..<(index + 1))
            #expect(cluster.x == Float(index) * 10)
            #expect(cluster.advance == 10)
        }
        #expect(snap.textRuns("centered").first?.baselineOrigin == Vec2(40, 36))
        let clamped = snap.textRuns("clamped")
        #expect(clamped.map(\.display) == ["line1\nline2…", "line1\nline2…"])
        #expect(clamped.map(\.bytes) == [0..<5, 6..<14])
        #expect(clamped.last?.clusters.last?.bytes == 11..<14)
    }

    @MainActor @Test func minimalHostWithoutClustersStillEmitsSingleRun() throws {
        final class Minimal: TextMeasurer {
            func layout(_ request: TextMeasureRequest) -> MeasuredText? {
                MeasuredText(lines: [MeasuredLine(bytes: 0..<request.display.utf8.count, top: 0, height: 20,
                                                 baseline: 16, advance: Float(request.display.count * 10))])
            }
        }
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Minimal()))
        let rt = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 2, textSystem: system) { _, _ in
            text("hello").key("plain").size(70, 20)
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        let run = try #require(snap.textRuns("plain").first)
        #expect(run.clusters == [PaintCluster(bytes: 0..<5, x: 0, advance: 50)])
    }

    @MainActor @Test func snapshotFieldsReuseHostSelectionAndFallbackGeometry() throws {
        struct State {
            var edit = TextEdit("hello world")
            var secret = TextEdit("s3cr3t!")
            var empty = TextEdit()
        }
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Grid()))
        let rt = Runtime(state: State(), viewport: Vec2(220, 260), pixelScale: 2, textSystem: system) { _, _ in
            col()
                .child(textInput(key: "selected", \State.edit).color(.black).size(180, 24)
                    .selectionStyle(SelectionStyle(highlight: .black).ink(.white)))
                .child(textInput(key: "secure", \State.secret).singleLine().secure().size(120, 24))
                .child(textInput(key: "blank", \State.empty).size(120, 24).placeholder("Type here"))
                .child(textInput(key: "rtl", \State.empty).size(120, 24).placeholder("שלום"))
                .child(text("alpha beta").key("mark").size(180, 30).color(.black)
                    .textHighlight(TextHighlight(6..<10, bg: .black, fg: .white)))
                .child(text("abcdefghij").key("trunc").size(40, 24).truncate())
                .child(text("abcdefghij").key("trunc_narrow").size(5, 24).truncate())
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frameSnapshot(at: 0)
        rt.update(at: 0.1) { state, tx in
            state.edit.setSelection(anchor: 2, focus: 7)
            tx.focus("selected")
        }
        let snap = rt.frameSnapshot(at: 0.1).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        #expect(system.glyphAtlas.rasterized == 0)
        let runs = snap.textRuns("selected")
        #expect(runs.map(\.bytes) == [0..<2, 2..<7, 7..<11])
        #expect(runs.map(\.baselineOrigin.x) == [0, 20, 70])
        #expect(runs.map(\.color) == [.black, .white, .black])
        let secret = try #require(snap.textRuns("secure").first)
        #expect(secret.redacted)
        #expect(secret.display == "•••••••")
        #expect(snap.textRuns("blank").first?.display == "Type here")
        #expect(snap.textRuns("blank").first?.placeholder == true)
        #expect(snap.textRuns("rtl").first?.display == "שלום")
        #expect(snap.textRuns("rtl").first?.rtl == true)
        let marked = snap.textRuns("mark")
        #expect(marked.map(\.bytes) == [0..<6, 6..<10])
        #expect(marked.map(\.color) == [.black, .white])
        #expect(marked.map(\.baselineOrigin.x) == [0, 60])
        #expect(!snap.fills("highlight").isEmpty)
        let exact = snap.textRuns("trunc")
        #expect(exact.map(\.display) == ["abc…"])
        let node = try #require(rt.flatNodes.first { $0.key == "trunc" })
        #expect(rt.nodeTextLayouts[node.nodeId]?.box.shaped.elided == TextElision(head: 3, tail: 10))
        #expect(snap.textRuns("trunc_narrow").map(\.display) == ["a…"])
        let narrowIndex = try #require(snap.commands.firstIndex {
            if case .text(let run) = $0 { return run.key == "trunc_narrow" }
            return false
        })
        #expect(snap.commands[..<narrowIndex].contains {
            if case .pushClip(let clip) = $0 { clip.rect.z == 5 } else { false }
        })
    }
}

extension TextMeasurerParityTests {
    @MainActor @Test func isolatedRuntimeFamilyUpdatesStayLocal() {
        let first = TextSystem(config: FontConfig().families("One", "Mono").emojiFamily("Smile"))
        let second = TextSystem(config: FontConfig().families("Two", "Other"))
        let publicScripts = ScriptFontsRegistry.snapshot()
        let choice = FontFamiliesRegistry.windowChoice?.epoch
        let rt = Runtime(state: 0, viewport: Vec2(120, 60), pixelScale: 1, textSystem: first) { _, _ in
            text("text")
        }
        _ = rt.frame(at: 0)
        #expect(rt.emojiFamily == "Smile")
        rt.setEmojiFamily("Smile")
        #expect(!rt.hasPendingCommit)
        rt.setEmojiFamily("  Emoji  ")
        #expect(rt.emojiFamily == "Emoji")
        #expect(rt.hasPendingCommit)
        rt.setFontFamilies("Test", "Mono")
        #expect(rt.fontFamilies.sans == "Test")
        rt.setScriptFallback("Arab", family: "Naskh")
        #expect(rt.scriptFallback("Arab") == ["Naskh"])
        rt.update { _, tx in
            tx.setEmojiFamily(nil)
            tx.setScriptFallbacks([("Hang", "Gothic"), ("Hang", "Text")])
            tx.setScriptFallback("Hani", family: "Serif Chinese")
        }
        #expect(rt.emojiFamily == nil)
        #expect(rt.scriptFallback("Arab").isEmpty)
        #expect(rt.scriptFallback("Hang") == ["Gothic", "Text"])
        #expect(rt.scriptFallback("Hani") == ["Serif Chinese"])
        #expect(second.families().sans == "Two")
        #expect(second.emojiFamily == nil)
        #expect(second.scriptFallback("Hani").isEmpty)
        #expect(FontFamiliesRegistry.windowChoice?.epoch == choice)
        #expect(ScriptFontsRegistry.snapshot().map == publicScripts.map)
    }
}

extension TextMeasurerParityTests {
    @MainActor @Test func editingUsesCustomStopsForClickDragNavigationScrollAndIME() throws {
        struct Model {
            var multi = TextEdit("abcd\nef")
            var single = TextEdit("0123456789")
            var empty = TextEdit()
        }
        let grid = Grid()
        let system = TextSystem(config: FontConfig().systemFonts(false).measurer(grid))
        let rt = Runtime(state: Model(), viewport: Vec2(240, 140), pixelScale: 1, textSystem: system) { _, _ in
            col().wFull().itemsStart()
                .child(textInput(key: "multi", \Model.multi).size(200, 60))
                .child(textInput(key: "single", \Model.single).singleLine().size(50, 20))
                .child(textInput(key: "empty", \Model.empty).size(120, 20).placeholder("type here"))
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        #expect(system.shapedCount == 0)
        #expect(grid.seen.contains("type here"))
        let multi = try #require(rt.element(byKey: "multi")).rect
        func locate(_ x: Float) -> Vec2 { Vec2(multi[0] + x, multi[1] + 10) }
        rt.pointerDown(at: locate(31), at: 0.01)
        rt.pointerUp(at: locate(31), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.multi.cursor == 3)
        for (index, key) in [Key.home, .end, .arrowDown, .arrowUp].enumerated() {
            let now = Double(index) * 0.02 + 0.04
            _ = rt.keyDown(KeyEvent(key: key), at: now)
            _ = rt.frame(at: now + 0.01)
            #expect(rt.state.multi.cursor == [0, 4, 7, 4][index])
        }
        rt.pointerDown(at: locate(10), at: 0.50)
        rt.pointerMove(to: locate(30), at: 0.51)
        rt.pointerUp(at: locate(30), at: 0.52)
        _ = rt.frame(at: 0.53)
        #expect(rt.state.multi.anchor == 1)
        #expect(rt.state.multi.cursor == 3)
        _ = rt.ime(.preedit(ImePreedit(text: "xy", cursorUTF8: 2..<2)), at: 0.54)
        _ = rt.frame(at: 0.55)
        #expect(rt.state.multi.preedit?.text == "xy")
        #expect(grid.seen.contains { $0.contains("xy") })
        _ = rt.ime(.preedit(ImePreedit(text: "")), at: 0.56)
        _ = rt.frame(at: 0.57)
        let single = try #require(rt.element(byKey: "single")).rect
        let point = Vec2(single[0] + 5, single[1] + 10)
        rt.pointerDown(at: point, at: 0.60)
        rt.pointerUp(at: point, at: 0.61)
        _ = rt.frame(at: 0.62)
        _ = rt.keyDown(KeyEvent(key: .end), at: 0.63)
        _ = rt.frame(at: 0.64)
        #expect(rt.state.single.cursor == 10)
        let caret = try #require(rt.element(byKey: "single")?.caret)
        #expect((40...51).contains(caret[0] - single[0]))
        #expect(system.shapedCount == 0)
    }

    @MainActor @Test func providerDeclinesRichAndBidiAndCannotReadSecretsOrOverrideAppGeometry() throws {
        struct Model {
            var secret = TextEdit("hunter2")
            var custom = TextEdit("hi")
        }
        let grid = Grid()
        let config = FontConfig().systemFonts(false)
        let custom = TextSystem(config: config.measurer(grid))
        func make(_ system: TextSystem) -> Runtime<Model> {
            let geom = TextGeometryLine(range: 0..<2, rect: [0, 0, 100, 30], carets: [0, 50, 100])
            return Runtime(state: Model(), viewport: Vec2(300, 220), pixelScale: 1, textSystem: system) { _, _ in
                col().itemsStart()
                    .child(rich("bold", [RichSpan(0..<4).bold()]).key("rich"))
                    .child(text("שלום").key("bidi"))
                    .child(textInput(key: "secret", \Model.secret).secure().singleLine().size(120, 20))
                    .child(textInput(key: "custom", \Model.custom).size(100, 30).textGeometry([geom]))
            }
        }
        let rt = make(custom)
        let native = make(TextSystem(config: config))
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        _ = native.frame(at: 0)
        for key in ["rich", "bidi"] {
            let leaf = try #require(rt.element(byKey: key))
            #expect(leaf.rect == native.element(byKey: key)?.rect)
        }
        #expect(!grid.seen.contains("bold"))
        #expect(grid.seen.contains("•••••••"))
        #expect(!grid.seen.contains { $0.contains("hunter") })
        let secret = try #require(rt.element(byKey: "secret")).rect
        let point = Vec2(secret[0] + 15, secret[1] + 10)
        rt.pointerDown(at: point, at: 0.1)
        rt.pointerUp(at: point, at: 0.2)
        _ = rt.frame(at: 0.21)
        _ = rt.keyDown(KeyEvent(key: .end), at: 0.22)
        _ = rt.frame(at: 0.23)
        #expect(rt.state.secret.cursor == 7)
        #expect(!grid.seen.contains { $0.contains("hunter") })
        let field = try #require(rt.element(byKey: "custom")).rect
        let hit = Vec2(field[0] + 45, field[1] + 15)
        rt.pointerDown(at: hit, at: 0.3)
        rt.pointerUp(at: hit, at: 0.4)
        _ = rt.frame(at: 0.41)
        #expect(rt.state.custom.cursor == 1)
        let snapshot = rt.frameSnapshot(at: 0.42).snapshot
        let row = try #require(snapshot.textRuns("custom").first)
        #expect(row.clusters.map(\.advance) == [50, 50])
        let caret = try #require(snapshot.commands.compactMap { command -> PaintCaret? in
            if case .caret(let cursor) = command, cursor.elementIndex == row.elementIndex { return cursor }
            return nil
        }.first)
        #expect(abs(caret.rect.x - field[0] - 50) < 2)
        #expect(!grid.seen.contains { $0.contains("hunter") })
    }
}

extension TextMeasurerParityTests {
    @MainActor @Test func providerRechecksEachTruncationAndClamp() throws {
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Grid()))
        let rt = Runtime(state: (), viewport: Vec2(200, 240), pixelScale: 1.5, textSystem: system) { _, _ in
            col().sizeFull()
                .child(text("abcdef").key("end").size(40, 20).truncate())
                .child(text("abcdefgh").key("middle").size(50, 20).truncateMiddle())
                .child(text("abcdef").key("head").size(40, 20).truncateHead())
                .child(text("ab\ncd").key("newline").size(100, 40).maxLines(1))
                .child(text("abcdef").key("wrap").size(40, 40).maxLines(1))
                .child(text("abcéfile.txt").key("suffix").size(70, 20).truncateMiddleWith(.tail(4)))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        for (key, display) in [("end", "abc…"), ("middle", "ab…gh"), ("head", "…def"),
                               ("newline", "ab…"), ("wrap", "abc…"), ("suffix", "ab….txt")] {
            let run = try #require(snap.textRuns(key).first, "missing \(key)")
            #expect(run.display == display)
            #expect(run.bytes == 0..<display.utf8.count)
            let node = try #require(rt.flatNodes.first { $0.key == key })
            let shaped = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped)
            #expect(shaped.custom != nil && shaped.elided != nil && shaped.wasTruncated)
            #expect(shaped.drawnText == display)
        }
        #expect(system.glyphAtlas.rasterized == 0)
    }

    @MainActor @Test func providerCanDeclineEitherEllipsisWithoutLosingHardBreaks() throws {
        struct Limited: TextMeasurer {
            let grid = Grid()
            let accept: Int
            func layout(_ request: TextMeasureRequest) -> MeasuredText? {
                if accept >= 1 && request.display.contains("…") { return nil }
                if accept >= 2 && request.display.contains(".") { return nil }
                return grid.layout(request)
            }
        }
        for (index, marker) in ["…", "...", ""].enumerated() {
            let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Limited(accept: index)))
            let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1, textSystem: system) { _, _ in
                col().sizeFull()
                    .child(text("a\n\nb").key("blank").size(100, 80).maxLines(2))
                    .child(text("abcdef").key("truncate").size(50, 20).truncate())
                    .child(text("ab\ncd").key("one").size(100, 40).maxLines(1))
            }
            let snap = rt.frameSnapshot(at: 0).snapshot
            let blank = snap.textRuns("blank")
            #expect(blank.first?.display == "a\n" + marker)
            #expect(blank.map(\.bytes) == (marker.isEmpty ? [0..<1] : [0..<1, 2..<(2 + marker.utf8.count)]))
            #expect(snap.textRuns("one").first?.display == "ab" + marker)
            #expect(snap.textRuns("truncate").first?.display == String("abcde".prefix(5 - marker.count)) + marker)
            let node = try #require(rt.flatNodes.first { $0.key == "blank" })
            let cut = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped.elided)
            #expect(cut.head == 2 && cut.tail == 4 && cut.marker == marker)
            #expect(system.glyphAtlas.rasterized == 0)
        }
    }

    @Test func boundedProviderClampRespectsGraphemesAndLateSuffixes() throws {
        let content = String(repeating: "aé👩‍🚀b", count: 16_000)
        for mode in [TextElide.end, .middle, .head] {
            let grid = Grid()
            let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(grid))
            var style = TextStyle(size: 14)
            style.wrap = .wrap
            style.elide = mode
            style.maxLines = 2
            let shape = system.shape(text: content, style: style, maxWidth: 60, pixelScale: 1, emitGlyphs: false)
            let cut = try #require(shape.elided)
            #expect(shape.custom != nil && shape.lineCount == 2)
            #expect(cut.drawnString(from: content) == shape.drawnText)
            #expect(shape.drawnText.contains("…") && !shape.drawnText.contains("\u{fffd}"))
            #expect(grid.seen.allSatisfy { $0.utf8.count < 2_048 })
            if mode == .middle { #expect(cut.head > 0 && cut.tail < content.utf8.count) }
        }
    }

    @MainActor @Test func disjointCustomLinkClustersSkipTheUnlinkedGap() throws {
        struct Bidi: TextMeasurer {
            func layout(_ request: TextMeasureRequest) -> MeasuredText? {
                guard request.display == "abXYcd" else { return nil }
                let order = [0, 1, 4, 5, 2, 3]
                var clusters: [VisualCluster] = []
                for (index, start) in order.enumerated() {
                    let x = Float(index) * 10
                    clusters.append(.init(bytes: start..<(start + 1), x: x..<(x + 10)))
                }
                return MeasuredText(lines: [MeasuredLine(bytes: 0..<6, end: .endOfText,
                    top: 0, height: 20, baseline: 16, advance: 60, fullAdvance: 60,
                    clusters: clusters, carets: [])])
            }
        }
        struct State {
            var clicked: [String] = []
            var hovered: [String?] = []
        }
        let url = "https://example.com/bidi"
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Bidi()))
        let rt = Runtime(state: State(), viewport: Vec2(200, 80), pixelScale: 1, textSystem: system) { _, _ in
            col().sizeFull().child(text("abXYcd").key("words").size(120, 20)
                .link(TextLink(0..<4, id: url))
                .onLink { state, url, tx in
                    state.clicked.append(url)
                    try? tx.openUrl(url)
                }
                .onLinkHover { state, url, _, _ in state.hovered.append(url) })
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "words" })
        #expect(rt.nodeTextLayouts[node.nodeId]?.box.shaped.custom != nil)
        let point = try #require(rt.elements().first(where: { $0.key == "words" })?.rect)
        for (i, x) in [25, 15, 55, 35].enumerated() {
            let pos = Vec2(point[0] + Float(x), point[1] + 10)
            let t = Double(i) * 0.1
            rt.pointerMove(to: pos, at: t + 0.01)
            _ = rt.frame(at: t + 0.02)
            let hit = x < 20 || x >= 40
            #expect((rt.state.hovered.last ?? nil) == (hit ? url : nil))
            rt.pointerDown(at: pos, at: t + 0.03)
            rt.pointerUp(at: pos, at: t + 0.04)
            _ = rt.frame(at: t + 0.05)
            #expect(rt.takeUrlRequests().map(\.url) == (hit ? [url] : []))
        }
        #expect(rt.state.clicked == [url, url])
    }
}
