import Testing
@testable import Rune

@Suite("Keyboard scrolling by axis")
struct HorizontalKeyboardScrollTests {
    private func make(_ view: @escaping (Int, inout Cx<Int>) -> El<Int>) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(300, 200), view: view)
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("wide", ring: false) }
        _ = rt.frame(at: 0.01)
        return rt
    }

    private func offset(_ rt: Runtime<Int>, _ key: String = "wide") throws -> SIMD2<Double> {
        let path = try #require(rt.flatNodes.first { $0.key == key }?.path)
        return rt.preciseScrollOffset(path: path)
    }

    @discardableResult
    private func send(_ rt: Runtime<Int>, _ key: Key, physical: PhysicalKeyCode? = nil, mods: Mods = .none) -> Bool {
        let now = rt.currentTime + 0.016
        let event = KeyEvent(key: key, mods: mods)
        let handled: Bool
        if let code = physical {
            handled = rt.physicalInput(.key(key: code, mods: mods, pressed: true, repeat: false),
                                       fallbackKey: event, at: now)
        } else {
            handled = rt.keyDown(event, at: now)
        }
        _ = rt.frame(at: now)
        return handled
    }

    @Test(arguments: [false, true])
    func focusedLinePageAndBoundaryNavigation(_ physical: Bool) throws {
        let rt = make { _, _ in
            row().key("wide").focusable().size(300, 120).scrollX()
                .child(el().key("content").size(1200, 120).minW(1200))
        }
        let before = rt.viewCommitCount
        let steps: [(Key, PhysicalKeyCode, Double)] = [
            (.arrowRight, .arrowRight, 40), (.arrowRight, .arrowRight, 80), (.arrowLeft, .arrowLeft, 40),
            (.pageDown, .pageDown, 310), (.pageUp, .pageUp, 40), (.end, .end, 900),
            (.arrowRight, .arrowRight, 900), (.home, .home, 0), (.arrowLeft, .arrowLeft, 0),
            (.pageDown, .pageDown, 270),
        ]
        for (key, code, x) in steps {
            #expect(send(rt, key, physical: physical ? code : nil))
            let point = try offset(rt)
            #expect(point == SIMD2(x, 0), "\(key) should reach \(x)")
        }
        #expect(!send(rt, .arrowUp))
        #expect(!send(rt, .arrowDown))
        #expect(!send(rt, .arrowRight, mods: Mods(shift: true)))
        #expect(!send(rt, .arrowRight, mods: Mods(ctrl: true)))
        #expect(rt.viewCommitCount == before)
    }

    @Test func rtlReversesVisualArrowsOnly() throws {
        let rt = make { _, _ in
            row().dir(.rtl).key("wide").size(300, 120).focusable().scrollX()
                .child(el().size(1200, 120).minW(1200))
        }
        let sequence: [(Key, Double)] = [(.arrowLeft, 40), (.arrowRight, 0), (.arrowRight, 0),
                                        (.pageDown, 270), (.pageUp, 0), (.end, 900), (.arrowLeft, 900), (.home, 0)]
        for (key, x) in sequence {
            #expect(send(rt, key))
            let point = try offset(rt)
            #expect(point.x == x)
        }
    }

    @Test(arguments: [false, true])
    func pageUsesVerticalOnlyWhenItOverflows(_ tall: Bool) throws {
        let rt = make { _, _ in
            let height: Float = tall ? 1000 : 175
            return row().key("wide").size(300, 200).focusable().scrollXY()
                .child(el().size(1200, height).minW(1200).minH(height))
        }
        #expect(send(rt, .arrowRight))
        #expect(send(rt, .arrowDown) == tall)
        let moved = try offset(rt)
        #expect(moved == SIMD2(40, tall ? 40 : 0))
        #expect(send(rt, .pageDown))
        let page = try offset(rt)
        #expect(page == (tall ? SIMD2(40, 220) : SIMD2(310, 0)))
        #expect(send(rt, .end))
        let end = try offset(rt)
        #expect(end == (tall ? SIMD2(40, 800) : SIMD2(900, 0)))
    }

    @Test func horizontalKeysWinOverDirectionalFocusOnTheirOwnAxis() throws {
        let rt = make { _, _ in
            col().key("outer").size(300, 200).scrollY().directionalFocus()
                .child(row().key("wide").size(300, 80).minH(80).focusable().scrollX()
                    .child(el().size(1200, 80).minW(1200)))
                .child(el().key("below").focusable().size(300, 80).minH(80))
                .child(el().size(300, 1000).minH(1000))
        }
        #expect(send(rt, .arrowRight))
        let moved = try offset(rt)
        #expect(moved == SIMD2(40, 0))
        #expect(send(rt, .end))
        #expect(send(rt, .arrowDown))
        #expect(rt.focusedKey == "below")
        #expect(send(rt, .pageDown))
        let outer = try offset(rt, "outer")
        let inner = try offset(rt)
        #expect(outer.y > 100 && inner.x == 900)
    }

    @Test func explicitHandlerPrecedesTheBuiltInAction() throws {
        let rt = make { _, _ in
            row().key("wide").focusable().size(300, 120).scrollX()
                .onKey { value, event, _ in
                    guard event.key == .arrowRight else { return false }
                    value += 1
                    return true
                }
                .child(el().size(1200, 120).minW(1200))
        }
        #expect(send(rt, .arrowRight))
        let point = try offset(rt)
        #expect(rt.state == 1 && point.x == 0)
        #expect(send(rt, .end))
        let end = try offset(rt)
        #expect(end.x == 900)
    }
}
