import Testing
@testable import Rune

@MainActor @Suite
struct DragEndOrderingTests {
    private struct Record {
        var events: [String] = []
        var hide = false
    }

    private func make(_ shared: SharedState<Record>? = nil) -> Runtime<Record> {
        let rt = Runtime(state: Record(), viewport: Vec2(180, 160)) { state, _ in
            func item(_ key: String) -> El<Record> {
                el().key(key).size(70, 40).dragOut { _ in DragItem().text(key) }
                    .onDragStart { record, _ in record.events.append("start " + key) }
                    .onDragOutEnd { record, outcome, _ in record.events.append("end " + key + " " + String(describing: outcome)) }
            }
            if state.hide { return el().sizeFull() }
            return col().key("group").sizeFull().localOnly().child(item("one")).child(item("two").localOnly(false))
        }
        if let shared { rt.linkSharedState(shared, waker: Waker {}) }
        rt.setOsDrag(true)
        _ = rt.frame(at: 0)
        return rt
    }

    @discardableResult
    private func start(_ rt: Runtime<Record>, key: String, at time: Double, taken: Bool = true) throws -> String {
        let node = try #require(rt.flatNodes.first { $0.key == key })
        #expect(rt.startDragOut(path: node.path, at: .zero, now: time))
        if taken {
            #expect(rt.takeDragOutStart()?.key == key)
        }
        return node.path
    }

    @Test(arguments: [false, true])
    func outcomesQueuedBetweenTicksPrecedeLaterStarts(samePath: Bool) throws {
        let rt = make()
        let next = samePath ? "one" : "two"
        let path = try start(rt, key: "one", at: 0.01)
        rt.queueDragEnd(path: path, .moved)
        try start(rt, key: next, at: 0.02)
        #expect(rt.state.events == ["start one", "end one moved", "start " + next])
        rt.queueDragEnd(.copied)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.events == ["start one", "end one moved", "start " + next, "end " + next + " copied"])
        #expect(!rt.isDraggingOut && !rt.dragEndsPending)
    }

    @Test
    func namedAndUnnamedCompletionsPairOnlyOnce() throws {
        let rt = make()
        let first = try start(rt, key: "one", at: 0.01)
        let second = try start(rt, key: "two", at: 0.02)
        rt.queueDragEnd(path: second, .linked)
        rt.queueDragEnd(path: second, .cancelled)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.events == ["start one", "start two", "end two linked"])
        #expect(rt.isDraggingOut)
        rt.finishDragOut(path: first, outcome: .notAccepted, at: 0.04)
        #expect(rt.state.events.last == "end one notAccepted")
        #expect(!rt.isDraggingOut)
        rt.finishDragOut(.copied, at: 0.05)
        #expect(rt.state.events.count == 4)
    }

    @Test
    func hostRejectionRetiresThePendingRequestBeforeCallbacks() throws {
        let rt = make()
        try start(rt, key: "one", at: 0.01, taken: false)
        rt.finishDragOut(.escaped, at: 0.02)
        #expect(rt.takeDragOutStart() == nil)
        _ = rt.frame(at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.events == ["start one", "end one escaped"])
        #expect(!rt.isDraggingOut)
    }

    @Test
    func detachedSourceKeepsTheFallbackCompletion() throws {
        let rt = make()
        try start(rt, key: "one", at: 0.01)
        rt.update(at: 0.02) { record, tx in record.hide = true; tx.instant() }
        _ = rt.frame(at: 0.02)
        #expect(rt.find("one") == nil)
        rt.finishDragOut(.copied, at: 0.03)
        #expect(rt.state.events == ["start one", "end one copied"])
    }

    @Test
    func bothCallbacksHonorTheClosestLocalOnlyScope() throws {
        let shared = SharedState<Record>()
        let rt = make(shared)
        let other = make(shared)
        let revision = shared.revision
        try start(rt, key: "one", at: 0.01)
        rt.finishDragOut(.copied, at: 0.02)
        #expect(shared.revision == revision)
        #expect(other.state.events == ["start one", "end one copied"])
        try start(rt, key: "two", at: 0.03)
        let second = shared.revision
        #expect(second > revision)
        rt.finishDragOut(.linked, at: 0.04)
        #expect(shared.revision > second)
        #expect(other.state.events.last == "end two linked")
    }
}
