import Testing
@testable import Rune
import RuneRef

@MainActor
@Suite("Explicit focus outlines and roving Tab order")
struct FocusRingGroupTests {
    private static let green = Color.srgb(0, 1, 0, 1)
    private static let red = Color.srgb(1, 0, 0, 1)

    private func control(_ key: String) -> El<Int> {
        el().key(key).size(64, 32).focusable(true).focusOnPress().onClick { $0 += 1 }
    }

    private func greenRings(_ rt: Runtime<Int>, at time: Double) -> Int {
        let scene = rt.frame(at: time)
        let native = rt.renderFrame(at: time)
        let referenceCount = scene.primitives.filter { p in
            p.kind == .roundedRect && p.params.x > 0 && p.border.y > 0.95 && p.border.x < 0.05
        }.count
        let nativeCount = native.instances.filter { p in
            p.params.y == KIND_RECT && p.params.x > 0 && p.border.y > 0.95 && p.border.x < 0.05
        }.count
        #expect(nativeCount == referenceCount)
        return referenceCount
    }

    @Test func withinExceptHandlesEscapedKeysAndNestedWrappers() {
        let rt = Runtime(state: 0, viewport: Vec2(300, 120)) { _, _ in
            row().key("card").size(280, 72).cache()
                .focusWithinRingExcept("action/part").focusWithinRing(2, 1, Self.green)
                .focusWithinRingExcept("action/part").focusWithinRingExcept("more")
                .child(self.control("plain").noFocusRing())
                .child(col().key("action/part").child(self.control("child").focusRing(3, 2, Self.red)))
                .child(self.control("more").noFocusRing())
                .child(self.control("part").noFocusRing())
        }
        #expect(greenRings(rt, at: 0) == 0)
        rt.pointerDown(at: Vec2(10, 10), at: 0.01)
        rt.pointerUp(at: Vec2(10, 10), at: 0.02)
        #expect(greenRings(rt, at: 0.03) == 1)
        #expect(rt.focusedKey == "plain")
        #expect(!rt.focusVisible)
        for (i, key) in ["child", "more", "part", "plain"].enumerated() {
            let now = 0.1 + Double(i) / 10
            #expect(rt.keyDown(KeyEvent(key: .tab), at: now))
            #expect(greenRings(rt, at: now + 0.01) == (i < 2 ? 0 : 1))
            #expect(rt.focusedKey == key)
        }
    }

    @Test func alwaysAppliesToExplicitRingsAndNeverOverridesExclusions() {
        for always in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(300, 160)) { _, _ in
                col().size(280, 150)
                    .child(row().size(220, 32).focusVisibleWithinRing(2, 0, Self.green)
                        .focusRingAlways(always).focusWithinRingExcept("right")
                        .child(self.control("left").noFocusRing()).child(self.control("right").noFocusRing()))
                    .child(row().size(220, 32).focusRingFor("field", 2, 0, Self.green)
                        .focusRingAlways(always).child(self.control("field").noFocusRing()))
                    .child(self.control("explicit").focusRingAlways(always).focusRing(2, 0, Self.green))
                    .child(self.control("off").focusRing(2, 0, Self.green).noFocusRing().focusRingAlways())
            }
            _ = rt.frame(at: 0)
            for (i, key) in ["left", "right", "field", "explicit", "off"].enumerated() {
                let t = 0.1 + Double(i) / 10
                rt.update(at: t) { _, tx in tx.focus(key, ring: false) }
                let applies = key != "right" && key != "off"
                #expect(greenRings(rt, at: t + 0.01) == (always && applies ? 1 : 0))
                #expect(rt.focusedKey == key)
                #expect(!rt.focusVisible)
                rt.update(at: t + 0.02) { _, tx in tx.focus(key, ring: true) }
                #expect(greenRings(rt, at: t + 0.03) == (applies ? 1 : 0))
            }
        }
    }

    @Test func forcedDefaultRingDefersToChildPartAndIndexesOnce() {
        let rt = Runtime(state: 0, viewport: Vec2(300, 300)) { _, cx in
            cx.forceFocusRings()
            cx.focusRing(2, 0, Self.red)
            var group: El<Int> = col().size(200, 300)
            for i in 0..<8 {
                group = group.child(self.control("control-\(i)").child(
                    el().key("part-\(i)").size(40, 20).focusRing(2, 0, Self.green)
                ))
            }
            return group
        }
        let scene = rt.frame(at: 0)
        let redRings = scene.primitives.filter { $0.params.x == 2 && $0.border.x > 0.95 && $0.border.y < 0.05 }
        #expect(redRings.isEmpty)
        #expect(greenRings(rt, at: 0.01) == 8)
        #if DEBUG
        #expect(rt.focusRingOwners.scanned == rt.flatNodes.count)
        #endif
        #expect(rt.focusRingOwners.values.filter { $0 }.count == 8)
    }

    @Test func restrictedTabKeepsExplicitControlsAndRovingGroups() {
        let rt = Runtime(state: 0, viewport: Vec2(320, 320)) { _, _ in
            col().sizeFull()
                .child(self.control("plain").pressOnReturn())
                .child(self.control("allowed").pressOnReturn().tabAlways())
                .child(col().focusGroup().tabAlways()
                    .child(self.control("first")).child(self.control("selected").focusSelected()))
                .child(col().tabAlways().child(self.control("nested")))
                .child(col().focusGroup().child(self.control("group")))
                .child(col().role(.list).focusGroup().child(self.control("list")))
                .child(self.control("last").tabAlways())
        }
        _ = rt.frame(at: 0)
        #expect(rt.focusedKey == nil)
        rt.setFullKeyboardAccess(false)
        for (i, expected) in ["allowed", "selected", "list", "last", "allowed"].enumerated() {
            let t = 0.1 + Double(i) / 10
            #expect(rt.keyDown(KeyEvent(key: .tab), at: t))
            _ = rt.frame(at: t + 0.01)
            #expect(rt.focusedKey == expected)
        }
        #expect(rt.keyDown(KeyEvent(key: .enter), at: 0.6))
        _ = rt.frame(at: 0.61)
        #expect(rt.state == 1)
        #expect(rt.keyDown(KeyEvent(key: .tab, mods: Mods(shift: true)), at: 0.7))
        #expect(rt.focusedKey == "last")
    }

    @Test func tabOptInDoesNotCreateFocusOrBypassRestrictions() {
        let plain: El<Int> = el()
        #expect(plain.tabAlways(false)._cold == nil)
        #expect(!plain.tabAlways().tabAlways(false).tabAlwaysEnabled)
        #expect(!plain.tabAlways().focusable)
        let rt = Runtime(state: 0, viewport: Vec2(320, 320)) { _, _ in
            col().sizeFull()
                .child(self.control("natural").tabAlways())
                .child(self.control("negative").tabAlways().tabIndex(-1))
                .child(self.control("off").tabAlways().disabled())
                .child(self.control("hidden").tabAlways().opacity(0))
                .child(col().disabled().child(self.control("blocked").tabAlways()))
                .child(self.control("second").tabAlways().tabIndex(2))
                .child(self.control("first").tabAlways().tabIndex(1))
        }
        _ = rt.frame(at: 0)
        rt.setFullKeyboardAccess(false)
        for (i, expected) in ["first", "second", "natural", "first"].enumerated() {
            let t = 0.1 + Double(i) / 10
            #expect(rt.keyDown(KeyEvent(key: .tab), at: t))
            #expect(rt.focusedKey == expected)
        }
        rt.update(at: 0.6) { _, tx in tx.focus("off", ring: true) }
        _ = rt.frame(at: 0.61)
        #expect(rt.focusedKey != "off")
        rt.update(at: 0.7) { _, tx in tx.focus("blocked", ring: true) }
        _ = rt.frame(at: 0.71)
        #expect(rt.focusedKey != "blocked")
    }
}
