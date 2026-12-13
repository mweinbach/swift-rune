import Testing
@testable import Rune

@Suite("Full width virtual rows and sticky grid sections")
struct SectionedGridTests {
    private final class Views { var count = 0 }

    @Test func sparseMapMatchesFlatPackingForEverySmallBreakPattern() {
        for count in 0...9 {
            for mask in 0..<(1 << count) {
                let headers = (0..<count).filter { mask & (1 << $0) != 0 }
                for columns in 1...6 {
                    var rows: [Range<Int>] = []
                    var item = 0
                    while item < count {
                        let lo = item
                        item += 1
                        if !headers.contains(lo) {
                            while item < count && item < lo + columns && !headers.contains(item) { item += 1 }
                        }
                        rows.append(lo..<item)
                    }
                    let map = GridRowMap(count: count, columns: columns, fullRows: headers.map { GridFullRow(item: $0) })
                    guard map.rowCount(count: count, columns: columns) == rows.count,
                          map.items(on: rows.count, count: count, columns: columns) == count..<count,
                          map.isActive == !headers.isEmpty else {
                        Issue.record("Bad row count for \(count), \(mask), \(columns)")
                        return
                    }
                    for (row, expected) in rows.enumerated() {
                        guard map.items(on: row, count: count, columns: columns) == expected,
                              expected.allSatisfy({ map.row(of: $0, columns: columns) == row }),
                              (map.fullRow(row) != nil) == headers.contains(expected.lowerBound)
                        else {
                            Issue.record("Bad row \(row) for \(count), \(mask), \(columns)")
                            return
                        }
                    }
                }
            }
        }
        #expect(GridFullRow(item: 5, height: .nan).height == 1)
        #expect(GridFullRow(item: 5, height: -2).height == 1)
    }

    private static func key(_ item: GridSectionItem) -> String {
        switch item {
        case .header(let section): return "hdr-\(section)"
        case .tile(let section, let index): return "t-\(section)-\(index)"
        }
    }

    private func frames(_ rt: Runtime<Void>, _ t: inout Double, count: Int = 10) {
        for _ in 0..<count {
            t += 1.0 / 60
            _ = rt.frame(at: t)
        }
    }

    @Test func eightSectionsMeasureMountAndReflow() throws {
        let counts = [251, 249, 253, 247, 250, 255, 246, 249]
        let sections = counts.map { GridSection($0).headerHeight(32).sticky() }
        let views = Views()
        let rt = Runtime(state: (), viewport: Vec2(800, 600)) { _, _ in
            views.count += 1
            return col().key("scroll").wFull().hFull().scrollY()
                .child(col().key("grid").wFull().gap(8).virtualOverscan(0.5, 0.25)
                    .virtualGridSections(sections: sections, cellSize: (96, 96), key: { _, item in
                        Self.key(item)
                    }, build: { _, item in
                        if case .header = item { return el().wFull().h(32) }
                        return el().size(96, 96)
                    }))
        }
        func expected(_ columns: Int) -> Float {
            let tileRows = counts.reduce(0) { $0 + ($1 + columns - 1) / columns }
            return Float(tileRows * 104 + counts.count * 40 - 8)
        }
        var t: Double = 0
        frames(rt, &t)
        let grid = try #require(rt.element(byKey: "grid"))
        let header = try #require(rt.element(byKey: "hdr-0"))
        #expect(abs(header.rect[2] - 800) < 0.5)
        #expect(abs(grid.rect[3] - expected(7)) < 0.5)
        #expect(rt.elements().filter { $0.key?.hasPrefix("t-") == true }.count < 140)
        #expect(rt.element(byKey: "hdr-2") == nil)

        let before = views.count
        rt.updateIf { _, tx in tx.scrollKeyTo("t-3-110", at: 160); return false }
        frames(rt, &t, count: 5)
        let sticky = try #require(rt.element(byKey: "hdr-3"))
        let landed = try #require(rt.element(byKey: "t-3-110"))
        #expect(abs(sticky.rect[1]) < 0.5)
        #expect(abs(landed.rect[1] - 160) < 0.5)
        #expect(views.count == before)

        rt.setViewport(Vec2(420, 600), pixelScale: 1)
        frames(rt, &t, count: 18)
        let resized = try #require(rt.element(byKey: "grid"))
        #expect(abs(resized.rect[3] - expected(4)) < 0.5)
        #expect(rt.scrollOffset(forKey: "scroll").y > 0)
        rt.updateIf { _, tx in tx.scrollKeyTo("hdr-4", at: 150); return false }
        frames(rt, &t)
        let next = try #require(rt.element(byKey: "hdr-4"))
        let last = try #require(rt.element(byKey: "t-3-246"))
        let first = try #require(rt.element(byKey: "t-4-0"))
        #expect(abs(next.rect[2] - 420) < 0.5)
        #expect(last.rect[1] + last.rect[3] <= next.rect[1] - 7.5)
        #expect(first.rect[1] >= next.rect[1] + next.rect[3] + 7.5)
    }

    @Test func erasedSectionsAllowEmptyRunsAndFixedColumns() throws {
        let rt = Runtime(state: (), viewport: Vec2(350, 450)) { _, _ in
            let sections = [GridSection(0), GridSection(2), GridSection(0), GridSection(3)]
            let list: El<Void> = col().key("grid").wFull().virtualGridCols(2)
                .virtualGridSectionsErased(sections: sections, cellSize: (80, 48),
                    key: { _, item in Self.key(item) },
                    build: { _, item in
                        if case .header = item { return el().wFull().h(24) }
                        return el().size(80, 48)
                    })
            return col().wFull().hFull().scrollY().child(list)
        }
        var t: Double = 0
        frames(rt, &t)
        let first = try #require(rt.element(byKey: "hdr-0"))
        let second = try #require(rt.element(byKey: "hdr-1"))
        let last = try #require(rt.element(byKey: "t-3-2"))
        #expect(abs(first.rect[2] - 350) < 0.5)
        #expect(abs(second.rect[1] - 24) < 0.5)
        #expect(abs(last.rect[1] - 192) < 0.5)
        #expect(rt.element(byKey: "t-0-0") == nil)
    }

    @Test func fullRowsCanPrecedeGridAndStopAnEarlierStickySection() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 160)) { _, _ in
            let grid: El<Void> = col().key("grid").wFull().virtualOverscan(0.25)
                .virtualGridFullRows([202, 999, 101, 0, 101, -5])
                .virtualStickyHeaders(0, 202)
                .virtualGrid(count: 303, cellSize: (80, 40), key: { _, i in "cell-\(i)" }) { _, i in
                    if i % 101 == 0 { return el().wFull().h(40) }
                    return el().size(80, 40)
                }
            return col().key("scroll").wFull().hFull().scrollY().child(grid)
        }
        var t: Double = 0
        frames(rt, &t)
        for (tile, pinned) in [(55, 0), (150, nil), (250, 202)] as [(Int, Int?)] {
            rt.updateIf { _, tx in tx.scrollKeyTo("cell-\(tile)", at: 80); return false }
            frames(rt, &t)
            if let pinned {
                let header = try #require(rt.element(byKey: "cell-\(pinned)"))
                #expect(abs(header.rect[1]) < 0.5)
                #expect(abs(header.rect[2] - 240) < 0.5)
            } else {
                #expect(rt.element(byKey: "cell-0") == nil)
                #expect(rt.element(byKey: "cell-101") == nil)
            }
        }
    }
}
