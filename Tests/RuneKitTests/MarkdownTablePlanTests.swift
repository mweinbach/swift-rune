import Foundation
import Testing
import RuneRef
@testable import Rune
@testable import RuneKit

@Suite("Markdown tables built by virtual row")
@MainActor
struct MarkdownTablePlanTests {
    private let source = "| Name | Role | Score |\n"
        + "| :--- | :---: | ---: |\n"
        + "| [Ada](https://example.com) | **Writer** | 42 |\n"
        + "| Jo | A longer description with enough words to wrap across several lines in a narrow column | 7 |\n"

    private nonisolated static func stack<S>(_ plan: TablePlan<S>) -> El<S> {
        var rows = col().child(plan.renderHeader())
        for index in 0..<plan.bodyRowCount {
            rows = rows.child(plan.renderBodyRow(index))
        }
        return plan.wrapRows(rows)
    }

    private nonisolated static func virtualRows(_ plan: TablePlan<Void>, estimate: Float) -> El<Void> {
        let list: El<Void> = col().key("rows").growth().virtualRows(
            plan.bodyRowCount + 1, estimate, key: { _, i in plan.rowKey(i) },
            build: { _, i in i == 0 ? plan.renderHeader() : plan.renderBodyRow(i - 1) }
        )
        return plan.wrapRows(list)
    }

    private func cell(_ elements: [ElementInfo], group: String, row: String, column: Int) throws -> ElementInfo {
        try #require(elements.first {
            $0.path.contains(group) && $0.path.hasSuffix("/@\(row)/@c\(column)")
        }, "Missing \(group)/\(row)/c\(column)")
    }

    @Test func proportionalColumnsUseOneFractionEvenAtNearlyNaturalWidth() {
        let extra: Float = 1 / 2048
        let widths = MarkdownTableGeometry.autoLayoutColumns(
            natural: [40 + extra, 40], fit: [40, 40], avail: 80 + extra / 2,
            fullWidth: false, shrink: .proportional
        )
        #expect(widths == [40 + extra / 2, 40])

        // Preserve the same rounding at a line break as the row estimates.
        let narrow = MarkdownTableGeometry.autoLayoutColumns(
            natural: [12, 13], fit: [10, 8], avail: 21, fullWidth: true, shrink: .proportional
        )
        let fraction: Float = 3 / 7
        #expect(narrow == [10 + 2 * fraction, 8 + 5 * fraction])
    }

    @Test func estimatesCountExplicitBreaksBetweenDecodedScalars() throws {
        let style = MarkdownStyle.neutral(dark: false)
        let md = Markdown("| Text |\n| --- |\n| A&#13;&#10;B |\n| A&#10;B |\n| AB |\n| End |\n")
        let plan = try #require(md.tablePlan(0, style: style))
        let crlf = plan.estimateRowHeight(0, width: 1_000)
        let lf = plan.estimateRowHeight(1, width: 1_000)
        let single = plan.estimateRowHeight(2, width: 1_000)
        #expect(crlf == lf)
        #expect(abs(crlf - single - (style.tableFont ?? style.body).linePx()) < 0.01)
    }

    @Test func uncachedRowsResolveLinkPolicyOnceDuringMeasurement() throws {
        let calls = Live<Float>(0)
        let md: MarkdownView<Void> = Markdown(source).linkTargets { _ in
            calls.storeQuiet(calls.get() + 1)
            return true
        }.onInlineText { _, _ in InlineDecorations<Void>() }
        let plan = try #require(md.tablePlan(0, style: .neutral(dark: false)))
        #expect(plan.bodyRowCount == 2)
        #expect(calls.get() == 1)
    }

    @Test func emptyDecorationsLeaveEmptyCellsAtTheirNaturalWidth() throws {
        let markdown = Markdown("| A | |\n| --- | --- |\n| B | |\n")
        let decorated: MarkdownView<Void> = markdown.onInlineText { _, _ in InlineDecorations<Void>() }
        let style = MarkdownStyle.neutral(dark: false)
        let plain = try #require(markdown.tablePlan(0, style: style))
        let plan = try #require(decorated.tablePlan(0, style: style))
        #expect(plan.columnWidths.count == 2)
        #expect(plan.columnWidths == plain.columnWidths)
    }

    @Test func plannedGeometryAndSourceDoNotDependOnMountOrder() throws {
        let style = MarkdownStyle.neutral(dark: false).tableFullWidth(true)
        let md = Markdown("Intro\n\n" + source + "\nOutro").blockKeys([(7, "people")])
        for index in [-1, 0, 2, 9] {
            #expect(md.tablePlan(index, style: style) == nil)
        }
        let plan = try #require(md.tablePlan(1, style: style))
        #expect(plan.bodyRowCount == 2)
        #expect(plan.rowKey(0) == "people/th")
        #expect(plan.rowKey(2) == "people/r1")
        #expect(plan.source == String(source.dropLast()))
        #expect(plan.columnWidths.count == 3)
        let shared = plan
        #expect(shared === plan)
        #expect(plan.estimateRowHeight(1, width: 180) > plan.estimateRowHeight(1, width: 1_500))
        #expect(plan.estimateRowHeight(0, width: .nan).isFinite)
        #expect(plan.estimateRowHeight(2, width: 250) == 0)
        #expect(plan.estimateRowHeight(-1, width: 250) == 0)
        let rt = Runtime<Void>(state: (), viewport: Vec2(280, 400)) { _, _ in
            col().w(280).child(shared.renderBodyRow(1))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "r1") != nil)
        #expect(rt.element(byKey: "th") == nil && rt.element(byKey: "r0") == nil)
    }

    @Test(arguments: [TableShrink.proportional, .widestFirst], [false, true])
    func piecesShareColumnSizesRulesAndRoles(shrink: TableShrink, wide: Bool) throws {
        let style = MarkdownStyle.neutral(dark: false).tableOutline(nil).tableFullWidth(true)
            .tableShrink(shrink).textWidth(360)
        let md = Markdown(source).scrollWide(wide)
        let plan = try #require(md.tablePlan(0, style: style))
        let rt = Runtime<Void>(state: (), viewport: Vec2(360, 1_200)) { _, _ in
            col().w(360).child(md.render(style).key("whole")).child(Self.stack(plan).key("pieces"))
        }
        _ = rt.frame(at: 0)
        let elements = rt.elements()
        for row in ["th", "r0", "r1"] {
            for j in 0..<3 {
                let whole = try cell(elements, group: "whole", row: row, column: j)
                let part = try cell(elements, group: "pieces", row: row, column: j)
                #expect(whole.role == part.role)
                #expect(part.role == (row == "th" ? .columnHeader : .gridCell))
                for axis in [0, 2, 3] {
                    #expect(abs(whole.rect[axis] - part.rect[axis]) < 0.01, "\(row) column \(j) axis \(axis)")
                }
            }
        }
        for key in ["s0", "s1", "s-end"] {
            #expect(elements.filter { $0.key == key }.count == 2)
        }
    }

    @Test func headerClosesAnEmptyTableExactlyOnce() throws {
        let md = Markdown("| Empty |\n| --- |\n")
        let plan = try #require(md.tablePlan(0, style: .neutral(dark: false).tableOutline(nil)))
        #expect(plan.bodyRowCount == 0)
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 200)) { _, _ in Self.stack(plan) }
        _ = rt.frame(at: 0)
        #expect(rt.elements().filter { $0.key == "s-end" }.count == 1)
    }

    @Test func wideTableUsesOneSharedViewportAndBuildsOnlyMountedRows() throws {
        let md = Markdown("| Label | Value |\n| --- | ---: |\n"
            + (0..<300).map { "| UnbreakableHeaderThatOverflowsTheViewport | \($0) |\n" }.joined())
            .scrollWide()
        let plan = try #require(md.tablePlan(0, style: .neutral(dark: false).textWidth(105)))
        #expect(plan.contentWidth > 105)
        let rt = Runtime<Void>(state: (), viewport: Vec2(105, 150)) { _, _ in
            col().size(105, 150).scrollXY().child(Self.virtualRows(plan, estimate: 36))
        }
        _ = rt.frame(at: 0)
        let rows = rt.elements().filter { $0.role == .row }
        #expect((2..<300).contains(rows.count))
        #expect(!rows.contains { $0.key == "r299" })
        #expect(rows.contains { $0.rect[2] > 105 })
        #expect(!rt.elements().contains { $0.key == "scroll" })
    }

    private func copy<S>(_ rt: Runtime<S>) -> String {
        let clipboard = Clipboard(kind: .memory)
        rt.useClipboard(clipboard)
        let time = rt.currentTime + 0.01
        _ = rt.keyDown(KeyEvent(key: .text("c"), mods: RuneKitTestKey.primaryMods()), at: time)
        _ = rt.frame(at: time)
        return rt.copyRequest ?? clipboard.readRich().content.text
    }

    @Test(arguments: [false, true])
    func copyPolicyDoesNotChangeLinkNavigation(raw: Bool) throws {
        let md = Markdown(source).selectable(true).copySource(raw)
            .onLink { (opened: inout String, url) in opened = url }
        let plan = try #require(md.tablePlan(0, style: .neutral(dark: false)))
        let rt = Runtime(state: "", viewport: Vec2(700, 450)) { _, _ in
            col().w(700).child(Self.stack(plan).key("table"))
        }
        _ = rt.frame(at: 0)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        _ = rt.frame(at: 0.01)
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.02)
        _ = rt.frame(at: 0.02)
        #expect(rt.state == "https://example.com")
        rt.update(at: 0.03) { _, tx in tx.selectAllText("table") }
        _ = rt.frame(at: 0.03)
        let actual = copy(rt)
        if raw { #expect(actual == source) }
        else {
            #expect(actual.contains("Ada\tWriter\t42"))
            #expect(!actual.contains("https://"))
        }
    }

    @Test func cardsCloseOuterEdgesAndHaveOneRulePerBoundary() throws {
        let kit = Kit.neutral(dark: false)
        let style = MarkdownStyle.fromKit(kit).tableCard(kit).textWidth(420)
        let plan = try #require(Markdown(source).scrollWide().tablePlan(0, style: style))
        let rt = Runtime<Void>(state: (), viewport: Vec2(420, 800), pixelScale: 1.25) { _, _ in
            col().w(420).child(Self.stack(plan))
        }
        _ = rt.frame(at: 0)
        let first = try #require(rt.element(byKey: "r0"))
        let last = try #require(rt.element(byKey: "r1"))
        let head = try #require(rt.element(byKey: "b0/th"))
        let tail = try #require(rt.element(byKey: "b0/r1"))
        #expect(first.borderColor != nil && last.borderColor == nil)
        #expect(head.inset[1] > 0 && tail.inset[3] > 0)
        #expect(rt.elements().allSatisfy { !["s0", "s1", "s-end"].contains($0.key ?? "") })
    }

    private func virtualTable() throws -> (Runtime<Void>, TablePlan<Void>) {
        let text = "| Name | Value |\n| --- | --- |\n" + String(repeating: "| left | right |\n", count: 100)
        let md = Markdown(text).selectable(true).copySource(true)
        let plan = try #require(md.tablePlan(0, style: .neutral(dark: false).tableFullWidth(true)))
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 160), pixelScale: 1) { _, _ in
            col().key("scroll").size(400, 160).scrollY().child(Self.virtualRows(plan, estimate: 32).key("table"))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "r60") == nil)
        return (rt, plan)
    }

    @Test func wholeInteriorVirtualRowsStillCopyDrawnText() throws {
        let (rt, plan) = try virtualTable()
        let list = try #require(rt.element(byKey: "rows"))
        func endpoint(_ row: Int, _ column: Int, _ byte: Int) -> VirtualSelectionEndpoint {
            VirtualSelectionEndpoint(list.path, plan.rowKey(row + 1), "@r\(row)/@c\(column)/0", byte)
        }
        let selected = rt.setVirtualSelection(endpoint(1, 0, 0), endpoint(60, 1, 5))
        #expect(selected)
        #expect(copy(rt) == Array(repeating: "left\tright", count: 60).joined(separator: "\n"))
        #expect(rt.element(byKey: "r60") == nil)
    }

    @Test func bothVirtualBoundariesCopySourceWithoutMountingTheMiddle() throws {
        let (rt, plan) = try virtualTable()
        rt.update(at: 0.01) { _, tx in tx.selectAllText("table") }
        _ = rt.frame(at: 0.01)
        #expect(copy(rt) == plan.source)
        #expect(rt.element(byKey: "r60") == nil)
    }

    @Test func accessibilityIndicesDoNotDependOnHeaderMounting() throws {
        let (rt, _) = try virtualTable()
        // The native platform snapshot uses zero-based table positions.
        // The public semantic JSON mirrors the one-based ARIA row indices.
        struct Row: Decodable {
            var key: String?
            var rowCount: Int?
            var columnCount: Int?
            var rowIndex: Int?
            var children: [Row]?

            func find(_ name: String) -> Row? {
                if name == key { return self }
                for child in children ?? [] {
                    if let item = child.find(name) { return item }
                }
                return nil
            }
        }
        func read() throws -> Row {
            try JSONDecoder().decode(Row.self, from: Data(rt.accessibilityJSON().utf8))
        }
        let before = try read()
        #expect(before.find("table")?.rowCount == 101)
        #expect(before.find("table")?.columnCount == 2)
        #expect(before.find("th")?.rowIndex == 1)
        #expect(before.find("r0")?.rowIndex == 2)
        rt.update(at: 0.01) { _, tx in tx.scrollToBottomInstant("scroll") }
        for index in 1...20 { _ = rt.frame(at: Double(index) / 60) }
        let after = try read()
        let headerPresent = after.find("th") != nil
        #expect(!headerPresent)
        #expect(after.find("table")?.rowCount == 101)
        #expect(after.find("r99")?.rowIndex == 101)
    }

    @Test func clippedNarrowRowsUseInsetRingsOnlyForFrames() throws {
        let base = MarkdownStyle.neutral(dark: false).tableFullWidth(true)
        let framed = base.tableFrame(fill: .white, ring: .black, pad: 2)
        for (style, inset) in [(base.tableOutline(nil), false), (base.tableOutline(.black), false), (framed, true)] {
            let plan = try #require(Markdown(source).scrollWide(false).tablePlan(0, style: style))
            let rt = Runtime<Void>(state: (), viewport: Vec2(320, 1_600), pixelScale: 1) { _, _ in col().w(80).child(Self.stack(plan)) }
            let scene = rt.frame(at: 0)
            for key in ["b0/th", "b0/r0", "b0/r1"] {
                let piece = try #require(rt.element(byKey: key))
                #expect(piece.clips)
                if inset { #expect(piece.borderColor == nil) }
            }
            if inset {
                let rings = scene.primitives.filter { $0.kind == .insetShadow }
                #expect(rings.count == 3)
                #expect(rings.allSatisfy { $0.params.x == 0 && $0.params.z == 0.5 })
            }
        }
    }

    @Test func numericRowsInheritDirectionOfLastStrongParagraph() throws {
        let style = MarkdownStyle.neutral(dark: false).tableFullWidth(true)
        let md = Markdown("English\n\nمرحبا\n\n| 1 | 2 |\n| --- | --- |\n| 3 | 4 |\n")
        let plan = try #require(md.tablePlan(2, style: style))
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 600)) { _, _ in
            col().w(400).child(md.render(style).key("whole")).child(Self.stack(plan).key("pieces"))
        }
        _ = rt.frame(at: 0)
        let elements = rt.elements()
        for group in ["whole", "pieces"] {
            for row in ["th", "r0"] {
                let first = try cell(elements, group: group, row: row, column: 0)
                let next = try cell(elements, group: group, row: row, column: 1)
                #expect(first.rect[0] > next.rect[0])
            }
        }
    }
}

extension MarkdownTablePlanTests {
    private func measurementSource(_ rows: Int, wide: Int? = nil, value: String = "") -> String {
        var result = "| Key | Description | Tag |\n| --- | --- | --- |\n"
        for i in 0..<rows {
            let k = String(format: "%03d", i)
            let text = i == wide ? value : "item \(k)"
            result += "| k\(k) | \(text) | t\(k) |\n"
        }
        return result
    }

    @Test func tableWidthSamplesSkipTheTailOnCachedLookup() throws {
        Markdown.resetTableWidthCaches()
        let style = MarkdownStyle.neutral(dark: false).tableFullWidth(false)
        let small = Markdown(measurementSource(32, wide: 31, value: "exact-row-thirty-one-widest-cell-value"))
        let smallPlan = try #require(small.tablePlan(0, style: style))
        #expect(Markdown.lastTableSample.bodyRows == 32)
        #expect(!Markdown.lastTableSample.tailScanned)
        #expect(smallPlan.columnWidths[1] > smallPlan.columnWidths[0])

        let plain = Markdown(measurementSource(100))
        let narrow = try #require(plain.tablePlan(0, style: style))
        #expect((24...48).contains(Markdown.lastTableSample.bodyRows))
        let deep = "unusually-wide-description-cell-sitting-deep-at-row-eighty-five-for-sampling"
        let src = measurementSource(100, wide: 85, value: deep)
        let wide = try #require(Markdown(src).tablePlan(0, style: style))
        #expect((24...48).contains(Markdown.lastTableSample.bodyRows))
        #expect(Markdown.lastTableSample.tailScanned)
        #expect(wide.columnWidths[1] > narrow.columnWidths[1] + 150)
        let cached = try #require(Markdown(src).tablePlan(0, style: style))
        #expect(Markdown.lastTableSample.bodyRows == 0)
        #expect(!Markdown.lastTableSample.tailScanned)
        #expect(cached.columnWidths == wide.columnWidths)
        // A streaming table keeps every settled row, even past the sample limit.
        let streamed = try #require(Markdown(src + "\n").streaming().tablePlan(0, style: style))
        #expect(Markdown.lastTableSample.bodyRows == 100)
        #expect(!Markdown.lastTableSample.tailScanned)
        #expect(streamed.columnWidths == wide.columnWidths)
    }

    @Test func samplesUseUTF8LengthEarlierTiesAndDistinctColumns() {
        let short = MarkdownInline(text: "abc")
        var rows = Array(repeating: [short, short], count: 100)
        rows[81][0] = MarkdownInline(text: "🌲")
        rows[93][1] = MarkdownInline(text: "éé")
        #expect(MarkdownTableRows.sampleIndices(rows[...], columns: 2) == Array(0..<31) + [81, 93])
        #expect(MarkdownTableRows.sampleIndices(rows[...], columns: 0) == Array(0..<24))
        rows[93] = []
        #expect(MarkdownTableRows.sampleIndices(rows[...], columns: 3) == Array(0..<32) + [81])
    }

    @Test func sampledTableUsesMountedHeightForDeepWrappedRow() throws {
        let prose = "deep row eighty five carries enough prose words to wrap onto multiple lines when mounted inside a narrow table column"
        let md = Markdown(measurementSource(100, wide: 85, value: prose))
        let style = MarkdownStyle.neutral(dark: false).tableFullWidth(true).textWidth(240)
        let plan = try #require(md.tablePlan(0, style: style))
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 200), pixelScale: 1) { _, _ in
            col().key("scroll").size(240, 200).scrollY(stickBottom: false)
                .child(Self.virtualRows(plan, estimate: 28).key("table"))
        }
        _ = rt.frame(at: 0)
        rt.update(at: 1.0 / 60) { _, tx in tx.scrollKeyTo("b0/r85", at: 0) }
        for frame in 1...16 { _ = rt.frame(at: Double(frame) / 60) }
        let row = try #require(rt.element(byKey: "r85"))
        #expect(row.rect[3] > 40)
    }
}
