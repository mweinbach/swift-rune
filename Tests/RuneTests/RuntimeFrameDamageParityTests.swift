import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Frame damage and transaction inspections")
struct RuntimeFrameDamageParityTests {
    @Test("Memoized branches, unchanged plain boxes and relayout-only commits", arguments: [true, false])
    func rebuiltAndRepainted(native: Bool) {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 200), pixelScale: 1) { tick, _ in
            col().key("root").size(200, 200)
                .child(memo("stable", 1) {
                    col().child(el().key("stable-child").size(40, 20).bg(.white))
                })
                .child(el().key("unchanged").size(40, 20).bg(.white))
                .child(memo("dynamic", tick) {
                    col().child(text("tick \(tick)").key("dynamic-text"))
                })
        }
        func draw() -> FrameDamageInfo {
            if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
            return rt.frameDamage()
        }
        #expect(rt.frameDamage() == FrameDamageInfo())
        let first = draw()
        #expect(first.commit == 1)
        #expect(first.presented == nil)
        #expect(first.rebuilt == first.repainted)
        #expect(first.rebuilt.contains { $0.hasSuffix("stable-child") })
        #expect(first.rebuilt.contains { $0.hasSuffix("unchanged") })
        #expect(first.rebuilt.contains { $0.hasSuffix("dynamic-text") })

        rt.update(at: 0) { tick, _ in tick = 1 }
        let next = draw()
        #expect(next.commit == 2)
        #expect(!next.rebuilt.contains { $0.hasSuffix("stable") || $0.hasSuffix("stable-child") })
        #expect(next.rebuilt.contains { $0.hasSuffix("unchanged") })
        #expect(!next.repainted.contains { $0.hasSuffix("unchanged") })
        #expect(next.rebuilt.contains { $0.hasSuffix("dynamic-text") })
        #expect(next.repainted.contains { $0.hasSuffix("dynamic-text") })
        #expect(draw() == next)

        rt.setViewport(Vec2(260, 200), pixelScale: 1)
        let resize = draw()
        #expect(resize.commit == 3)
        #expect(resize.rebuilt.isEmpty)
        #expect(resize.repainted.isEmpty)
    }

    @Test("Position changes retain local paint, size and visual changes invalidate it")
    func localInputs() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { value, _ in
            col().size(300, 200).children([
                el().key("move").size(24, 24).bg(.black).absolute(x: Float(value), y: 0),
                el().key("resize").size(Float(value + 24), 24).bg(.white),
                el().key("recolor").size(24, 24).bg(value == 0 ? .black : .white),
                el().key("border").size(24, 24).border(2, .black).groupBorder(value == 0 ? .black : .white)
            ])
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.1) { tick, _ in tick = 2 }
        _ = rt.frame(at: 0.1)
        let damage = rt.frameDamage()
        #expect(!damage.repainted.contains { $0.hasSuffix("move") })
        #expect(damage.repainted.contains { $0.hasSuffix("resize") })
        #expect(damage.repainted.contains { $0.hasSuffix("recolor") })
        #expect(damage.repainted.contains { $0.hasSuffix("border") })
    }

    struct Model {
        var typed: FrameDamageInfo?
        var erasedCommit: UInt64 = 0
        var memo: ElementMemo?
        var margin: [Float] = []
        var direction: FlexDirection?
        var paths: [String] = []
    }

    @Test("Logical host rectangles, empty and whole frames, typed and erased inspection")
    func presented() throws {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(200, 100), pixelScale: 2) { _, _ in
            memo("btn-memo", 42) { col().size(80, 40).ml(7).mt(3) }
        }
        _ = rt.frame(at: 0)
        rt.recordPresentedDamageI32([SIMD4(20, 40, 120, 90), SIMD4(10, 10, 10, 20), SIMD4(50, 50, 40, 60)])
        let damage = rt.frameDamage()
        #expect(damage.presented == .rects([[10, 20, 50, 25]]))
        rt.update(at: 0.1) { _, tx in
            tx.readFrameDamage { (state: inout Model, sample, _) in state.typed = sample }
            tx.readFrameDamageErased { state, sample, _ in
                guard var value = state as? Model else { return }
                value.erasedCommit = sample.commit
                state = value
            }
            tx.readElements { (state: inout Model, elements, _) in
                guard let entry = elements.first(where: { $0.key == "btn-memo" }) else { return }
                state.memo = entry.memo
                state.margin = entry.margin
                state.direction = entry.layout?.direction
            }
            tx.readElementsErased { state, elements, _ in
                guard var value = state as? Model else { return }
                value.paths = elements.map(\.path)
                state = value
            }
        }
        _ = rt.frame(at: 0.1)
        let sample = try #require(rt.state.typed)
        #expect(sample.presented == damage.presented)
        #expect(sample.commit == rt.state.erasedCommit)
        #expect(rt.state.memo?.path == "btn-memo")
        #expect(rt.state.margin == [7, 3, 0, 0])
        #expect(rt.state.direction == .column)
        #expect(rt.state.paths.contains { $0.hasSuffix("btn-memo") })
        rt.recordPresentedDamageWhole("first")
        #expect(rt.frameDamage().presented == .whole("first"))
        rt.recordPresentedDamageU32([SIMD4(0, 0, 64, 32), SIMD4(128, 128, 128, 160)])
        #expect(rt.frameDamage().presented == .rects([[0, 0, 32, 16]]))
        rt.recordPresentedDamage([SIMD4(64, 32, 12, 6)])
        #expect(rt.frameDamage().presented == .rects([[32, 16, 6, 3]]))
        rt.recordPresentedDamageU32([])
        #expect(rt.frameDamage().presented == .rects([]))
        rt.recordGpuPresentDamage(nil)
        #expect(rt.frameDamage().presented == .whole("whole"))
    }
}
