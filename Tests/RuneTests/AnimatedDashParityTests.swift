import Testing
@testable import Rune

@Suite("Animated SVG dash patterns")
struct AnimatedDashParityTests {
    private typealias Dash = SVGStrokeDash

    private func pattern(_ raw: String, delta: Bool = false) throws -> Dash.DashArray {
        try #require(Dash.parseDashArray(raw, diagonal: 100, isDelta: delta))
    }

    @Test func parseAndInterpolateBoundedPatterns() throws {
        #expect(try pattern("1").values == [1, 1])
        #expect(try pattern(" 2, 4  6 ").values == [2, 4, 6, 2, 4, 6])
        #expect(try pattern("25%,10px").values == [25, 10])
        #expect(try pattern("none").isNone)
        #expect(try pattern("-1 2", delta: true).values == [-1, 2])
        #expect(Dash.parseDashArray("none", diagonal: 24, isDelta: true) == nil)
        for bad in ["", " ", "-1 2", ",", "1,,2", "3 , , 4", ",2", "4,", "NaN", "10pt", "inf", "1.5.1",
                    String(repeating: "1 ", count: 34), String(repeating: "1 ", count: 17)] {
            #expect(Dash.parseDashArray(bad, diagonal: 24) == nil, "\(bad)")
        }
        let a = try pattern("1 2")
        let b = try pattern("3 2 11 6")
        #expect(Dash.interpolate(a, b, t: 0.5).values == [2, 2, 6, 4])
        #expect(try Dash.equivalent(a, pattern("1 2 1 2")))
        #expect(try !Dash.equivalent(a, pattern("1 3")))
        #expect(Dash.interpolate(.none, a, t: 0.25).isNone)
        #expect(Dash.interpolate(.none, a, t: 0.75) == a)
        #expect(try Dash.adding(a, pattern("1 -4", delta: true), clampNonnegative: true)?.values == [2, 0])
        #expect(Dash.parsePathLength("0") == 0)
        #expect(Dash.parsePathLength("-1") == nil)
    }

    private func render(_ body: String, _ times: [Double], size: Int = 48) throws -> [[UInt8]] {
        let icon = SVGIcon(viewBox: 24, body: body)
        let text = TextSystem()
        #expect(text.iconKind(icon) == .animatedMono)
        return try times.map { time in
            let frame = try #require(text.animatedIcons.renderCoverage(icon, pixelSize: size, at: time))
            return frame.coverage
        }
    }

    private func ink(_ pixels: [UInt8], _ columns: Range<Int> = 0..<48, rows: Range<Int> = 0..<48) -> Int {
        var total = 0
        for y in rows {
            for x in columns { total += Int(pixels[48 * y + x]) }
        }
        return total
    }

    private func line(_ attrs: String, track: String) -> String {
        """
        <path d="M4 12 L20 12" fill="none" stroke="currentColor" stroke-width="2" pathLength="1" \(attrs)>
          \(track)
        </path>
        """
    }

    @Test func pencilAnimationMatchesRestAndWraps() throws {
        let body = line(#"stroke-linecap="round" stroke-dasharray="1""#,
                        track: #"<animate attributeName="stroke-dashoffset" values="0;1;0" dur="1s" repeatCount="indefinite"/>"#)
        let frames = try render(body, [0, 0.25, 0.5, 0.75, 1])
        #expect(iconCoverage(SVGIcon(viewBox: 24, body: body), pixelSize: 48) == frames[0])
        #expect(ink(frames[0], 8..<22) > 1000 && ink(frames[0], 26..<40) > 1000)
        #expect(ink(frames[1], 8..<22) > 1000 && ink(frames[1], 28..<44) == 0)
        #expect(ink(frames[1]) < ink(frames[0]))
        #expect(ink(frames[2]) == 0)
        #expect(frames[3] == frames[1])
        #expect(frames[4] == frames[0])
    }

    @Test func negativePhaseErasesInTheOppositeDirection() throws {
        let body = line(#"stroke-dasharray="1""#,
                        track: #"<animate attributeName="stroke-dashoffset" values="1;0;-1" dur="1s" fill="freeze"/>"#)
        let frames = try render(body, [0, 0.25, 0.5, 0.75, 1])
        #expect(ink(frames[0]) == 0)
        #expect(ink(frames[1], 8..<24) > 1000 && ink(frames[1], 25..<44) == 0)
        #expect(ink(frames[2], 8..<24) > 1000 && ink(frames[2], 24..<40) > 1000)
        #expect(ink(frames[3], 4..<23) == 0 && ink(frames[3], 24..<40) > 1000)
        #expect(ink(frames[4]) == 0)
    }

    @Test func arraysSetAdditiveAndPacedTracks() throws {
        let direct = try render(line("", track: #"<animate attributeName="stroke-dasharray" values="0 1;1 0" dur="1s" fill="freeze"/>"#), [0, 0.5, 1])
        #expect(ink(direct[0]) == 0)
        #expect(ink(direct[1], 8..<24) > 1000 && ink(direct[1], 25..<44) == 0)
        #expect(ink(direct[2], 8..<24) > 1000 && ink(direct[2], 24..<40) > 1000)
        let by = try render(line(#"stroke-dasharray="0 1""#, track: #"<animate attributeName="stroke-dasharray" by="1 -1" dur="1s" fill="freeze"/>"#), [0, 0.5, 1])
        #expect(by == direct)
        let set = try render(line(#"stroke-dasharray="0 1""#, track: #"<set attributeName="stroke-dasharray" to="none" begin="0.5s"/>"#), [0, 0.75])
        #expect(ink(set[0]) == 0 && ink(set[1]) > 2000)
        let paced = try render(line(#"stroke-dasharray="1""#, track: #"<animate attributeName="stroke-dashoffset" values="1;0.9;0" calcMode="paced" dur="1s" fill="freeze"/>"#), [0.5])
        #expect(paced[0] == direct[1])
        let toOnly = try render(line(#"stroke-dasharray="0 1""#, track: #"<animate attributeName="stroke-dasharray" to="1 0" dur="1s" fill="freeze"/>"#), [0, 0.5, 1])
        #expect(toOnly == direct)
    }

    @Test func curvedAndClosedShapesDrawProgressively() throws {
        for (tag, attrs) in [
            ("circle", #"cx="12" cy="12" r="8""#),
            ("rect", #"x="4" y="4" width="16" height="16" rx="3""#),
            ("path", #"d="M4 16 A8 8 0 0 1 20 16""#),
            ("path", #"d="M4 18 C4 4 20 4 20 18""#)
        ] {
            let body = """
            <\(tag) \(attrs) fill="none" stroke="currentColor" stroke-width="2" pathLength="1" stroke-dasharray="1">
              <animate attributeName="stroke-dashoffset" from="1" to="0" dur="1s" fill="freeze"/>
            </\(tag)>
            """
            let frames = try render(body, [0, 0.5, 1])
            let sums = frames.map { ink($0) }
            #expect(sums[0] == 0 && sums[1] > 1000 && sums[2] > sums[1], "\(attrs) \(sums)")
        }
    }

    @Test func groupsInheritOffsetsAndPreserveChildOverrides() throws {
        let body = """
        <g stroke="currentColor" stroke-width="2" stroke-dasharray="1">
          <animate attributeName="stroke-dashoffset" from="1" to="0" dur="1s" fill="freeze"/>
          <path d="M4 6 L20 6" fill="none" pathLength="1"/>
          <path d="M4 18 L20 18" fill="none" stroke-dasharray="none"/>
        </g>
        """
        let frames = try render(body, [0, 1])
        #expect(ink(frames[0], rows: 0..<24) == 0)
        #expect(ink(frames[1], rows: 0..<24) > 1000)
        #expect(ink(frames[0], rows: 24..<48) > 1000)
        #expect(ink(frames[1], rows: 24..<48) == ink(frames[0], rows: 24..<48))
    }

    @Test func rootViewBoxCentersAndOffsetsAnimatedGeometry() throws {
        let body = """
        <svg viewBox="100 20 48 24"><rect x="100" y="20" width="48" height="24">
          <animate attributeName="opacity" values="1;0.5" dur="1s" fill="freeze"/>
        </rect></svg>
        """
        let frames = try render(body, [0, 1])
        #expect(ink(frames[0], rows: 0..<12) == 0 && ink(frames[0], rows: 36..<48) == 0)
        #expect(ink(frames[0], rows: 12..<36) > 270_000)
        #expect(ink(frames[1]) > 130_000 && ink(frames[1]) < 150_000)
    }

    @Test func pathMeasurementSharesASubdivisionBudget() throws {
        func cubic(_ size: Float) -> GEl {
            .cubic(GPoint(x: 0, y: size), GPoint(x: size, y: size), GPoint(x: size, y: 0))
        }
        let unit = Dash.Spec(array: try pattern("0.5 0.5"), pathLength: 1)
        let huge: [[GEl]] = [
            [.move(.zero), cubic(9e9)],
            [.move(.zero)] + Array(repeating: cubic(9e9), count: 1_000),
            [.move(.zero), .quad(GPoint(x: 0, y: 9e9), GPoint(x: 9e9, y: 0))],
            [.move(.zero)] + Array(repeating: .line(GPoint(x: 1, y: 1)), count: 10_000)
        ]
        for path in huge {
            var budget = Dash.maxDashSubdivisions
            #expect(Dash.measurePathLength(path, budget: &budget) == nil)
            #expect(budget == 0)
            guard case .solid = Dash.dashPath(path, spec: unit, cap: .butt) else {
                Issue.record("Exhausted dash budget must fall back to a solid stroke")
                continue
            }
        }
        for (size, allowed) in [(Float(16), 16), (4096, 256)] {
            let path: [GEl] = [.move(.zero), cubic(size)]
            var budget = Dash.maxDashSubdivisions
            let length = try #require(Dash.measurePathLength(path, budget: &budget))
            #expect(length.isFinite && length > Double(size))
            #expect(Dash.maxDashSubdivisions - budget <= allowed)
            guard case .dashed = Dash.dashPath(path, spec: unit, cap: .butt) else {
                Issue.record("Budget should permit ordinary geometry")
                continue
            }
        }
        var budget = 2
        #expect(Dash.measurePathLength([.move(.zero), cubic(16)], budget: &budget) == nil)
        #expect(budget == 0)
    }

    @Test func nonfiniteAndMicroscopicInputsAreBounded() throws {
        let line: [GEl] = [.move(.zero), .line(GPoint(x: 20))]
        let tiny = try pattern("0.000001 0.000001")
        let normal = try pattern("2 2")
        for spec in [Dash.Spec(array: tiny), Dash.Spec(array: normal, offset: .nan),
                     Dash.Spec(array: normal, pathLength: .infinity), Dash.Spec(array: .init(values: [1, -1]))] {
            guard case .solid = Dash.dashPath(line, spec: spec, cap: .butt) else {
                Issue.record("Invalid dash must fall back to solid")
                continue
            }
        }
        for point in [GPoint(x: .nan), GPoint(y: .infinity)] {
            var budget = 512
            #expect(Dash.measurePathLength([.move(.zero), .line(point)], budget: &budget) == nil)
        }
        guard case .empty = Dash.dashPath(line, spec: .init(array: normal, offset: 1, pathLength: 0), cap: .butt) else {
            Issue.record("Nonzero offset on pathLength=0 is empty")
            return
        }
    }
}
