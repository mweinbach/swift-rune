import RuneMotion
import Testing
@testable import Rune

@Suite("Touch, deferred reads and focus through #5301")
struct RuntimeSync5301Tests {
    @Test func holdConsumesOnlySecondaryTargets() {
        for secondary in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
                let pad = El<Int>().sizeFull().onClick { $0 += 1 }
                return secondary ? pad.onSecondaryClick { state, _, _ in state += 10 } : pad
            }
            _ = rt.frame(at: 0)
            let point = Vec2(40, 40)
            rt.touchDown(id: 1, at: point, time: 0, holdClock: 0)
            rt.fireTouchHold(at: 1)
            #expect(rt.state == (secondary ? 10 : 0))
            rt.fireTouchHold(at: 2)
            rt.touchUp(id: 1, at: point, time: 2.1)
            #expect(rt.state == (secondary ? 10 : 1))
            #expect(!rt.touching())
        }
    }

    @Test func pickLiveOnlyIsScopedToOneRead() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in el().sizeFull() }
        _ = rt.frame(at: 0)
        let stale = rt.updateIf { _, tx in
            tx.elementAt(10, 10) { (n: inout Int, _, tx) in n += 1; tx.instant(); tx.liveOnly() }
            return false
        }
        #expect(!stale)
        #expect(!rt.needsCommit)
        for first in [true, false] {
            let changed = rt.updateIf { _, tx in
                for live in [first, !first] {
                    tx.elementAt(10, 10) { (n: inout Int, _, tx) in
                        n += 1
                        if live { tx.liveOnly() }
                    }
                }
                return false
            }
            #expect(changed)
            #expect(rt.needsCommit)
            _ = rt.frame(at: 0.1)
        }
        #expect(rt.state == 5)
    }

    @Test func staleFocusAndModalIndicesAreIgnored() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in el().sizeFull() }
        _ = rt.frame(at: 0)
        rt.nodeByPath["gone"] = 50
        rt.focusedPath = "gone"
        rt.activeModalPath = "gone"
        #expect(!rt.keyDown(KeyEvent(key: .escape), at: 1))
        #expect(rt.modalScopeTabOrder([-1, 0, 50]) == [0])
    }
}
