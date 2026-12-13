import Testing
import RuneRef
@testable import Rune

@MainActor
@Suite("Reference paint for clipped virtual rows")
struct VirtualReferencePaintTests {
    private struct Model {
        var expanded = false
        var count = 64
    }

    private static func runtime(fullPaint: Bool) -> Runtime<Model> {
        // Unknown extras prevent the ordinary scrolled-box cull but have no
        // drawing semantics. This keeps both runs on the same reference renderer.
        func box(_ original: El<Model>) -> El<Model> {
            var copy = original
            if fullPaint { copy.runtimeExtras["test.forceFullPaint"] = true }
            return copy
        }
        return Runtime(state: Model(), viewport: Vec2(160, 80), pixelScale: 1.25) { state, _ in
            let rows: El<Model> = col().key("rows").wFull().virtualOverscan(2)
                .virtualRowsVersion(state.expanded ? 1 : 0)
                .virtualRows(count: state.count, estimatedRowHeight: 20,
                             key: { _, i in "row-\(i)" }) { model, i in
                    let width: Float = model.expanded ? 95 : 74
                    var row = box(el().wFull().h(20).bg(Color(r: 0.05, g: 0.2, b: 0.3, a: 1)))
                        .child(box(text("Entry \(i)").key("name-\(i)").size(width, 20)
                            .noWrap().label("Label \(i)")))
                    if i == 5 {
                        // A negative offset can bring the child back inside the
                        // viewport even when its parent is several rows away.
                        row = row.child(el().key("protruding").absolute(x: 114, y: -82)
                            .size(18, 9).bg(Color(r: 1, g: 0.1, b: 0, a: 1)))
                    }
                    if i == 9 {
                        row = row.child(el().key("action").absolute(x: 96, y: 0).size(42, 18)
                            .role(.button).label("Open").onPress { $0.expanded.toggle() }.focusable(true))
                    }
                    if i == 10 { row = row.layerOpacity(0.65) }
                    if i == 11 {
                        row = row.transition(.opacity).scale(model.expanded ? 0.92 : 1)
                    }
                    return row
                }
            return col().key("scroll").sizeFull().scrollY().child(rows)
        }
    }

    @Test func clippedBoxesPreserveContentHitsFocusAndTransitions() throws {
        let fast = Self.runtime(fullPaint: false)
        let full = Self.runtime(fullPaint: true)
        func compare(_ now: Double) throws {
            let a = fast.frame(at: now)
            let b = full.frame(at: now)
            let expected = full.elements()
            let actual = fast.elements()
            try #require(actual.count == expected.count)
            for i in actual.indices {
                let same = actual[i] == expected[i]
                try #require(same, "Report mismatch for \(actual[i].path) at \(now)")
            }
            #expect(fast.paintOrderPaths == full.paintOrderPaths)
            // A missing loop has a NaN phase, so compare its exact bits
            // separately before comparing the remaining motion fields.
            let sameMotion = fast.motionElements().elementsEqual(full.motionElements()) { a, b in
                guard a.loopPhase.bitPattern == b.loopPhase.bitPattern else { return false }
                var lhs = a
                var rhs = b
                lhs.loopPhase = 0
                rhs.loopPhase = 0
                return lhs == rhs
            }
            #expect(sameMotion)
            for point in [Vec2(6, 10), Vec2(110, 25), Vec2(120, 47), Vec2(15, 77)] {
                #expect(fast.hitTest(at: point)?.node.path == full.hitTest(at: point)?.node.path)
            }
            let identicalScenes = a == b
            try #require(identicalScenes, "Exact paint stream and atlas mismatch at \(now)")
        }
        for tick in 0..<10 { try compare(Double(tick) / 60) }
        try compare(0.25)
        let info = fast.element(byKey: "name-5")
        let name = try #require(info)
        #expect(name.visible[3] == 0)
        #expect(name.text == "Entry 5" && name.label == "Label 5")
        #expect(fast.element(byKey: "protruding")?.visible[3] == 9)
        #expect(fast.flatNodes.contains { $0.key == "name-5" && $0.paintTraits.contains(.offscreenGeometry) })
        #expect(full.flatNodes.allSatisfy { $0.key != "name-5" || !$0.paintTraits.contains(.offscreenGeometry) })
        for rt in [fast, full] {
            rt.update(at: 0.5) { state, tx in
                state.expanded = true
                tx.scrollTo("scroll", offset: Vec2(0, 151.5), animated: false)
            }
        }
        try compare(0.5)
        for rt in [fast, full] {
            rt.update(at: 0.57) { _, tx in tx.focus("action", ring: true) }
        }
        try compare(0.64)
        try compare(1.5)
        #expect(fast.element(byKey: "action")?.focused == true)
        #expect(fast.element(byKey: "name-10")?.layerOpacity == 0.65)
        for rt in [fast, full] {
            rt.update(at: 2) { state, _ in state.count = 9 }
        }
        try compare(2)
        try compare(2.1)
        try compare(3)
    }

    @Test func visibleLabelsHaveTheSameDetailsOnFirstQueryAndFullInspection() throws {
        func make(_ eager: Bool) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(160, 80), pixelScale: 1.25) { _, _ in
                let rows: El<Void> = col().key("rows").wFull().virtualOverscan(2)
                    .virtualRows(count: 60, estimatedRowHeight: 20, key: { _, i in "row-\(i)" }) { _, i in
                        let label: El<Void> = text("Label \(i)").key("label-\(i)").size(90, 20)
                            .label("Entry \(i)").help("Help \(i)").testId("tag-\(i)")
                            .bg(Color(r: 0.2, g: 0.3, b: 0.41, a: 1))
                            .focusWithinFlat(eager)
                        return row().wFull().h(20).child(label)
                    }
                return col().key("scroll").sizeFull().scrollY().child(rows)
            }
        }
        let actual = make(false), control = make(true)
        for (tick, index) in [0, 1, 34].enumerated() {
            let now = Double(tick)
            for rt in [actual, control] {
                if index != 0 {
                    rt.update(at: now) { _, tx in
                        tx.scrollTo("scroll", offset: Vec2(0, Float(index * 20)), animated: false)
                    }
                }
                _ = rt.frame(at: now)
            }
            let key = "label-\(index)"
            let record = try #require(actual.lastElements.first { $0.key == key && !$0.exiting })
            #expect(record.visible[3] > 0)
            #expect(record.a11yInput == nil)
            #expect(control.lastElements.first { $0.key == key && !$0.exiting }?.a11yInput != nil)
            let label = try #require(actual.element(byKey: key))
            let expected = try #require(control.element(byKey: key))
            #expect(label.testId == "tag-\(index)")
            #expect(label.label == "Entry \(index)")
            #expect(label.help == "Help \(index)")
            let matches = label == expected
            #expect(matches)
            let allMatch = actual.elements() == control.elements()
            #expect(allMatch)
        }
    }

    @Test func rebasedRowsKeepTheirExactScrollPhaseAcrossDPIChanges() throws {
        let base = 320_000_000.0
        func runtime(_ fullPaint: Bool) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(144, 88), pixelScale: 1.5) { _, _ in
                let rows: El<Void> = col().key("rows").wFull().virtualOverscan(2)
                    .virtualRowsVersion(1)
                    .virtualRows(count: 10_040, estimatedRowHeight: 20, key: { _, i in "r\(i)" }) { _, i in
                        var label: El<Void> = text("\(i)").key("n\(i)").noWrap().wFull().h(20)
                        if fullPaint { label.runtimeExtras["test.forceFullPaint"] = true }
                        var row: El<Void> = el().wFull().h(i < 10_000 ? 32_000 : 20).child(label)
                        if fullPaint { row.runtimeExtras["test.forceFullPaint"] = true }
                        return row
                    }
                    .virtualRowHeights { _, i in i < 10_000 ? 32_000 : 20 }
                    .virtualRowHeightsVersion(1)
                return col().key("scroll").sizeFull().scrollY().child(rows)
            }
        }
        let fast = runtime(false)
        let full = runtime(true)
        for rt in [fast, full] { rt.frame(at: 0) }
        for (step, delta) in [1.25, 23.75, 78.125, 45.25].enumerated() {
            let now = Double(step + 1)
            for rt in [fast, full] {
                if step == 2 { rt.setViewport(Vec2(116, 96), pixelScale: 1.25) }
                rt.update(at: now) { _, tx in
                    tx.scrollToInstantF64("scroll", x: 0, y: base + delta)
                }
            }
            for tick in 0..<5 {
                let time = now + Double(tick) / 60
                let samePaint = fast.frame(at: time) == full.frame(at: time)
                let sameReports = fast.elements() == full.elements()
                try #require(samePaint && sameReports)
            }
            #expect(fast.scrollOffset64(forKey: "scroll").y == base + delta)
            #expect(fast.virtualLists.values.first?.isRebased == true)
        }
    }
}
