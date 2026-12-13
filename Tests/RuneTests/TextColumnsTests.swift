import Testing
@testable import Rune

@Suite("Balanced and sequential text columns")
struct TextColumnsTests {
    static let article = """
        Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi \
        omicron pi rho sigma tau upsilon phi chi psi omega. Étoile 東京 \
        One two three four five six seven eight nine ten eleven twelve thirteen fourteen \
        fifteen sixteen seventeen eighteen nineteen twenty. Apples pears oranges lemons.
        """
    static let body = TextStyle(size: 14, lineHeight: 20)

    @Test func normalizesInactiveAndNonFiniteOptions() {
        #expect(TextColumns(0, 20) == .single)
        #expect(TextColumns(1, 20).policy(.sequential) == .single)
        for invalid: Float in [-12, .nan, .infinity, -0.0] {
            #expect(TextColumns(2, invalid).gap.bitPattern == Float(0).bitPattern)
        }
        let config = TextColumns(3, 18).policy(.sequential)
        #expect(config.isActive && config.columnPolicy == .sequential)
        #expect(config.hashBits().2 != TextColumns(3, 18).hashBits().2)
        let plain: El<Void> = text("short").textColumns(1, 20)
        #expect(!plain.textStyle.usesColumns)
        let empty: El<Void> = el().textColumns(3, 20)
        #expect(empty.textStyle.textColumns == .single)
        let afterStyle: El<Void> = text("story").textColumns(3, 18).font(Self.body)
        #expect(afterStyle.textStyle.usesColumns)
    }

    static func lines(_ n: Int, h: Float = 20) -> [(Float, Float)] {
        (0..<n).map { (Float($0) * h, Float($0 + 1) * h) }
    }

    @Test func minimizesTallestTrackAndFrontLoadsTies() {
        let split = ColumnLayout.partitionBalanced
        #expect(split(Self.lines(4), 2) == [0..<2, 2..<4])
        #expect(split(Self.lines(7), 2) == [0..<4, 4..<7])
        #expect(split(Self.lines(5), 3) == [0..<2, 2..<4, 4..<5])
        let variable: [(Float, Float)] = [(0, 30), (30, 40), (40, 50), (50, 60), (60, 90)]
        #expect(split(variable, 2) == [0..<3, 3..<5])
        #expect(split([(0, 40), (40, 55), (55, 70)], 3) == [0..<1, 1..<3])
        #expect(split(Self.lines(6, h: 22.4), 3) == [0..<2, 2..<4, 4..<6])
    }

    @Test func sequentialKeepsAllOverflowInTheLastColumn() {
        let split = ColumnLayout.partitionSequential
        let rows = Self.lines(8)
        #expect(split(rows, 2, nil) == [0..<8])
        #expect(split(rows, 2, .infinity) == [0..<8])
        #expect(split(rows, 2, 100) == [0..<5, 5..<8])
        #expect(split(rows, 3, 200) == [0..<8])
        #expect(split(rows, 2, 60) == [0..<3, 3..<8])
        #expect(split(rows, 3, 4) == [0..<1, 1..<2, 2..<8])
    }

    @Test func geometryUsesDevicePixelsAndFollowsWritingDirection() throws {
        let system = TextSystem()
        let config = TextColumns(2, 20)
        let pair = system.layoutColumns(Self.article, style: Self.body, scale: 2,
                                        maxWidth: 680, columns: config)
        try #require(pair.columnCount == 2)
        #expect(pair.gapPx == 40 && pair.colWidth == 320)
        #expect(pair.columns[0].x == 0 && pair.columns[1].x == 360)
        #expect(pair.columns[0].lines.upperBound == pair.columns[1].lines.lowerBound)
        #expect(pair.columns[1].lines.upperBound == pair.layout.lineCount)
        #expect(pair.height < pair.layout.size.y * 2)
        #expect(pair.columnForX(340) == pair.columns[0])
        let rtl = system.layoutColumns(Self.article, style: Self.body, maxWidth: 340,
                                       columns: config, options: .init(direction: .rtl))
        try #require(rtl.columnCount == 2)
        #expect(rtl.isRTL)
        #expect(rtl.columns[0].x == 180 && rtl.columns[1].x == 0)
        #expect(rtl.columnForX(170) == rtl.columns[1])
        let sequential = config.policy(.sequential)
        let tall = system.layoutColumns(Self.article, style: Self.body,
                                        maxWidth: 340, columns: sequential)
        #expect(tall.columnCount == 1)
        let short = system.layoutColumns(Self.article, style: Self.body,
                                         maxWidth: 340, maxHeight: 60, columns: sequential)
        try #require(short.columnCount == 2)
        #expect(short.columns[0].height <= 60.5)
        #expect(short.columns[1].lines.upperBound == short.layout.lineCount)
    }

    @Test func hitClampsToTheChosenTrackAndCaretCrossesAtTheSoftBreak() throws {
        let system = TextSystem()
        let layout = system.layoutColumns(Self.article, style: Self.body,
                                          maxWidth: 344, columns: TextColumns(2, 24))
        let projected = layout.projected()
        try #require(layout.columnCount == 2)
        let c0 = layout.columns[0], c1 = layout.columns[1]
        let split = c1.byteRange.lowerBound
        func hit(_ x: Float, _ y: Float = 10) -> Int {
            system.hitTestUTF8Offset(in: projected, localX: x, localY: y, pixelScale: 1)
        }
        #expect(hit(12) < split)
        #expect(hit(c1.x + 12) >= split)
        #expect(hit(c1.x + 2, -20) >= split)
        #expect(hit(c0.colWidth + 4) < split)
        #expect(hit(c1.x - 4) >= split)
        let up = system.caretRect(in: projected, utf8Offset: split, affinity: .upstream, pixelScale: 1)
        let down = system.caretRect(in: projected, utf8Offset: split, affinity: .downstream, pixelScale: 1)
        #expect(up.x <= c0.colWidth + 1)
        #expect(down.x >= c1.x - 1)
        #expect(up.y > down.y)
        let last = projected.lineUTF8Range(at: c0.lines.upperBound - 1).lowerBound
        let next = try #require(system.moveLine(in: projected, utf8Offset: last, delta: 1))
        let nextX = try #require(next.goalX)
        #expect(next.utf8Offset >= split && nextX >= c1.x - 1)
        let prev = try #require(system.moveLine(in: projected, utf8Offset: next.utf8Offset, delta: -1, goalX: next.goalX))
        let prevX = try #require(prev.goalX)
        #expect(prev.utf8Offset < split && prevX <= c0.colWidth + 1)
    }

    @Test func byteRangeRectsAndGlyphOriginsNeverBridgeTheGutter() throws {
        let system = TextSystem()
        let layout = system.layoutTextColumns(Self.article, style: Self.body,
                                              columns: TextColumns(2, 24), scale: 2,
                                              breakWidth: 688, trackWidth: 688, emitGlyphs: true)
        let projected = layout.projected()
        let boxes = system.selectionRects(in: projected, utf8Range: 0..<Self.article.utf8.count, pixelScale: 2)
        #expect(boxes.contains { $0.x < 2 })
        #expect(boxes.contains { $0.x >= 183 })
        #expect(boxes.allSatisfy { $0.x + $0.z <= 161 || $0.x >= 183 })
        #expect(projected.drawnText == Self.article)
        #expect(projected.glyphs.count == layout.layout.glyphs.count)
        #expect(projected.glyphs.contains { $0.rect.x >= 183 })
        #expect(projected.glyphs.allSatisfy { $0.rect.x + $0.rect.z <= 166 || $0.rect.x >= 177 })
        let empty = system.layoutColumns("", style: Self.body, maxWidth: 344, columns: TextColumns(2, 24))
        #expect(empty.width == 0)
        let one = system.layoutColumns("One", style: Self.body, maxWidth: 344, columns: TextColumns(2, 24))
        #expect(one.columnCount == 1)
    }

    @Test func draggingBetweenColumnsCopiesOneAuthoredUTF8Range() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 400), pixelScale: 2) { _, _ in
            col().w(400).child(text(Self.article).key("article").font(Self.body)
                .w(344).textColumns(2, 24).selectable())
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "article" })
        let shaped = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped)
        let columns = try #require(shaped.columns)
        try #require(columns.columnCount == 2)
        let origin = Vec2(node.targetRect.x, node.targetRect.y)
        let a = Vec2(origin.x + 10, origin.y + 10)
        let b = Vec2(origin.x + 238, origin.y + 31)
        rt.pointerDown(at: a, at: 0.02)
        rt.pointerMove(to: b, at: 0.04)
        rt.pointerUp(at: b, at: 0.06)
        _ = rt.frame(at: 0.08)
        let range = try #require(rt.textSelection()?.range)
        let split = columns.columns[1].byteRange.lowerBound
        #expect(range.lowerBound < split && range.upperBound > split)
        let selected = try #require(rt.selectedText())
        #expect(selected == String(decoding: Array(Self.article.utf8)[range], as: UTF8.self))
        #expect(!selected.contains("\t"))
    }

    @Test func spanningLinkHasOneIdentityAndNoGutterHit() throws {
        let rt = Runtime<[String]>(state: [], viewport: Vec2(400, 400)) { _, _ in
            col().w(400).child(text(Self.article).key("story").font(Self.body).w(344).textColumns(2, 24)
                .link(TextLink(0..<Self.article.utf8.count, id: "story-link"))
                .onLink { state, id in state.append(id) })
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "story" })
        let links = try #require(rt.linkBoxesByPath[node.path])
        try #require(links.count == 1)
        let rects = links[0].windowRects
        let left = node.targetRect.x
        #expect(rects.contains { $0.x >= left + 183 })
        #expect(rects.contains { $0.x < left + 2 })
        #expect(rects.allSatisfy { $0.x + $0.z <= left + 161 || $0.x >= left + 183 })
        for x: Float in [12, 172, 200] {
            let pos = Vec2(left + x, node.targetRect.y + 10)
            #expect((rt.linkIndex(atPath: node.path, at: pos) != nil) == (x != 172))
            let t = Double(x) * 0.1
            rt.pointerDown(at: pos, at: t)
            rt.pointerUp(at: pos, at: t + 0.02)
        }
        #expect(rt.state == ["story-link", "story-link"])
    }

    @Test func columnsDisableLiveBindingsInBothBuilderOrders() throws {
        let live = LiveText("live value")
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 800)) { _, _ in
            col().w(400)
                .child(text(Self.article).key("first").w(344).liveText(live).textColumns(2, 24))
                .child(text(Self.article).key("second").w(344).textColumns(2, 24).liveText(live))
        }
        _ = rt.frame(at: 0)
        for id in ["first", "second"] {
            let node = try #require(rt.flatNodes.first { $0.key == id })
            #expect(node.el.liveText == nil)
            #expect(node.el.plainText == Self.article)
            #expect(rt.nodeTextLayouts[node.nodeId]?.box.shaped.columns?.columnCount == 2)
        }
    }

    @Test func lineLimitIsSharedByColumnsAndEllipsisBelongsToTheLastLine() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(500, 350), pixelScale: 2) { _, _ in
            col().size(500, 350).itemsStart()
                .child(text(Self.article).key("clamped").font(Self.body).w(344).textColumns(2, 24).maxLines(4))
                .child(text(Self.article).key("percentage").font(Self.body).w(344).hFrac(0.2).py(5)
                    .textColumnsWith(2, 24, .sequential))
        }
        _ = runtime.frame(at: 0)
        let node = try #require(runtime.flatNodes.first { $0.key == "clamped" })
        let box = try #require(runtime.nodeTextLayouts[node.nodeId]?.box)
        let clamped = try #require(box.shaped.columns)
        #expect(clamped.layout.lineCount == 4)
        #expect(clamped.columns.map(\.lines) == [0..<2, 2..<4])
        #expect(clamped.layout.drawnText.hasSuffix("…"))
        #expect(box.shaped.elided != nil)
        #expect(clamped.columns.last?.x == 368)
        let sequential = try #require(runtime.flatNodes.first { $0.key == "percentage" })
        let seqBox = try #require(runtime.nodeTextLayouts[sequential.nodeId]?.box)
        let seq = try #require(seqBox.shaped.columns)
        #expect(seq.columns.count == 2)
        #expect(seq.columns.first?.lines == 0..<3)
        #expect(seq.columns.first?.height == 120)
    }

    @Test func resizingRebreaksTheSameStackAndTrackChangesAffectLiveChecking() throws {
        struct State {
            var width: Float = 344
            var count = 2
        }
        let rt = Runtime(state: State(), viewport: Vec2(560, 500), pixelScale: 2) { s, _ -> El<State> in
            col().size(560, 500).itemsStart()
                .child(text(Self.article).key("story").font(Self.body).size(s.width, 300)
                    .textColumns(s.count, 24))
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "story" })
        let narrow = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped.columns)
        let shapes = rt.textSystem.shapedCount
        let breaks = rt.textSystem.rebrokenCount
        rt.update { s, tx in s.width = 460; tx.instant() }
        _ = rt.frame(at: 1.0 / 60.0)
        let wider = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        let wide = try #require(wider.shaped.columns)
        #expect(rt.textSystem.shapedCount == shapes)
        #expect(rt.textSystem.rebrokenCount > breaks)
        #expect(wide.layout.lineCount < narrow.layout.lineCount)
        #expect(wide.columns.last?.x == 484)
        let before = rt.viewPrint()
        rt.update { s, tx in s.count = 3; tx.instant() }
        _ = rt.frame(at: 2.0 / 60.0)
        let after = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        #expect(after.shapeKey != wider.shapeKey)
        #expect(after.shaped.columns?.columnCount == 3)
        #expect(before.firstDifference(against: rt.viewPrint())?.what == "text columns")
    }

    @Test func runtimeCommitsTheSameHeightAsMeasurement() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(500, 1600), pixelScale: 2) { _, _ in
            col().w(500)
                .child(text(Self.article).key("balanced").font(Self.body).w(344).textColumns(2, 24).selectable())
                .child(text(Self.article).key("shrink").font(Self.body).maxW(344).textColumns(2, 24))
                .child(text(Self.article).key("auto").font(Self.body).w(344).textColumnsWith(2, 24, .sequential))
                .child(text(Self.article).key("capped").font(Self.body).w(344).h(68).py(4).textColumnsWith(2, 24, .sequential))
        }
        _ = rt.frame(at: 0)
        func layout(_ key: String) throws -> (Float, ColumnLayout) {
            let node = try #require(rt.flatNodes.first { $0.key == key })
            let box = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
            return (node.targetRect.height, try #require(box.shaped.columns))
        }
        let (height, cl) = try layout("balanced")
        #expect(cl.columnCount == 2)
        #expect(height < cl.layout.size.y)
        #expect(abs(height - cl.height / 2) <= 1)
        let (shrink, two) = try layout("shrink")
        #expect(two.columnCount == 2)
        #expect(abs(shrink - two.height / 2) <= 1)
        let (_, tall) = try layout("auto")
        #expect(tall.columnCount == 1)
        let (_, capped) = try layout("capped")
        try #require(capped.columnCount == 2)
        #expect(capped.columns[0].height <= 121)
    }
}
