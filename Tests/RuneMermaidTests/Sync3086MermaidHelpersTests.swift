import Foundation
import Testing
import Rune
@testable import RuneMermaid

@Suite("Sync 3086 RuneMermaid Shared Helpers (7906ba6b5)")
struct Sync3086MermaidHelpersTests {
    private func testScene(_ src: String, paint: MermaidTheme = .neutral(dark: false)) -> MermaidScene? {
        guard let parsed = MermaidParser.parse(src) else { return nil }
        return renderScene(parsed, theme: paint, hover: nil)?.withTitle(parsed.title)
    }

    // MARK: - CanvasMath.containsPolygon & CanvasMath.bezier (canvas/mod.rs tests)

    @Test("an_empty_polygon_contains_nothing")
    func emptyPolygonContainsNothing() {
        #expect(!CanvasMath.containsPolygon([], Vec2(0.0, 0.0)))
        #expect(!CanvasMath.containsPolygon([Vec2(0.0, 0.0)], Vec2(0.0, 0.0)), "a single point has no area")
    }

    @Test("polygon_membership_follows_the_even_odd_rule")
    func polygonMembershipFollowsEvenOddRule() {
        let square = [Vec2(0.0, 0.0), Vec2(10.0, 0.0), Vec2(10.0, 10.0), Vec2(0.0, 10.0)]
        #expect(CanvasMath.containsPolygon(square, Vec2(5.0, 5.0)))
        #expect(!CanvasMath.containsPolygon(square, Vec2(15.0, 5.0)))
        #expect(!CanvasMath.containsPolygon(square, Vec2(-1.0, 5.0)))
        let ell = [
            Vec2(0.0, 0.0), Vec2(6.0, 0.0), Vec2(6.0, 2.0),
            Vec2(2.0, 2.0), Vec2(2.0, 6.0), Vec2(0.0, 6.0),
        ]
        #expect(CanvasMath.containsPolygon(ell, Vec2(1.0, 1.0)))
        #expect(!CanvasMath.containsPolygon(ell, Vec2(4.0, 4.0)), "the notch is outside")
    }

    @Test("a_cubic_hits_its_ends_and_midpoint")
    func cubicHitsEndsAndMidpoint() {
        let a = Vec2(0.0, 0.0)
        let c1 = Vec2(0.0, 4.0)
        let c2 = Vec2(10.0, 6.0)
        let b = Vec2(10.0, 10.0)
        #expect(CanvasMath.bezier(a, c1, c2, b, 0.0) == a)
        #expect(CanvasMath.bezier(a, c1, c2, b, 1.0) == b)
        #expect(CanvasMath.bezier(a, c1, c2, b, 0.5) == Vec2(5.0, 5.0))
    }

    // MARK: - Shared parsePx, keyword, parseTitleRest, sectionBands, RouteMath

    @Test("shared parsePx, keyword, and parseTitleRest match upstream semantics")
    func sharedTextAndLengthHelpers() {
        #expect(parsePx("12px") == 12.0)
        #expect(parsePx("3.5") == 3.5)
        #expect(parsePx(" 8 px") == 8.0)
        #expect(parsePx("NaN") == nil)
        #expect(parsePx("inf") == nil)
        #expect(parsePx("wide") == nil)

        #expect(keyword("subgraph one[One]") == "subgraph")
        #expect(keyword("title: Quoted") == "title")
        #expect(keyword("end") == "end")
        #expect(keyword("") == "")

        #expect(parseTitleRest("title \"Hello World\"") == "Hello World")
        #expect(parseTitleRest("title   Plain Title  ") == "Plain Title")
        #expect(parseTitleRest("title   ") == nil)
        #expect(parseTitleRest("title \"\"") == nil)
    }

    @Test("RouteMath cubic and inside share CanvasMath helpers accurately")
    func routeMathHelpers() {
        let straight = RouteMath.cubic(Vec2(10.0, 0.0), Vec2(10.1, 40.0))
        #expect(straight == [Vec2(10.0, 0.0), Vec2(10.1, 40.0)])

        let curved = RouteMath.cubic(Vec2(0.0, 0.0), Vec2(60.0, 80.0))
        #expect(curved.first == Vec2(0.0, 0.0))
        #expect(curved.last == Vec2(60.0, 80.0))
        #expect(curved.count >= 9)

        let okAll = RouteMath.cubicSamplesOk(Vec2(0.0, 0.0), Vec2(60.0, 80.0)) { p in
            p.x >= -1e-4 && p.x <= 60.0001 && p.y >= -1e-4 && p.y <= 80.0001
        }
        #expect(okAll)

        let square = [Vec2(0.0, 0.0), Vec2(10.0, 0.0), Vec2(10.0, 10.0), Vec2(0.0, 10.0)]
        #expect(RouteMath.inside(square, Vec2(5.0, 5.0)))
        #expect(!RouteMath.inside(square, Vec2(12.0, 5.0)))
    }

    @Test("Journey, Timeline section bands, Quadrant parsePx, and graph titles render cleanly")
    func diagramsUsingSharedHelpers() {
        let paint = MermaidTheme.neutral(dark: false)

        let journey = """
        journey
          title User Day
          section Empty
          section Morning
            Wake up: 3: Me
            Coffee: 5: Me
          section Evening
            Rest: 4: Me
        """
        let jScene = testScene(journey, paint: paint)
        #expect(jScene != nil)
        #expect(jScene?.title == "User Day")

        let timeline = """
        timeline
          title History
          section Early
            2020 : Alpha
            2021 : Beta
          section Empty
          section Late
            2022 : Gamma
        """
        let tScene = testScene(timeline, paint: paint)
        #expect(tScene != nil)
        #expect(tScene?.title == "History")

        let quadrant = """
        quadrantChart
          title Priority Matrix
          x-axis Low --> High
          y-axis Easy --> Hard
          Task A: [0.3, 0.7] radius: 10px, stroke-width: 3px
        """
        let qScene = testScene(quadrant, paint: paint)
        #expect(qScene != nil)
        #expect(qScene?.title == "Priority Matrix")

        for (src, expectedTitle) in [
            ("flowchart TD\n  title Flow Title\n  A --> B", "Flow Title"),
            ("classDiagram\n  title \"Class Title\"\n  A <|-- B", "Class Title"),
            ("erDiagram\n  title ER Title\n  USER ||--o{ ORDER : places", "ER Title"),
            ("stateDiagram-v2\n  title State Title\n  [*] --> Idle", "State Title"),
        ] {
            let scene = testScene(src, paint: paint)
            #expect(scene != nil, "Should render: \(src)")
            #expect(scene?.title == expectedTitle)
        }
    }
}
