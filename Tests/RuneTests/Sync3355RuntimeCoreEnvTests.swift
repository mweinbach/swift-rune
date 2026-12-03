import Foundation
import Testing
@testable import Rune

/// Host system settings reach `Cx` and invalidate memos (upstream runtime/system_settings.rs;
/// e130c780c lifecycle_tests.rs `reduce_motion_and_dynamic_type_propagate_into_cx_and_invalidate_memos`).
@Suite("Sync3355 runtime core: system settings reach Cx")
struct Sync3355RuntimeCoreEnvTests {
    @Test("system text scale reaches Cx and rebuilds memos")
    func textScaleReachesCxAndInvalidatesMemos() {
        var seen: [Float] = []
        let memoRuns = EnvRunCounter()
        let memoCache = MemoCache()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 120)) { _, cx in
            seen.append(cx.systemTextScale())
            return memo("scale-probe", deps: "const", cache: memoCache) {
                memoRuns.add(1)
                return el().key("probe")
            }
        }
        _ = rt.frame(at: 0.0)
        #expect(seen == [1.0])
        #expect(memoRuns.get() == 1)

        rt.setSystemTextScale(33.0 / 17.0)
        _ = rt.frame(at: 0.016)
        #expect(abs((seen.last ?? 0) - 33.0 / 17.0) < 1e-6)
        #expect(memoRuns.get() == 2)

        // Same value: no rebuild.
        rt.setSystemTextScale(33.0 / 17.0)
        _ = rt.frame(at: 0.032)
        #expect(memoRuns.get() == 2)
    }

    @Test("a11yScrollActive is false at rest and true while a scroll glides")
    func a11yScrollActiveTracksScrollMotion() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 120)) { _, _ in
            col().key("list").scrollY().wFull().hFull().children((0..<40).map { i in
                el().key("row\(i)").h(30)
            })
        }
        _ = rt.frame(at: 0.0)
        #expect(!rt.a11yScrollActive)
        rt.update(at: 0.016) { _, tx in tx.scrollTo("list", offset: Vec2(0, 600), animated: true) }
        _ = rt.frame(at: 0.032)
        #expect(rt.a11yScrollActive)
        for i in 2..<200 { _ = rt.frame(at: Double(i) * 0.016) }
        #expect(!rt.a11yScrollActive)
    }

    @Test("Tab focus moves fire onFocusChange on both ends")
    func tabFocusFiresFocusChange() {
        struct S { var log: [String] = [] }
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 120)) { _, _ in
            col().children([
                el().key("a").size(80, 30).focusable(true).onKey { _, _, _ in false }
                    .onFocusChange { s, on, _ in s.log.append("a:\(on)") },
                el().key("b").size(80, 30).focusable(true).onKey { _, _, _ in false }
                    .onFocusChange { s, on, _ in s.log.append("b:\(on)") },
            ])
        }
        _ = rt.frame(at: 0.0)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.focusedKey == "a")
        #expect(rt.state.log == ["a:true"])
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.focusedKey == "b")
        #expect(rt.state.log == ["a:true", "a:false", "b:true"])
    }

    @Test("ElementInfo.text falls back to the label of a role-text element without text")
    func elementInfoTextFallsBackToLabel() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 120)) { _, _ in
            col().children([
                row().key("rolling").role(.text).label("42").children([text("4"), text("2")]),
                row().key("group").label("not text").size(20, 20),
            ])
        }
        _ = rt.frame(at: 0.0)
        #expect(rt.element(byKey: "rolling")?.text == "42")
        #expect(rt.element(byKey: "group")?.text == nil)
    }

    @Test("system languages and reduced transparency reach Cx")
    func languagesAndReducedTransparencyReachCx() {
        var languages: [[String]] = []
        var transparency: [Bool] = []
        let memoRuns = EnvRunCounter()
        let memoCache = MemoCache()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 120)) { _, cx in
            languages.append(cx.systemLanguages())
            transparency.append(cx.systemReducedTransparency())
            return memo("env-probe", deps: "const", cache: memoCache) {
                memoRuns.add(1)
                return el().key("probe")
            }
        }
        _ = rt.frame(at: 0.0)
        rt.setSystemLanguages(["de-DE"])
        _ = rt.frame(at: 0.016)
        #expect(languages.last == ["de-DE"])
        #expect(memoRuns.get() == 2)
        rt.setSystemReducedTransparency(true)
        _ = rt.frame(at: 0.032)
        #expect(transparency.last == true)
        #expect(memoRuns.get() == 3)
    }
}

private final class EnvRunCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add(_ n: Int) { lock.lock(); value += n; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}
