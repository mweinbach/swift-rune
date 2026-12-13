#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Window inspection, privacy and semantic revision fences")
struct InspectionSemanticsTests {
    private typealias Object = [String: Any]

    @Test func authoredRoleNamesReachTheTreeAndInspector() throws {
        let rt = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col()
                .child(el().key("drawing").role(.image).size(40, 20))
                .child(el().key("alias").role("img").size(40, 20))
                .child(el().key("tool").role("diagram-tool").size(40, 20))
                .child(el().key("menu").role("café").size(40, 20))
        }
        rt.frame(at: 0)
        let rows = try #require(rt.treeJSON()["elements"] as? [Object])
        func check(_ key: String, role: String, filter: String) throws {
            let row = try #require(rows.first { $0["key"] as? String == key })
            #expect(row["role"] as? String == role)
            let result = InspectionQuery(role: filter, key: key).evaluate(rt, window: "main", frame: 1)
            let match = try #require(result["match"] as? Object)
            #expect(match["role"] as? String == role)
        }
        try check("drawing", role: "image", filter: "IMAGE")
        try check("drawing", role: "image", filter: "img")
        try check("alias", role: "img", filter: "img")
        try check("tool", role: "diagram-tool", filter: "DIAGRAM-TOOL")
        try check("menu", role: "café", filter: "CAFé")
        for (key, role) in [("tool", "group"), ("alias", "image"), ("menu", "CAFÉ"), ("menu", "cafe\u{301}")] {
            let result = InspectionQuery(role: role, key: key).evaluate(rt, window: "main", frame: 1)
            #expect(result["total"] as? Int == 0)
        }
        #expect(ElementRole.image.rawValue == "img")
    }

    @Test func snapshotsAndMotionTracksUseReportedRoleNames() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(200, 140), pixelScale: 1) { _, _ in
            col()
                .child(el().key("drawing").role(.image).size(40, 20))
                .child(el().key("tool").role("diagram-tool").size(40, 20))
                .child(text("Prose").key("p").role("paragraph"))
                .child(text("Label").key("t").role(.text))
        }
        runtime.frame(at: 0)
        let elements = runtime.elements()
        var ids = CaptureIDTable()
        let snapshot = Runecap.snapshotSemantic(runtime, ids: &ids, policy: .strict).snapshot
        let motion = MotionGateRecording(size: (200, 140), hz: 60)
        motion.sample(elements)
        for (key, role) in [("drawing", "image"), ("tool", "diagram-tool"), ("p", "paragraph"), ("t", "text")] {
            let index = try #require(elements.firstIndex { $0.key == key })
            #expect(snapshot.nodes[index].role == role)
            let track = try #require(motion.tracks.first { $0.path == elements[index].path })
            #expect(track.role == role)
            let snap = try #require(track.frames.first?.1)
            #expect((snap.flags & MotionGateSnapFlags.text != 0) == (key == "t"))
        }
    }

    @Test func inspectionSelectorsAndWaitsUseTheBytesInTheRequest() {
        let name = "e\u{301}", other = "\u{e9}"
        let runtime = Runtime(state: 0, viewport: Vec2(160, 90), pixelScale: 1) { _, _ in
            col().key("parent-" + name).child(text("text " + name).key(name)
                .testId("test-" + name).label("label " + name))
        }
        _ = runtime.frame(at: 0)

        func count(_ query: InspectionQuery) -> Int? {
            query.evaluate(runtime, window: "main", frame: 1)["total"] as? Int
        }
        #expect(count(.init(key: name, testID: "test-" + name, label: name,
                            text: name, within: "parent-" + name)) == 1)
        #expect(count(.init(key: other)) == 0)
        #expect(count(.init(testID: "test-" + other)) == 0)
        #expect(count(.init(text: other)) == 0)
        #expect(count(.init(label: other)) == 0)
        #expect(count(.init(key: name, within: "parent-" + other)) == 0)
        // Byte substring search can also select only a combining mark.
        #expect(count(.init(text: "\u{301}")) == 1)
        #expect(InspectionWait(text: "\u{301}").matches(runtime, frame: 1, idle: true))
        #expect(!InspectionWait(text: other).matches(runtime, frame: 1, idle: true))
        #expect(!InspectionWait(key: other).matches(runtime, frame: 1, idle: true))
    }

    @Test func windowSelectionDistinguishesEquivalentUnicodeNames() {
        let runtime = sample()
        let first = InspectionWindow(key: "\u{e9}", target: runtime, inputDenied: false, headless: true)
        let second = InspectionWindow(key: "e\u{301}", target: runtime, inputDenied: false, headless: true)
        let session = InspectionSession(defaultKey: second.key, headless: true)
        defer { session.shutdown() }
        session.register(first)
        #expect(session.window(nil) == nil)
        session.register(second)
        #expect(session.window(nil) === second)
        #expect(session.window(first.key) === first)
        #expect(session.window(second.key) === second)
    }

    private struct State {
        var count = 0
        var secret = false
    }

    private func sample() -> Runtime<State> {
        let runtime = Runtime(state: State(), viewport: Vec2(300, 180), pixelScale: 1) { state, _ in
            let root: El<State> = col().key("root").size(300, 180)
            let button: El<State> = el().key("increment").traceName("public_increment").testId("operation").role(.button)
                .label("Change count").size(110, 26).focusable(true)
                .onClick { state, tx in state.count += 1; tx.commit() }
                .a11yAction("triple") { state, tx in state.count *= 3; tx.commit() }
                .onSecondaryClick { state, _, tx in state.count += 10; tx.commit() }
            return root
                .child(col().key("group").child(button)
                    .child(el().key("other").testId("operation").label("Change other").role(.button).size(90, 26)))
                .child(text("PRIVATE_VALUE").key("pin").secure().label("PRIVATE_LABEL"))
                .child(text("counter \(state.count)").key("allowed").secure(state.secret).w(60 + Float(state.count)))
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func uniqueAmbiguousAndNthResultsUseFilteredMatches() throws {
        let rt = sample()
        let ambiguous = InspectionQuery(role: "BUTTON", testID: "operation", within: "group", limit: 1)
            .evaluate(rt, window: "pane", frame: 4)
        #expect(ambiguous["total"] as? Int == 2)
        #expect(ambiguous["ambiguous"] as? Bool == true)
        #expect((ambiguous["candidates"] as? [Object])?.count == 1)
        let result = InspectionQuery(label: "Change", within: "group", nth: 1, limit: 1)
            .evaluate(rt, window: "pane", frame: 4)
        #expect(result["matched"] as? Bool == true)
        #expect((result["match"] as? Object)?["key"] as? String == "other")
        let password = InspectionQuery(key: "pin").evaluate(rt, window: "pane", frame: 4)
        let candidate = try #require(password["match"] as? Object)
        #expect(candidate["secure"] as? Bool == true)
        #expect(candidate["text"] == nil && candidate["label"] == nil)
        for query in [InspectionQuery(label: "PRIVATE"), InspectionQuery(text: "PRIVATE")] {
            #expect(query.evaluate(rt, window: "pane", frame: 4)["total"] as? Int == 0)
        }
    }

    @Test func waitConditionsUseAllPredicatesAndRequirePresentation() {
        let rt = sample()
        let condition = InspectionWait(key: "increment", text: "count", idle: true, frame: 3)
        #expect(!condition.matches(rt, frame: 2, idle: true))
        #expect(!condition.matches(rt, frame: 3, idle: false))
        #expect(condition.matches(rt, frame: 3, idle: true))
        #expect(!InspectionWait(key: "group").matches(rt, frame: 0, idle: true))
        #expect(InspectionWait(frame: 0).matches(rt, frame: 0, idle: false))
        #expect(!InspectionWait(text: "PRIVATE").matches(rt, frame: 10, idle: true))
    }

    @Test func stalePathIndexCannotLendAnIdentityOrTargetAnAction() throws {
        for invalidIndex in [Int.max, 0] {
            let rt = sample(), tracker = InspectionSemantics()
            let snapshot = tracker.observe(rt, policy: .strict)
            let expected = try #require(snapshot.nodes.firstIndex { $0.staticName == "public_increment" })
            let button = rt.elements()[expected]
            let id = snapshot.nodes[expected].id
            rt.nodeByPath[button.path] = invalidIndex
            let byID = InspectionAction(revision: rt.commitCount, target: .nodeID(id), kind: .click)
            let byKey = InspectionAction(revision: rt.commitCount, target: .key("increment"), kind: .click)
            #expect(throws: InspectionFailure.self) { try tracker.dispatch(byID, to: rt, at: 0.01) }
            #expect(throws: InspectionFailure.self) { try tracker.dispatch(byKey, to: rt, at: 0.01) }
            let stale = tracker.observe(rt, policy: .strict)
            #expect(stale.nodes.count == snapshot.nodes.count)
            #expect(stale.nodes[expected].id != id)
            #expect(stale.nodes[expected].staticName == nil)
            #expect(stale.nodes[expected].id != stale.nodes[0].id)
            #expect(rt.state.count == 0)
        }
    }

    @Test func staleAndUnobservedIdsCannotDispatch() throws {
        let rt = sample(), tracker = InspectionSemantics()
        let old = rt.commitCount
        var action = InspectionAction(revision: old, target: .nodeID(1), kind: .click)
        #expect(throws: InspectionFailure.self) { try tracker.dispatch(action, to: rt, at: 0) }
        let snapshot = tracker.observe(rt, policy: .strict)
        let id = try #require(snapshot.nodes.first { $0.staticName == "public_increment" }?.id)
        action.target = .nodeID(id)
        try tracker.dispatch(action, to: rt, at: 0.01)
        #expect(rt.state.count == 1)
        do {
            try tracker.dispatch(action, to: rt, at: 0.01)
            Issue.record("Reused a pending revision")
        } catch let error as InspectionFailure {
            #expect(error.code == .staleRevision)
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.commitCount > old)
        #expect(throws: InspectionFailure.self) { try tracker.dispatch(action, to: rt, at: 0.03) }
        action.revision = rt.commitCount
        #expect(throws: InspectionFailure.self) { try tracker.dispatch(action, to: rt, at: 0.03) }
        action.target = .key("increment")
        action.kind = .custom
        action.customID = "triple"
        try tracker.dispatch(action, to: rt, at: 0.03)
        #expect(rt.state.count == 3)
        _ = rt.frame(at: 0.04)
        try tracker.dispatch(.init(revision: rt.commitCount, target: .key("increment"), kind: .contextMenu), to: rt, at: 0.05)
        #expect(rt.state.count == 13)
    }

    @Test func historyIsPartitionedByPolicyAndRedactsOldNames() throws {
        let rt = sample(), tracker = InspectionSemantics()
        let first = tracker.diff(rt, window: "screen", frame: 1, idle: true, since: nil, allowKeys: ["allowed"])
        #expect(first["full"] as? Bool == true)
        #expect(first["reason"] as? String == "no_base_requested")
        let baseline = try #require(first["revision"] as? UInt64)
        let mismatch = tracker.diff(rt, window: "screen", frame: 1, idle: true, since: baseline, allowKeys: [])
        #expect(mismatch["reason"] as? String == "base_evicted_or_unknown")
        let bytes = try JSONSerialization.data(withJSONObject: mismatch)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("allowed\""))
        rt.update { state, tx in state.count = 20; tx.settle() }
        _ = rt.frame(at: 0.1)
        let next = tracker.diff(rt, window: "screen", frame: 2, idle: true, since: baseline, allowKeys: ["allowed"])
        #expect(next["full"] as? Bool == false)
        #expect((next["updated"] as? [Object])?.isEmpty == false)
        rt.update { state, tx in state.secret = true; tx.settle() }
        _ = rt.frame(at: 0.2)
        let frozen = tracker.capture(rt, window: "screen", frame: 3, options: .init(), surface: nil)
        #expect(frozen.identity.windowLabel == nil)
        #expect(!frozen.semanticDeltas.isEmpty)
        let capture = String(decoding: try frozen.encoded(), as: UTF8.self)
        for word in ["allowed\"", "PRIVATE_LABEL", "PRIVATE_VALUE", "counter 20"] {
            #expect(!capture.contains(word))
        }
    }

    @Test func evictsBoundedHistoryThenTrimsToActiveSnapshot() {
        let rt = sample(), tracker = InspectionSemantics()
        let base = tracker.observe(rt, policy: .strict).revision
        for i in 1...36 {
            rt.update { state, tx in state.count = i; tx.settle() }
            _ = rt.frame(at: Double(i) / 60)
            tracker.observe(rt, policy: .strict)
            tracker.observe(rt, policy: .strict)
        }
        #expect(tracker.historyCount == 32)
        let before = tracker.retainedBytes
        let old = tracker.diff(rt, window: "main", frame: 37, idle: true, since: base, allowKeys: [])
        #expect(old["reason"] as? String == "base_evicted_or_unknown")
        tracker.trimIdle()
        #expect(tracker.historyCount == 1 && tracker.retainedBytes < before)
        let current = tracker.diff(rt, window: "main", frame: 37, idle: true, since: rt.commitCount, allowKeys: [])
        #expect(current["full"] as? Bool == false)
    }
}
#endif
