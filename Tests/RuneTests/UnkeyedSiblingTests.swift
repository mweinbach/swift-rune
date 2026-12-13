import Testing
@testable import Rune

@Suite("Unkeyed sibling identity", .serialized)
struct UnkeyedSiblingTests {
    private struct Model {
        var inserted = false
        var downs: [String] = []
    }

    private func fixture(keyed: Bool, initiallyInserted: Bool = false) -> Runtime<Model> {
        typealias Box = El<Model>
        let rt = Runtime(state: Model(inserted: initiallyInserted), viewport: Vec2(400, 300), pixelScale: 1) { model, _ in
            func keyedIfNeeded(_ box: Box, _ name: String) -> Box { keyed ? box.key(name) : box }
            func mark(_ name: String, _ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Box {
                keyedIfNeeded(el().absolute(x: x, y: y).size(w, h).onDrag { state, drag, _ in
                    if drag.phase == .down { state.downs.append(name) }
                }, name)
            }
            var root: Box = el().size(400, 300)
            let tool: Box = el().absolute(x: 0, y: 0).size(60, 30).label("Insert").onPress { $0.inserted = true }
            root = root.child(keyedIfNeeded(tool, "tool"))
            if model.inserted { root = root.child(mark("knob", 300, 200, 20, 20)) }
            return root.child(mark("mark", 100, 100, 80, 60)).child(mark("handle", 250, 20, 20, 30))
        }
        rt.collectKeyWarnings = true
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        #expect(rt.keyWarnings.isEmpty)
        return rt
    }

    @Test(arguments: [false, true], [1, 2, 3])
    func unchangedMarkTakesAPressDuringAnInsertion(keyed: Bool, frames: Int) {
        let rt = fixture(keyed: keyed)
        rt.pointerDown(at: Vec2(10, 10), at: 0.017)
        rt.pointerUp(at: Vec2(10, 10), at: 0.018)
        for frame in 1...frames { _ = rt.frame(at: 0.016 + Double(frame) / 60) }
        #expect(rt.state.inserted)
        rt.pointerDown(at: Vec2(140, 130), at: 0.070)
        _ = rt.frame(at: 0.080)
        rt.pointerUp(at: Vec2(140, 130), at: 0.081)
        _ = rt.frame(at: 0.096)
        #expect(rt.state.downs == ["mark"])
    }

    @Test func removalLandsAtTheNewFrames() {
        let rt = fixture(keyed: false, initiallyInserted: true)
        rt.update(at: 0.02) { state, _ in state.inserted = false }
        _ = rt.frame(at: 0.032)
        rt.pointerDown(at: Vec2(140, 130), at: 0.033)
        rt.pointerUp(at: Vec2(140, 130), at: 0.034)
        _ = rt.frame(at: 0.048)
        #expect(rt.state.downs == ["mark"])
    }

    @Test(arguments: [false, true])
    func warningsAreCollectedOncePerShiftedParent(keyed: Bool) {
        let rt = fixture(keyed: keyed)
        for step in 1...3 {
            rt.update(at: 0.02 * Double(step)) { model, _ in model.inserted.toggle() }
            _ = rt.frame(at: 0.02 * Double(step) + 0.01)
            if keyed {
                #expect(rt.keyWarnings.isEmpty)
            } else {
                #expect(rt.keyWarnings.count == 1)
                #expect(rt.keyWarnings.first?.contains(".key(") == true)
                #expect(rt.keyWarnings.first?.contains(String(reflecting: rt.flatNodes[0].path)) == true)
            }
        }
    }

    @Test func inFlowPositionsStillSpring() throws {
        let rt = Runtime(state: false, viewport: Vec2(200, 300), pixelScale: 1) { inserted, _ in
            var root: El<Bool> = col().size(200, 300)
            if inserted { root = root.child(el().size(100, 60)) }
            return root.child(el().size(100, 40)).child(el().size(100, 40))
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        rt.update(at: 0.017) { state, _ in state = true }
        _ = rt.frame(at: 0.033)
        let path = rt.flatNodes[2].path
        let position = try #require(rt.elements().first { $0.path == path }).rect[1]
        #expect(position > 40 && position < 60)
    }

    private enum Change: CaseIterable {
        case handler, childHandler, decorative, trailing, memo, inert
    }

    @Test func systemMenuAndSecondaryPressAreDistinctEvenWithIdenticalBounds() {
        let rt = Runtime(state: false, viewport: Vec2(400, 300), pixelScale: 1) { inserted, _ in
            let mark: El<Bool> = el().absolute(x: 120, y: 100).size(60, 40)
            var root: El<Bool> = el().size(400, 300)
            if inserted {
                root = root.child(mark.systemContextMenu({ _ in PopupMenu().item("more", "More") },
                                                        onAction: { _, _, _ in }))
            }
            return root.child(mark.onSecondaryClick { _, _, _ in })
        }
        rt.collectKeyWarnings = true
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { flag, _ in flag = true }
        _ = rt.frame(at: 0.02)
        #expect(rt.keyWarnings.count == 1)
    }

    @Test func diagnosticsInspectHandlersAndChildren() {
        for change in Change.allCases {
            let rt = Runtime(state: false, viewport: Vec2(400, 300), pixelScale: 1) { inserted, _ in
                var root: El<Bool> = el().size(400, 300)
                if change == .memo {
                    let card: El<Bool> = memo("card", 0) {
                        col().absolute(x: 10, y: 10).size(80, 60)
                            .child(el().size(20, 10))
                            .child(row().child(el().size(10, 10)).child(el().size(10, 10).onPress { _ in }))
                    }
                    root = root.child(card)
                }
                let x: Float = change == .handler ? 120 : 300
                let extra: El<Bool> = el().absolute(x: x, y: 100).size(60, 40)
                if inserted && change != .trailing { root = root.child(extra) }
                var mark: El<Bool> = el().absolute(x: 120, y: 100).size(60, 40)
                if change == .childHandler {
                    mark = mark.child(el().size(10, 10).onPress { _ in })
                } else if change != .decorative {
                    mark = mark.onPress { _ in }
                }
                if change == .inert { mark = mark.inert() }
                root = root.child(mark)
                if inserted && change == .trailing { root = root.child(extra) }
                return root
            }
            rt.collectKeyWarnings = true
            _ = rt.frame(at: 0)
            rt.update(at: 0.01) { flag, _ in flag = true }
            _ = rt.frame(at: 0.02)
            let shouldWarn = change == .handler || change == .childHandler || change == .memo
            #expect(rt.keyWarnings.count == (shouldWarn ? 1 : 0), "\(change): \(rt.keyWarnings)")
        }
    }

    @Test func reorderedMemoForestsPreserveRootsAndIgnoreInvalidSpans() {
        let rt = Runtime(state: false, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let one: El<Bool> = col().key("one").child(el().size(20, 10))
            let two: El<Bool> = col().key("two").child(col().child(el().size(10, 10)))
            return col().child(one).child(two)
        }
        _ = rt.frame(at: 0)
        let nodes = rt.flatNodes
        let reordered = [(3..<6, 3..<6), (1..<3, 1..<3), (4..<12, 1..<9), (0..<2, 2..<3)]
        let separate = UnkeyedSiblings.interiors(reordered, old: nodes, new: nodes)
        let forest = UnkeyedSiblings.interiors([(1..<6, 1..<6)], old: nodes, new: nodes)
        #expect(separate.before == [2..<3, 4..<6])
        #expect(separate.after == separate.before)
        #expect(forest.after == separate.after)
        #expect(forest.before == separate.before)
    }
}
