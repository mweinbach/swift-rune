import Testing
@testable import Rune

@Suite("App-owned virtual windows", .serialized)
struct WindowedVirtualItemsTests {
    private final class App {
        var views = 0
        var visible = true
        var editor = TextEdit("")
    }

    private final class Source: WindowedVirtualItems {
        var generation: UInt64 = 1
        var nextOrder: [String]?
        var order: [String]
        var calls = 0
        var builds: [String] = []
        var memoBuilds: [String] = []
        var priorities: [String: Float] = [:]
        var limit: Int?
        var opacity: [String: Live<Float>] = [:]
        var labels: [String: LiveText] = [:]
        var editor: String?
        var nested: String?

        init(_ keys: [String]) { order = keys }

        func set(_ keys: [String]) {
            generation += 1
            order = keys
        }

        func take() -> [String] {
            defer { builds.removeAll() }
            return builds
        }

        func version() -> UInt64 { generation }
        func keys() -> [String] { calls += 1; return order }
        func mountBudget() -> Int? { limit }
        func mountPriority(_ key: String) -> Float { priorities[key] ?? 0 }

        func build(_ key: String) -> El<App> {
            builds.append(key)
            if let nextOrder {
                self.nextOrder = nil
                set(nextOrder)
            }
            let x = Float(Int(key.dropFirst()) ?? 0) * 50
            if key == nested {
                return el().size(40, 40).absolute(x: x, y: 0).virtualItems(Source(["inner"]))
            }
            if key == editor {
                return el().size(90, 40).absolute(x: x, y: 0)
                    .child(textInput(key: "field", \App.editor).size(90, 40).label("Type"))
            }
            let handle = opacity[key] ?? Live<Float>(1)
            opacity[key] = handle
            return memo("item", 0) {
                self.memoBuilds.append(key)
                let content: El<App> = self.labels[key].map { text("M").liveText($0) } ?? el()
                return content.size(40, 40).absolute(x: x, y: 0).liveOpacity(handle)
                    .focusable().role(.button).label("Node \(key)")
            }
        }
    }

    private func runtime(_ source: Source, withList: Bool = false) -> Runtime<App> {
        let rt = Runtime(state: App(), viewport: Vec2(680, 320), pixelScale: 1) { app, _ in
            app.views += 1
            let outside: El<App> = el().key("outside").size(40, 28).focusable().role(.button).label("Outside")
            guard app.visible else { return outside }
            let canvas: El<App> = el().key("canvas").size(560, 260).virtualItems(source)
            var root: El<App> = row().child(canvas).child(outside)
            if withList {
                let list: El<App> = col().key("list").virtualRows(100, 24, key: { _, i in "r-\(i)" }) { _, _ in
                    el().size(60, 24)
                }
                root = root.child(col().key("scroller").size(60, 96).scroll(.default).child(list))
            }
            return root
        }
        rt.collectKeyWarnings = true
        // Drain ordinary frame work. settleAll explicitly requests a new
        // view and would conceal how many builds the source itself caused.
        for i in 0..<60 {
            _ = rt.frame(at: Double(i) / 60)
            if !rt.isAnimating && rt.nextWakeDeadline == nil { break }
        }
        return rt
    }

    private func keys(_ rt: Runtime<App>) -> [String] {
        guard let parent = rt.flatNodes.firstIndex(where: { $0.el.keyId == "canvas" }) else { return [] }
        return rt.flatNodes.compactMap { $0.parentIndex == parent ? $0.el.keyId : nil }
    }

    @Test func remountKeepsIdentitiesMemoAndLiveSubscriptions() throws {
        let src = Source(["n0", "n1", "n2"])
        let rt = runtime(src)
        #expect(rt.state.views == 1)
        #expect(keys(rt) == src.order)
        #expect(src.take() == src.order)
        #expect(src.memoBuilds == src.order)
        let id = try #require(rt.flatNodes.first { $0.el.keyId == "n1" }?.nodeId)
        let removedLive = try #require(src.opacity["n0"])
        #expect(rt.liveSubscriptions.contains { $0.sourceId == removedLive.source.id })
        src.set(["n1", "n2", "n3"])
        _ = rt.frame(at: 0.03)
        #expect(!rt.isAnimating)
        #expect(rt.nextWakeDeadline == nil)
        #expect(rt.state.views == 1)
        #expect(keys(rt) == src.order)
        #expect(src.take() == ["n3"])
        #expect(src.memoBuilds == ["n0", "n1", "n2", "n3"])
        #expect(rt.flatNodes.first { $0.el.keyId == "n1" }?.nodeId == id)
        #expect(!rt.liveSubscriptions.contains { $0.sourceId == removedLive.source.id })
        src.set(["n2", "n1", "n3"])
        _ = rt.frame(at: 0.05)
        #expect(keys(rt) == src.order)
        #expect(src.take().isEmpty)
        #expect(rt.state.views == 1)
        #expect(src.calls == 3)
    }

    @Test func liveTextDoesNotReshapeAnUnchangedStayingItem() {
        let src = Source(["n0", "n1"])
        src.labels["n0"] = LiveText("old")
        let rt = runtime(src)
        src.labels["n0"]?.set("new")
        _ = rt.frame(at: 0.03)
        #expect(rt.element(byKey: "n0")?.text == "new")
        src.set(["n0"])
        _ = rt.frame(at: 0.05)
        #expect(keys(rt) == ["n0"])
        #expect(rt.element(byKey: "n0")?.text == "new")
        #expect(rt.stats.shaped == 0)
        #expect(rt.state.views == 1)
        #expect(src.take() == ["n0", "n1"])
    }

    @Test func pinnedItemRemainsAccessibleUntilBlur() {
        let src = Source(["n0", "n1"])
        let rt = runtime(src)
        let tree = rt.accessibilityJSON()
        #expect(tree.contains("Node n0"))
        #expect(tree.contains("Node n1"))
        #expect(!tree.contains("Node n2"))
        #expect(!tree.contains("\"setSize\""))
        #expect(!tree.contains("\"position\""))
        rt.update(at: 0.02) { _, tx in tx.focus("n0") }
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedKey == "n0")
        src.set(["n1", "n2"])
        _ = rt.frame(at: 0.05)
        #expect(keys(rt) == ["n1", "n2", "n0"])
        let updated = rt.accessibilityJSON()
        #expect(updated.contains("Node n0"))
        #expect(updated.contains("Node n1"))
        #expect(updated.contains("Node n2"))
        rt.update(at: 0.06) { _, tx in tx.focus("outside") }
        _ = rt.frame(at: 0.07)
        _ = rt.frame(at: 0.09)
        #expect(keys(rt) == src.order)
        #expect(rt.focusedKey == "outside")
        #expect(!rt.accessibilityJSON().contains("Node n0"))
    }

    @Test func pinnedEditorReceivesKeysAfterLeavingTheWindow() {
        let src = Source(["e0", "n3"])
        src.editor = "e0"
        let rt = runtime(src)
        rt.update(at: 0.02) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.03)
        src.set(["n3"])
        _ = rt.frame(at: 0.05)
        #expect(keys(rt) == ["n3", "e0"])
        #expect(rt.focusedKey == "field")
        _ = rt.keyDown(KeyEvent(key: .text("!")), at: 0.06)
        #expect(rt.state.editor.text == "!")
    }

    @Test func aSlashedKeyPinsTheExactItemAcrossHiddenRelease() {
        let src = Source(["n0", "n0/child"])
        src.editor = "n0/child"
        let rt = runtime(src)
        rt.update(at: 0.02) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedKey == "field")
        src.set(["n1"])
        rt.releaseHidden()
        #expect(rt.windowedItems.live.isEmpty)
        _ = rt.frame(at: 0.05)
        #expect(keys(rt) == ["n1", "n0/child"])
        #expect(rt.focusedKey == "field")
    }

    @Test func mountPriorityOrdersAdmissionAndPaintOrderIsStable() {
        let src = Source([])
        src.limit = 4
        let rt = runtime(src)
        src.priorities = [
            "n0": .nan, "n1": 5, "n2": 1, "n3": .infinity, "n4": 2, "n5": 1,
            "n6": 0.5, "n7": -.infinity, "n8": 3, "n9": 4,
        ]
        src.set((0..<10).map { "n\($0)" })
        _ = rt.frame(at: 0.03)
        #expect(rt.isAnimating)
        #expect(src.take() == ["n2", "n4", "n5", "n6"])
        #expect(keys(rt) == ["n2", "n4", "n5", "n6"])
        _ = rt.frame(at: 0.05)
        #expect(rt.isAnimating)
        #expect(src.take() == ["n0", "n1", "n8", "n9"])
        #expect(keys(rt) == ["n0", "n1", "n2", "n4", "n5", "n6", "n8", "n9"])
        _ = rt.frame(at: 0.07)
        #expect(src.take() == ["n3", "n7"])
        #expect(keys(rt) == src.order)
        #expect(!rt.isAnimating)
        #expect(rt.nextWakeDeadline == nil)
        #expect(rt.state.views == 1)
        src.limit = 0
        src.set(["n10", "n11"])
        _ = rt.frame(at: 0.09)
        #expect(rt.isAnimating)
        #expect(keys(rt) == ["n10"])
        _ = rt.frame(at: 0.11)
        #expect(keys(rt) == src.order)
        #expect(!rt.isAnimating)
    }

    @Test func aNewGenerationPublishedDuringBuildRequestsAnotherFrame() {
        let src = Source(["n0"])
        let rt = runtime(src)
        src.nextOrder = ["n2"]
        src.set(["n1"])
        _ = rt.frame(at: 0.03)
        #expect(keys(rt) == ["n1"])
        #expect(rt.isAnimating)
        _ = rt.frame(at: 0.05)
        #expect(keys(rt) == ["n2"])
        #expect(!rt.isAnimating)
        #expect(rt.state.views == 1)
    }

    @Test func duplicateKeysNeverSynthesizeExtraRows() {
        let src = Source(["n0", "n0", "n1", "n1"])
        let rt = runtime(src)
        #expect(keys(rt) == ["n0", "n1"])
        #expect(src.take() == ["n0", "n1"])
        #expect(rt.keyWarnings.filter { $0.contains("duplicate virtual item key") }.count == 2)
    }

    @Test func coexistsWithRowsAndNestedSourcesFallBackToTheView() {
        let src = Source(["n0", "n1"])
        let rt = runtime(src, withList: true)
        let views = rt.state.views
        src.set(["n1", "n2"])
        _ = rt.frame(at: 0.03)
        #expect(keys(rt) == src.order)
        #expect(rt.state.views == views)
        #expect(!rt.virtualLists.isEmpty)
        src.nested = "n3"
        src.set(["n1", "n3"])
        _ = rt.frame(at: 0.05)
        #expect(rt.state.views > views)
        #expect(keys(rt) == src.order)
        #expect(rt.flatNodes.contains { $0.el.keyId == "inner" })
        rt.update(at: 0.06) { app, _ in app.visible = false }
        _ = rt.frame(at: 0.07)
        #expect(rt.windowedItems.live.isEmpty)
    }

    @Test func abandoningAPassPublishesNeitherCulledFocusNorWindowMembership() throws {
        let app = App()
        app.editor.focused = true
        let rt = Runtime(state: app, viewport: Vec2(100, 30), pixelScale: 1) { _, _ in el().sizeFull() }
        _ = rt.frame(at: 0)
        var trial = Runtime<App>.VirtualExpansionContext()
        let plain: El<App> = textInput(key: "field", \App.editor)
        for field in [plain.disabled(), plain.focusable(false)] {
            var seen: [String: Int] = [:]
            rt.collectVirtualInputs(in: field, parentPath: "/row", siblingIndex: 0,
                siblingKeysSeen: &seen, rowKey: "row", targetPath: nil, targetKey: nil,
                out: &trial.virtualInputs)
            let entry = try #require(trial.virtualInputs.values.first)
            #expect(trial.virtualInputs.count == 1)
            #expect(entry.el.hasEditLens)
            #expect(entry.el.a11yDisabled)
            #expect(app.editor.focused)
        }
        var node: El<App> = el().size(80, 30)
        let source = Source(["n1"])
        let window = try #require(AnyVirtualItems(source).window)
        rt.expandWindowedItems(&node, source: window, path: "/trial", remount: false, forceAll: true,
            geometry: rt.currentMemoGeometry(), envHash: 0, pass: 1, context: &trial)
        #expect(trial.itemPlans["/trial"]?.desired == ["n1"])
        #expect(node.children.count == 1)
        #expect(rt.virtualInputs.isEmpty)
        #expect(rt.windowedItems.live.isEmpty)
        // The retry starts from a new value, with no staged requests from the trial.
        rt.update(at: 0.01) { _, _ in }
        _ = rt.frame(at: 0.02)
        #expect(rt.virtualInputs.isEmpty)
        #expect(rt.windowedItems.live.isEmpty)
        #expect(rt.focusedKey == nil)
    }

    @Test func progressResetsTheStagnationCounter() {
        var fill = ItemWindowFill()
        let idle = fill.step(now: 0, wanted: false, missing: 0, versionChanged: false)
        #expect(!idle)
        #expect(!fill.resuming(at: 100))
        for missing in (1...30).reversed() {
            let draw = fill.step(now: 0.01 * Double(30 - missing), wanted: true, missing: missing, versionChanged: false)
            #expect(draw)
            #expect(fill.isFilling)
        }
        _ = fill.step(now: 0.3, wanted: false, missing: 0, versionChanged: false)
        #expect(fill.phase == .idle)
    }

    @Test func churnBacksOffAndDoesNotRestartAStaleAttempt() throws {
        var fill = ItemWindowFill()
        var time = 0.0
        for delay in [0.05, 0.1, 0.2] {
            for _ in 0..<20 where fill.wake == nil {
                _ = fill.step(now: time, wanted: true, missing: 20, versionChanged: true)
            }
            let wake = try #require(fill.wake)
            #expect(abs(wake.due - time - delay) < 0.00001)
            let premature = fill.resume(attempt: wake.attempt, now: time)
            #expect(!premature)
            time = wake.due
            let resumed = fill.resume(attempt: wake.attempt, now: time)
            #expect(resumed)
        }
        for _ in 0..<20 {
            _ = fill.step(now: time, wanted: true, missing: 20, versionChanged: true)
        }
        #expect(fill.phase == .stalled)
        #expect(!fill.resuming(at: time + 1))
        fill.reset()
        #expect(fill.phase == .idle)
        for _ in 0..<20 {
            _ = fill.step(now: time, wanted: true, missing: 20, versionChanged: true)
        }
        let stale = try #require(fill.wake)
        _ = fill.step(now: time, wanted: false, missing: 0, versionChanged: false)
        let restarted = fill.resume(attempt: stale.attempt, now: stale.due + 1)
        #expect(!restarted)
        #expect(fill.phase == .idle)
    }
}
