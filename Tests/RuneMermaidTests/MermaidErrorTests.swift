import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid Error Diagnostics Tests")
struct MermaidErrorTests {
    private func assertErrorConformance(_ err: MermaidError) -> any Error {
        err
    }

    @Test("empty sources return MermaidError.empty")
    func emptySourcesReturnEmptyError() {
        let style = MermaidTheme.neutral(dark: false)
        for src in [
            "",
            "   \n\t\n",
            "%% just a comment\n%% another",
            "%%{init: {'theme': 'dark'}}%%\n",
            "---\ntitle: Only Front Matter\n---\n",
        ] {
            let res = tryRenderSvg(src, style: style)
            guard case let .failure(err) = res else {
                Issue.record("Expected error for \(src.debugDescription)")
                continue
            }
            #expect(err == .empty, "source: \(src.debugDescription)")
            #expect(err.description == "diagram source is empty")
            _ = assertErrorConformance(err)
        }
    }

    @Test("unknown header returns unsupportedDiagram error")
    func unknownHeaderReturnsUnsupportedDiagramError() {
        let style = MermaidTheme.neutral(dark: false)
        if case let .failure(err) = tryRenderSvg("kanban\n  todo[Task]", style: style) {
            #expect(err == .unsupportedDiagram(header: "kanban"))
            #expect(err.description == "unsupported diagram type `kanban`")
        } else {
            Issue.record("Expected unsupportedDiagram error")
        }

        if case let .failure(typo) = tryRenderSvg("---\ntitle: T\n---\nflowchrt TD\n  A --> B", style: style) {
            #expect(typo == .unsupportedDiagram(header: "flowchrt"))
        } else {
            Issue.record("Expected unsupportedDiagram error for typo")
        }
    }

    @Test("item, participant, member, and attribute limits report exact reason")
    func itemParticipantMemberAndAttributeLimitsReportExactReason() {
        let def = MermaidTheme.neutral(dark: false)
        let small = def.maxItems(2)

        // Flowchart item limit
        if case let .failure(err) = tryRenderSvg("flowchart TD\n  A --> B\n  B --> C", style: small) {
            #expect(err == .itemLimitExceeded(diagram: "flowchart", limit: 2, kind: "items"))
            #expect(err.description == "flowchart diagram exceeds maximum of 2 items")
        } else {
            Issue.record("Expected flowchart item limit error")
        }

        // Sequence participant limit (40)
        var manyPeople = "sequenceDiagram\n"
        for i in 0..<41 {
            manyPeople += "  participant P\(i)\n"
        }
        if case let .failure(err) = tryRenderSvg(manyPeople, style: def) {
            #expect(err == .itemLimitExceeded(diagram: "sequenceDiagram", limit: 40, kind: "participants"))
            #expect(err.description.contains("40 participants"))
        } else {
            Issue.record("Expected sequence participant limit error")
        }

        // Sequence event item limit
        let seqEvents = "sequenceDiagram\n  A->>B: 1\n  B->>A: 2\n  A->>B: 3"
        if case let .failure(err) = tryRenderSvg(seqEvents, style: small) {
            #expect(err == .itemLimitExceeded(diagram: "sequenceDiagram", limit: 2, kind: "items"))
        } else {
            Issue.record("Expected sequence item limit error")
        }

        // Class member limit (4 * maxItems)
        var manyMembers = "classDiagram\n  class Big {\n"
        for i in 0..<9 {
            manyMembers += "    +int f\(i)\n"
        }
        manyMembers += "  }\n"
        if case let .failure(err) = tryRenderSvg(manyMembers, style: small) {
            #expect(err == .itemLimitExceeded(diagram: "classDiagram", limit: 8, kind: "members"))
        } else {
            Issue.record("Expected class member limit error")
        }

        // ER attribute limit (4 * maxItems)
        var manyAttrs = "erDiagram\n  BIG {\n"
        for i in 0..<9 {
            manyAttrs += "    string a\(i)\n"
        }
        manyAttrs += "  }\n"
        if case let .failure(err) = tryRenderSvg(manyAttrs, style: small) {
            #expect(err == .itemLimitExceeded(diagram: "erDiagram", limit: 8, kind: "attributes"))
        } else {
            Issue.record("Expected ER attribute limit error")
        }

        // Chart item limit (pie)
        let pieOver = "pie\n  \"A\" : 1\n  \"B\" : 2\n  \"C\" : 3"
        if case let .failure(err) = tryRenderSvg(pieOver, style: small) {
            #expect(err == .itemLimitExceeded(diagram: "pie", limit: 2, kind: "items"))
        } else {
            Issue.record("Expected pie item limit error")
        }
    }

    @Test("depth limits return depthLimitExceeded across diagram types")
    func depthLimitsReturnDepthLimitExceeded() {
        let high = MermaidTheme.neutral(dark: false).maxItems(MermaidLimits.maxItemsCeiling)
        let d = MermaidLimits.maxDepth

        let flowDeep = "graph TD\n\(String(repeating: "subgraph s\n", count: d + 1))A\n\(String(repeating: "end\n", count: d + 1))"
        if case let .failure(err) = tryRenderSvg(flowDeep, style: high) {
            #expect(err == .depthLimitExceeded(diagram: "graph", limit: d))
            #expect(err.description == "graph diagram exceeds maximum nesting depth of \(d)")
        } else {
            Issue.record("Expected flowchart depth limit error")
        }

        let stateDeep = "stateDiagram-v2\n\(String(repeating: "state S {\n", count: d + 1))A\n\(String(repeating: "}\n", count: d + 1))"
        #expect(tryRenderSvg(stateDeep, style: high) == .failure(.depthLimitExceeded(diagram: "stateDiagram-v2", limit: d)))

        let seqDeep = "sequenceDiagram\n\(String(repeating: "loop x\n", count: d + 1))A->>B: hi\n\(String(repeating: "end\n", count: d + 1))"
        #expect(tryRenderSvg(seqDeep, style: high) == .failure(.depthLimitExceeded(diagram: "sequenceDiagram", limit: d)))

        let blockDeep = "block-beta\n\(String(repeating: "block\n", count: d + 1))A\n\(String(repeating: "end\n", count: d + 1))"
        #expect(tryRenderSvg(blockDeep, style: high) == .failure(.depthLimitExceeded(diagram: "block-beta", limit: d)))

        let c4Deep = "C4Context\n\(String(repeating: "Boundary(b, \"B\") {\n", count: d + 1))Person(u, \"U\")\n\(String(repeating: "}\n", count: d + 1))"
        #expect(tryRenderSvg(c4Deep, style: high) == .failure(.depthLimitExceeded(diagram: "C4Context", limit: d)))

        var mindmapDeep = "mindmap\nroot\n"
        for level in 1...(d + 1) {
            mindmapDeep += "\(String(repeating: "  ", count: level))n\(level)\n"
        }
        #expect(tryRenderSvg(mindmapDeep, style: high) == .failure(.depthLimitExceeded(diagram: "mindmap", limit: d)))
    }

    @Test("dense tangled graph returns layoutLimitExceeded")
    func denseTangledGraphReturnsLayoutLimitExceeded() {
        let high = MermaidTheme.neutral(dark: true).maxItems(MermaidLimits.maxItemsCeiling)
        var tangled = ["graph LR"]
        for i in 0..<130 {
            tangled.append("N\(i) --> N\((i * 7 + 1) % 130) & N\((i * 13 + 5) % 130)")
        }
        let src = tangled.joined(separator: "\n")
        if case let .failure(err) = tryRenderSvg(src, style: high) {
            #expect(err == .layoutLimitExceeded(diagram: "graph"))
            #expect(err.description == "graph diagram exceeds layout complexity limit")
        } else {
            Issue.record("Expected layoutLimitExceeded error")
        }
    }

    @Test("noItems reports metadata-only and first unrecognized statement with 1-based line number")
    func noItemsReportsMetadataOnlyAndFirstUnrecognizedStatementWithLineNumber() {
        let style = MermaidTheme.neutral(dark: false)

        // Metadata / header only -> no unrecognized statement
        if case let .failure(err) = tryRenderSvg("flowchart TD\n  %% only a comment\n  title Empty", style: style) {
            #expect(err == .noItems(diagram: "flowchart", line: nil, statement: nil))
            #expect(err.description == "flowchart diagram has no valid items")
        } else {
            Issue.record("Expected noItems error")
        }

        // Unrecognized statement after front matter and comment preserves 1-based original line
        let src = "---\ntitle: Sample\n---\n%% comment\nflowchart LR\n  this is not valid\n  also bad"
        if case let .failure(err) = tryRenderSvg(src, style: style) {
            #expect(err == .noItems(diagram: "flowchart", line: 6, statement: "this is not valid"))
            #expect(err.description == "flowchart diagram has no valid items (first unrecognized statement at line 6: `this is not valid`)")
        } else {
            Issue.record("Expected noItems error with line 6")
        }

        // Unrecognized statements across other diagram families
        let cases: [(String, String, Int, String)] = [
            ("sequenceDiagram\n  not a sequence message", "sequenceDiagram", 2, "not a sequence message"),
            ("stateDiagram-v2\n  not valid state syntax", "stateDiagram-v2", 2, "not valid state syntax"),
            ("classDiagram\n  not a class", "classDiagram", 2, "not a class"),
            ("erDiagram\n  nothing here at all", "erDiagram", 2, "nothing here at all"),
            ("gantt\n  title T\n  broken task", "gantt", 3, "broken task"),
            ("pie\n  \"bad\" : -5", "pie", 2, "\"bad\" : -5"),
            ("journey\n  bad task without score", "journey", 2, "bad task without score"),
            ("gitGraph\n  bogusCmd foo", "gitGraph", 2, "bogusCmd foo"),
            ("quadrantChart\n  bad line", "quadrantChart", 2, "bad line"),
            ("xychart-beta\n  bar bad", "xychart-beta", 2, "bar bad"),
            ("sankey-beta\n  not,a number,here", "sankey-beta", 2, "not,a number,here"),
            ("requirementDiagram\n  nonsense", "requirementDiagram", 2, "nonsense"),
            ("C4Context\n  not a c4 call", "C4Context", 2, "not a c4 call"),
            ("timeline\n  : orphan event", "timeline", 2, ": orphan event"),
        ]
        for (input, diagram, line, stmt) in cases {
            #expect(
                tryRenderSvg(input, style: style) == .failure(.noItems(diagram: diagram, line: line, statement: stmt)),
                "source: \(input.debugDescription)"
            )
        }

        // Long multibyte statement truncates safely on a scalar boundary
        let long = "flowchart TD\n  bad \(String(repeating: "é", count: 120))"
        if case let .failure(.noItems(_, _, .some(stmt))) = tryRenderSvg(long, style: style) {
            #expect(stmt.hasSuffix("…"))
            #expect(stmt.unicodeScalars.count == 81)
        } else {
            Issue.record("Expected noItems with truncated statement")
        }
    }

    @Test("lenient skipping still succeeds when valid items exist")
    func lenientSkippingStillSucceedsWhenValidItemsExist() {
        let style = MermaidTheme.neutral(dark: false)
        let src = "flowchart LR\n  this line is skipped\n  A[Start] --> B[End]"
        guard case let .success(svg) = tryRenderSvg(src, style: style) else {
            Issue.record("Expected lenient diagram with valid nodes to draw")
            return
        }
        #expect(svg.contains(">Start</text>"))
        #expect(svg.contains(">End</text>"))
    }

    @Test("internalError implements CustomStringConvertible and Error")
    func internalErrorImplementsDisplayAndError() {
        let err = MermaidError.internalError
        #expect(err.description == "internal layout error")
        _ = assertErrorConformance(err)
    }

    @Test("all try entry points match optional companions and cache errors")
    func allTryEntryPointsMatchOptionCompanionsAndCacheErrors() {
        let style = MermaidTheme.neutral(dark: false)
        let okSrc = "flowchart LR\n  A[One] --> B[Two]"
        let badSrc = "unknownKind\n  A --> B"
        let expected = MermaidError.unsupportedDiagram(header: "unknownKind")

        let rOk: El<Int>? = render(okSrc, style: style)
        #expect(rOk != nil)
        let trOk: Result<El<Int>, MermaidError> = tryRender(okSrc, style: style)
        #expect((try? trOk.get()) != nil)
        let rBad: El<Int>? = render(badSrc, style: style)
        #expect(rBad == nil)
        let trBad: Result<El<Int>, MermaidError> = tryRender(badSrc, style: style)
        if case let .failure(err) = trBad { #expect(err == expected) } else { Issue.record("Expected failure") }

        let rhOk: El<Int>? = renderWithHover(okSrc, style: style, hover: .edges, color: style.text)
        #expect(rhOk != nil)
        let trhOk: Result<El<Int>, MermaidError> = tryRenderWithHover(okSrc, style: style, hover: .edges, color: style.text)
        #expect((try? trhOk.get()) != nil)
        let trhBad: Result<El<Int>, MermaidError> = tryRenderWithHover(badSrc, style: style, hover: .edges, color: style.text)
        if case let .failure(err) = trhBad { #expect(err == expected) } else { Issue.record("Expected failure") }

        let rdOk: MermaidDrawing<Int>? = renderDrawing(okSrc, style: style, hover: .off, color: style.text)
        #expect(rdOk != nil)
        let trdOk: Result<MermaidDrawing<Int>, MermaidError> = tryRenderDrawing(okSrc, style: style, hover: .off, color: style.text)
        #expect((try? trdOk.get()) != nil)
        let trdBad: Result<MermaidDrawing<Int>, MermaidError> = tryRenderDrawing(badSrc, style: style, hover: .off, color: style.text)
        if case let .failure(err) = trdBad { #expect(err == expected) } else { Issue.record("Expected failure") }

        #expect(prepareDrawing(okSrc, style: style, hover: .off, color: style.text) != nil)
        #expect((try? tryPrepareDrawing(okSrc, style: style, hover: .off, color: style.text).get()) != nil)
        if case let .failure(err) = tryPrepareDrawing(badSrc, style: style, hover: .off, color: style.text) {
            #expect(err == expected)
        } else {
            Issue.record("Expected failure")
        }

        #expect((try? tryRenderSvg(okSrc, style: style).get()) == renderSvg(okSrc, style: style))
        #expect(tryRenderSvg(badSrc, style: style) == .failure(expected))
        #expect((try? tryRenderSvgBare(okSrc, style: style).get()) == renderSvgBare(okSrc, style: style))
        #expect(tryRenderSvgBare(badSrc, style: style) == .failure(expected))
    }

    @Test("a_class_name_ending_in_one_tilde_is_unreadable_not_a_panic")
    func aClassNameEndingInOneTildeIsUnreadableNotAPanic() {
        let style = MermaidTheme.neutral(dark: true)
        for src in ["classDiagram\n  class A~", "classDiagram\n  A~ --> B", "classDiagram\n  A~ : +f()"] {
            #expect(!supportedMermaid(src), "\(src) has no class to draw")
            let rendered: Result<El<Int>, MermaidError> = tryRender(src, style: style)
            if case .success = rendered {
                Issue.record("\(src) should fail cleanly")
            }
        }
    }

    @Test("a_parser_panic_costs_a_diagram_not_the_app")
    func aParserPanicCostsADiagramNotTheApp() {
        enum ParserBug: Error { case boom }
        let guardedResult: Result<Result<ParsedMermaid, MermaidError>, MermaidError> = MermaidParser.guarded {
            throw ParserBug.boom
        }
        if case .failure(.internalError) = guardedResult {
            // Expected barrier error.
        } else {
            Issue.record("Expected MermaidError.internalError from guarded barrier")
        }

        let bad = "classDiagram\nclass A~"
        if case .failure(.noItems) = MermaidParser.tryParseWith(bad, maxItems: MermaidLimits.maxItems) {
            // Expected parse failure.
        } else {
            Issue.record("Expected MermaidError.noItems for \(bad)")
        }
        #expect(!supportedMermaid(bad))
        #expect(supportedMermaid("classDiagram\nA <|-- B"))
    }
}
