import Testing
@testable import Rune

@Suite("Landmark entry, ownership and remembered focus")
struct LandmarkEntryTests {
    private enum Eligibility: CaseIterable {
        case ready, disabled, inert, hidden, removed
    }

    private func control(_ name: String) -> El<Eligibility> {
        el().key(name).size(60, 24).focusable()
    }

    private func make() -> Runtime<Eligibility> {
        let rt = Runtime(state: Eligibility.ready, viewport: Vec2(320, 250)) { availability, _ in
            var pane: El<Eligibility> = row().key("tabs").role(.navigation).size(320, 30)
                .child(control("first"))
            var entry = control("preferred").landmarkEntry()
            switch availability {
            case .ready, .removed: break
            case .disabled: entry = entry.disabled()
            case .hidden: entry = entry.hidden()
            case .inert: entry = entry.inert()
            }
            if availability != .removed { pane = pane.child(entry) }
            return col().sizeFull().child(pane.child(control("third")))
                .child(row().key("main").role(.main).size(320, 30)
                    .child(control("other")).child(control("last").landmarkEntry()))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func enter(_ rt: Runtime<Eligibility>, _ name: String, _ t: Double, back: Bool = false) {
        #expect(rt.keyDown(KeyEvent(key: .f(6), mods: Mods(shift: back)), at: t))
        #expect(rt.focusedKey == name)
        _ = rt.frame(at: t)
    }

    @Test func historyWinsAndIsValidatedAgainstTheCurrentPane() {
        let rt = make()
        enter(rt, "preferred", 0.1)
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.2))
        #expect(rt.focusedKey == "third")
        enter(rt, "last", 0.3)
        enter(rt, "third", 0.4)
        enter(make(), "last", 0.1, back: true)
    }

    @Test func unavailableTargetsFallBackToTheFirstOwnedStop() {
        for availability in Eligibility.allCases where availability != .ready {
            let rt = make()
            enter(rt, "preferred", 0.1)
            enter(rt, "last", 0.2)
            rt.update { state, _ in state = availability }
            _ = rt.frame(at: 0.3)
            enter(rt, "first", 0.4)
        }
    }

    @Test func nestedPanesNeverDonateTheirEntryToAWrapper() {
        let rt = Runtime(state: Eligibility.ready, viewport: Vec2(320, 250)) { _, _ in
            let inner: El<Eligibility> = row().key("inner").role(.search).size(300, 30)
                .child(control("nested-first")).child(control("nested").landmarkEntry())
            let wrapper: El<Eligibility> = col().key("wrapper").role(.form).size(300, 80)
                .child(inner).child(control("outer"))
            return col().role(.main).sizeFull().child(wrapper)
                .child(row().key("nav").role(.navigation).size(300, 30).child(control("last")))
        }
        _ = rt.frame(at: 0)
        enter(rt, "outer", 0.1)
        enter(rt, "nested", 0.2)
        enter(rt, "last", 0.3)
        enter(rt, "outer", 0.4)
    }

    @Test func rovingGroupEntersSelectedThenRemembersTheLastVisitedRow() {
        let rt = Runtime(state: Eligibility.ready, viewport: Vec2(320, 250)) { _, _ in
            let group: El<Eligibility> = col().role(.listbox).focusGroup().landmarkEntry().size(200, 80)
                .child(control("one")).child(control("two").focusSelected()).child(control("three"))
            let main: El<Eligibility> = col().role(.main).size(300, 130).child(control("other")).child(group)
            return col().sizeFull().child(main)
                .child(row().role(.navigation).size(300, 30).child(control("last")))
        }
        _ = rt.frame(at: 0)
        enter(rt, "two", 0.1)
        #expect(rt.keyDown(KeyEvent(key: .arrowDown), at: 0.2))
        #expect(rt.focusedKey == "three")
        enter(rt, "last", 0.3)
        enter(rt, "three", 0.4)
    }
}
