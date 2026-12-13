import RuneMotion
import Testing
@testable import Rune

@Suite("Sibling order while exiting")
@MainActor
struct ExitPaintOrderTests {
    private func runtime(_ count: Int, nested: Bool = true) -> Runtime<Set<Int>> {
        Runtime(state: Set(0..<count), viewport: Vec2(220, 180), pixelScale: 1) { live, _ in
            func box(_ i: Int) -> El<Set<Int>> {
                let duration: Float = i == 1 ? 0.8 : i == 2 ? 0.12 : 0.5
                return el().key("box-\(i)").absolute(x: 0, y: 0)
                    .size(Float(40 + i), 40).bg(.white)
                    .transition(.opacity)
                    .transitionMotion(Anim(curve: .linear(0.05)), Anim(curve: .linear(duration)))
            }
            var group: El<Set<Int>> = el().key("group").size(180, 140)
            for i in 0..<count where live.contains(i) { group = group.child(box(i)) }
            return nested ? el().sizeFull().child(group).child(box(count)) : group
        }
    }

    private func widths(_ rt: Runtime<Set<Int>>, native: Bool, at time: Double) -> [Int] {
        if native {
            return rt.renderFrame(at: time).instances
                .filter { $0.params.y == KIND_RECT && $0.rect.w == 40 }
                .map { Int($0.rect.z.rounded()) }
        }
        return rt.frame(at: time).primitives
            .filter { $0.kind == .roundedRect && $0.rect.w == 40 }
            .map { Int($0.rect.z.rounded()) }
    }

    @Test(arguments: [false, true])
    func removingAnyChildKeepsItBeforeLaterSiblings(_ native: Bool) {
        for index in 0..<3 {
            let rt = runtime(3)
            _ = widths(rt, native: native, at: 0)
            #expect(widths(rt, native: native, at: 0.1) == [40, 41, 42, 43])
            #expect(rt.exitPaintSlots.isEmpty)
            rt.update { live, _ in live.remove(index) }
            _ = widths(rt, native: native, at: 0.11)
            #expect(widths(rt, native: native, at: 0.16) == [40, 41, 42, 43])
            #expect(widths(rt, native: native, at: 1.1) == (40...43).filter { $0 != 40 + index })
            #expect(rt.exitPaintSlots.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func consecutiveExitsRemainStableBelowTheNextSibling(_ native: Bool) {
        for count in [6, 50] {
            let rt = runtime(count, nested: false)
            let expected = Array(40..<(40 + count))
            _ = widths(rt, native: native, at: 0)
            #expect(widths(rt, native: native, at: 0.1) == expected)
            rt.update { live, _ in live = [0, count - 1] }
            _ = widths(rt, native: native, at: 0.11)
            #expect(widths(rt, native: native, at: 0.15) == expected)
            #expect(widths(rt, native: native, at: 1.1) == [40, 39 + count])
            #expect(rt.exitPaintSlots.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func removingAnchorRetargetsEarlierExitUntilItCompletes(_ native: Bool) {
        let rt = runtime(4, nested: false)
        _ = widths(rt, native: native, at: 0)
        #expect(widths(rt, native: native, at: 0.1) == [40, 41, 42, 43])
        rt.update { live, _ in live.remove(1) }
        _ = widths(rt, native: native, at: 0.11)
        #expect(widths(rt, native: native, at: 0.16) == [40, 41, 42, 43])
        rt.update { live, _ in live.remove(2) }
        _ = widths(rt, native: native, at: 0.17)
        #expect(widths(rt, native: native, at: 0.2) == [40, 41, 42, 43])
        #expect(widths(rt, native: native, at: 0.4) == [40, 41, 43])
        #expect(widths(rt, native: native, at: 1.2) == [40, 43])
        #expect(rt.exitPaintSlots.isEmpty)
    }
}

extension ExitPaintOrderTests {
    @Test(arguments: [false, true])
    func ranksStickyOverlaysAndIsolatedParentsKeepSiblingSlots(_ native: Bool) {
        for mode in 0..<3 {
            let rt = Runtime(state: Set(0..<6), viewport: Vec2(180, 140), pixelScale: 1) { live, _ in
                func box(_ i: Int) -> El<Set<Int>> {
                    el().key("box-\(i)").absolute(x: 0, y: 0)
                        .size(Float(40 + i), 40).bg(.white)
                        .transition(.opacity)
                        .transitionMotion(Anim(curve: .linear(0.05)), Anim(curve: .linear(0.5)))
                }
                var root: El<Set<Int>> = col().key("group").size(120, 120).child(box(0))
                if live.contains(1) { root = root.child(box(1)) }
                switch mode {
                case 0:
                    return root.child(box(2).paintOrder(-1)).child(box(3))
                case 1:
                    return root.child(box(2).stickyTop()).child(box(3))
                        .child(el().key("tip").size(44, 40).bg(.white).anchored("box-0", side: .bottom))
                        .child(box(5).raise())
                default:
                    return col().sizeFull().child(root.clipRounded(8).opacity(0.8).child(box(2))).child(box(3))
                }
            }
            rt.setPaintKeepStrict(true)
            let expected = [[42, 40, 41, 43], [40, 41, 43, 42, 44, 45], [40, 41, 42, 43]][mode]
            _ = widths(rt, native: native, at: 0)
            #expect(widths(rt, native: native, at: 0.1) == expected)
            rt.update { live, _ in live.remove(1) }
            _ = widths(rt, native: native, at: 0.11)
            for f in 1...45 {
                let values = widths(rt, native: native, at: 0.11 + Double(f) / 60)
                if f == 1 || f == 24 { #expect(values == expected) }
                if f == 45 { #expect(values == expected.filter { $0 != 41 }) }
                #expect(rt.paintKeepMismatches == 0)
            }
            #expect(rt.exitPaintSlots.isEmpty)
        }
    }
}
