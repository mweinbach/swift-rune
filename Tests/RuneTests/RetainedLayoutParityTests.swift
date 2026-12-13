import Testing
@testable import Rune

@Suite("Bounded retained layout")
@MainActor
struct RetainedLayoutParityTests {
    private struct Model {
        let status = RetainedRegion()
        let detail = RetainedRegion()
        var phase = 0
        var count = 0
        var edit = TextEdit("unchanged")
    }

    private func runtime(rtl: Bool, second: Bool, baseline: Bool = false) -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(460, 700), pixelScale: 1) { state, _ in
            let status: El<Model> = state.status.view("status") { (model: Model, _: inout Cx<Model>) in
                switch model.phase {
                case 0:
                    return row().key("body").sizeFull().gap(6)
                        .child(text("Idle").key("label"))
                case 1:
                    return row().key("body").sizeFull().gap(8)
                        .child(el().key("dot").size(10, 10).bg(.white))
                        .child(text("Running multi-badge status check").key("label").wrap(.wrap))
                        .child(el().key("badge").size(44, 18).bg(.white))
                default:
                    return col().key("body").sizeFull().gap(2)
                        .child(text("Done").key("label"))
                        .child(el().key("bar").wFull().h(6).bg(.white))
                }
            }.size(320, 44).p(6).border(1, .white)
            var line: El<Model> = row().key("line").size(450, 60).child(status)
                .child(text("sibling").key("sibling").w(80))
            if baseline { line = line.itemsBaseline() }
            var list: El<Model> = col().key("list").sizeFull().itemsStart().dir(rtl ? .rtl : .ltr)
                .child(line)
                .child(textInput(key: "editor", \Model.edit).size(320, 32))
            if second {
                let side: El<Model> = state.detail.view("detail") { (model: Model, _: inout Cx<Model>) in
                    row().key("detail-row").sizeFull()
                        .child(text("Count: \(model.count)").key("count"))
                        .child(el().size(Float(20 + model.count), 12).bg(.black))
                }.size(300, 30)
                list = list.child(side)
            }
            let rows: [El<Model>] = (0..<500).map { index in
                row().key("row-\(index)").size(320, 12).child(text("Line \(index)").key("row-label"))
            }
            return list.children(rows)
        }
    }

    private func compare(_ actual: Runtime<Model>, _ reference: Runtime<Model>) {
        #expect(actual.flatNodes.count == reference.flatNodes.count)
        for (a, b) in zip(actual.flatNodes, reference.flatNodes) {
            if a.path != b.path || a.targetRect != b.targetRect || a.localRect != b.localRect || a.flow != b.flow {
                Issue.record("Geometry differs at \(a.path) \(a.targetRect) vs \(b.path) \(b.targetRect)")
                return
            }
        }
        for key in ["label", "count", "sibling", "editor", "row-499"] {
            #expect(actual.element(byKey: key)?.rect == reference.element(byKey: key)?.rect)
            #expect(actual.element(byKey: key)?.text == reference.element(byKey: key)?.text)
        }
    }

    @Test(arguments: [false, true])
    func independentSubtreesMatchWholeWindowThroughResize(_ rtl: Bool) {
        let actual = runtime(rtl: rtl, second: rtl)
        let reference = runtime(rtl: rtl, second: rtl)
        _ = actual.frame(at: 0)
        _ = reference.frame(at: 0)
        #expect(actual.stats.layoutNodes > 1000)
        for phase in 1...2 {
            actual.updateRetained { state, tx in
                state.phase = phase
                state.count = phase * 3
                tx.retainedOnly(state.status.token())
                if rtl { tx.retainedOnly(state.detail.token()) }
            }
            reference.update { state, _ in state.phase = phase; state.count = phase * 3 }
            _ = actual.frame(at: Double(phase))
            _ = reference.frame(at: Double(phase))
            compare(actual, reference)
            #expect(actual.retainedStats().splices == UInt64(phase))
            #expect(actual.stats.layoutNodes > 0 && actual.stats.layoutNodes <= (rtl ? 12 : 6))
            #expect(actual.retainedRegions.lastSubtreeNodes > 0 && actual.retainedRegions.lastSubtreeNodes <= 6)
            #expect(actual.nodeTextLayouts.count == reference.nodeTextLayouts.count)
        }
        actual.setViewport(Vec2(524, 680))
        reference.setViewport(Vec2(524, 680))
        reference.invalidate()
        _ = actual.frame(at: 3)
        _ = reference.frame(at: 3)
        compare(actual, reference)
    }

    @Test func exportedBaselineRetainsRootMeasurement() {
        let actual = runtime(rtl: false, second: false, baseline: true)
        let reference = runtime(rtl: false, second: false, baseline: true)
        _ = actual.frame(at: 0)
        _ = reference.frame(at: 0)
        actual.updateRetained { state, tx in state.phase = 1; tx.retainedOnly(state.status.token()) }
        reference.update { state, _ in state.phase = 1 }
        _ = actual.frame(at: 1)
        _ = reference.frame(at: 1)
        compare(actual, reference)
        #expect(actual.retainedRegions.lastSubtreeNodes == 0)
        #expect(actual.stats.layoutNodes == reference.stats.layoutNodes)
    }
}
