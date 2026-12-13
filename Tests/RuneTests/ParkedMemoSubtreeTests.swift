// crates/rune/src/runtime/commit/memo_reuse/parked_tests.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Parked flattened memo subtrees")
struct ParkedMemoSubtreeTests {
    private enum Kind { case cards, retry, siblings, small, field, secure }
    private struct Model {
        let cached: Bool
        let kind: Kind
        let retained = RetainedRegion()
        var tab = 0
        var version = 0
        var tick = 0
        var inert = false
        var changeCard = false
        var protected = false
        var edit = TextEdit("draft")
    }

    private static func tabBody(_ model: Model) -> El<Model> {
        let tab = model.tab
        var body: El<Model> = col().wFull().gap(4).p(8)
            .motion(Spring(duration: 0.28, bounce: 0.12))
            .hoverMotionWithin(Spring(duration: 0.18, bounce: 0), Spring(duration: 0.12, bounce: 0))
        for i in 0..<(model.kind == .small ? 2 : 8) {
            var card: El<Model> = memo("sub-card-\(tab)-\(i)", deps: tab,
                                       cache: model.cached ? nil : MemoCache()) {
                row().wFull().gap(6).p(6).radius(4).bg(.black)
                    .child(el().size(12, 12).radius(6).bg(.white).key("dot"))
                    .child(text("Tab \(tab) item \(i) body text").wFull().wrap(.wrap).key("lbl"))
            }
            if model.changeCard && i == 3 { card = card.bg(.white) }
            body = body.child(card)
        }
        if model.kind == .field { body = body.child(textInput(key: "editor", \Model.edit)) }
        if model.kind == .secure { body = body.child(text("private").key("secret").secure()) }
        return body
    }

    private static func siblings(_ state: Model) -> El<Model> {
        if state.tab != 0 { return col().wFull().h(260).child(text("Other tab").key("other")) }
        let status = state.retained.view("status") { (model: Model, _: inout Cx<Model>) in
            row().wFull().h(28).key("status-inner").child(text("step=\(model.tick)").key("status-lbl"))
        }.wFull().h(28)
        var page: El<Model> = col().wFull().h(260).gap(2)
        for i in 0..<8 {
            page = page.child(row().key("sib-row-\(i)").wFull().h(22)
                .child(el().size(10, 10).bg(.white).key("dot"))
                .child(text("Sibling row \(i)").key("txt")))
        }
        return page.child(status).child(text("Footer").key("footer"))
    }

    private func runtime(_ cached: Bool = true, _ kind: Kind = .cards) -> Runtime<Model> {
        Runtime(state: Model(cached: cached, kind: kind), viewport: Vec2(480, 360),
                pixelScale: 1, systemDark: true) { state, cx in
            // The fresh variant uses the same named memo and version for
            // diagnostic equality, discarding its cache after every call.
            let body = memo("tab-\(state.tab)", deps: state.version,
                            cache: state.cached ? nil : MemoCache()) {
                state.kind == .siblings ? Self.siblings(state) : Self.tabBody(state)
            }
            var root: El<Model> = col().key("root").wFull().hFull().gap(6).inert(state.inert)
            if kind == .retry {
                let height: Float = state.tab == 0 ? 24 : 44
                let seen = cx.layout("probe")?[3] ?? height
                root = root.child(el().key("probe").size(160, height).bg(.white))
                    .child(text("seen \(Int(seen))").key("seen"))
            } else if kind != .siblings {
                root = root.child(text("tick \(state.tick)").key("header"))
            }
            return root.child(body).secure(state.protected)
        }
    }

    private func step(_ clients: [Runtime<Model>], _ frame: Int, tab: Int? = nil,
                      instant: Bool = true, edit: ((inout Model) -> Void)? = nil) {
        let at = Double(frame) / 60
        for client in clients {
            if tab != nil || edit != nil {
                client.update(at: at) { model, tx in
                    if instant { tx.instant() }
                    if let tab { model.tab = tab }
                    edit?(&model)
                }
            }
            _ = client.frame(at: at)
            #expect(client.retainedLayout.liveSlotCount == client.flatNodes.count)
            #expect(client.flatNodes.allSatisfy { node in
                client.nodeByPath[node.path] == node.index && client.nodeIndexById[node.nodeId] == node.index
            })
        }
        guard clients.count == 2 else { return }
        let a = clients[0], b = clients[1]
        #expect(a.elements() == b.elements(), "frame \(frame)")
        #expect(a.isAnimating == b.isAnimating)
        #expect(a.flatNodes.map(\.parentIndex) == b.flatNodes.map(\.parentIndex))
        #expect(a.flatNodes.map(\.targetRect) == b.flatNodes.map(\.targetRect))
        #expect(a.flatNodes.map(\.clipRect) == b.flatNodes.map(\.clipRect))
    }

    @Test func warmRestoreKeepsNestedMemoProjectionWithoutParkingLayoutSlots() {
        let rt = runtime(), fresh = runtime(false), clients = [rt, fresh]
        step(clients, 0)
        #expect(rt.memo.parkedMemoStatistics.count == 0)
        step(clients, 1, tab: 1)
        let parked = rt.memo.parkedMemoStatistics
        #expect(parked.count == 1 && parked.splices == 0)
        #expect(parked.nodes >= 16 && parked.bytes > 0 && parked.leaseBytes >= parked.bytes)
        step(clients, 2, tab: 0)
        #expect(rt.memo.parkedMemoStatistics.splices == 1)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        step(clients, 3, instant: false) { $0.tick += 1 }
        #expect(rt.replayedFlatMemoNodes >= 16)
        step(clients, 4) { $0.version += 1 }
        #expect(rt.replayedFlatMemoNodes >= 24)
        step(clients, 5) { $0.version += 1; $0.changeCard = true }
        #expect(rt.replayedFlatMemoNodes == 0)
    }

    @Test func inheritedMotionContextScaleAndFontEpochMustStillAgree() {
        for scenario in 0..<3 {
            let rt = runtime(), clients = [rt, runtime(false)]
            step(clients, 0)
            step(clients, 1, tab: 1)
            #expect(rt.memo.parkedMemoStatistics.count == 1)
            if scenario == 0 {
                for client in clients {
                    let original = client.textSystem.families()
                    let family = original.sans == "monospace" ? "sans-serif" : "monospace"
                    #expect(client.textSystem.setFamilies(sans: family, mono: original.mono))
                }
            } else if scenario == 1 {
                for client in clients { client.setViewport(Vec2(480, 360), pixelScale: 2) }
                step(clients, 2)
            }
            step(clients, 3, tab: 0) { $0.inert = scenario == 2 }
            #expect(rt.memo.parkedMemoStatistics.splices == 0)
            if scenario == 0 {
                // A text epoch change also disallows parking the stale outgoing tab.
                #expect(rt.memo.parkedMemoStatistics.count == 0)
            }
        }
    }

    @Test func boundedByAgeCountAndMemoryAndClearedAtRest() throws {
        // Cross the entry limit while remaining inside the age, byte and
        // grace-commit limits. Each strip has the minimum 16 mounted nodes.
        let blocks = ParkedMemoStore.countLimit > 32 ? 32 : 4
        let tabs = ParkedMemoStore.countLimit / blocks + 2
        let rt = Runtime(state: 0, viewport: Vec2(480, 360), pixelScale: 1) { tab, _ in
            var root: El<Int> = col().sizeFull()
            for block in 0..<blocks {
                let strip: El<Int> = memo("t\(tab)-b\(block)", deps: tab) {
                    var strip: El<Int> = row().wFull().h(8)
                    for i in 0..<15 { strip = strip.child(el().key("c\(i)").size(3, 3)) }
                    return strip
                }
                root = root.child(strip)
            }
            return root
        }
        func open(_ tab: Int, at step: Int) {
            let time = Double(step) / 60
            rt.update(at: time) { state, tx in state = tab; tx.instant() }
            _ = rt.frame(at: time)
        }
        _ = rt.frame(at: 0)
        for tab in 1...tabs {
            open(tab, at: tab)
            let stats = rt.memo.parkedMemoStatistics
            #expect(rt.retainedLayout.liveSlotCount == rt.flatNodes.count)
            #expect(stats.count <= ParkedMemoStore.countLimit)
            #expect(stats.nodes <= ParkedMemoStore.nodeLimit)
            #expect(stats.accountedBytes <= ParkedMemoStore.byteLimit)
            #expect(stats.leaseBytes <= ParkedMemoStore.byteLimit)
        }
        #if os(iOS) || os(Android) || os(WASI)
        #expect(ParkedMemoStore.countLimit == 16)
        #expect(ParkedMemoStore.byteLimit == 2 << 20)
        #else
        #expect(ParkedMemoStore.countLimit == 256)
        #expect(ParkedMemoStore.byteLimit == 3 << 20)
        #endif
        #expect(rt.memo.parkedMemoStatistics.count == ParkedMemoStore.countLimit)
        #expect(rt.memo.parkedMemoStatistics.leaseBytes > 0)
        rt.memo.rest()
        #expect(rt.memo.parkedMemoStatistics.count == 0)
        #expect(rt.memo.parkedMemoStatistics.nodes == 0)
        #expect(rt.memo.parkedMemoStatistics.leaseBytes == 0)
        open(0, at: tabs + 1)
        #expect(rt.memo.parkedMemoStatistics.count == blocks)
        rt.memo.clear()
        #expect(rt.memo.parkedMemoStatistics.leaseBytes == 0)
        open(1, at: tabs + 2)
        open(2, at: tabs + 3)
        let start = try #require(rt.memo.parkedMemoRecords().first?.parkedAt)
        _ = rt.memo.trimUnused(now: start + 0.5, maximumAge: 1)
        #expect(rt.memo.parkedMemoStatistics.count == blocks)
        _ = rt.memo.trimUnused(now: start + 1.01, maximumAge: 1)
        #expect(rt.memo.parkedMemoStatistics.count == 0)
        #expect(rt.memo.parkedMemoStatistics.leaseBytes == 0)
    }

    @Test func nineTabsReleaseParkedLabelsAndRecoverMeasuredGeometry() throws {
        let rt = runtime(), clients = [rt, runtime(false)]
        step(clients, 0)
        let original = rt.nodeTextLayouts.mapValues { $0.box }
        #expect(original.count == 8)
        for tab in 1...8 { step(clients, tab, tab: tab) }
        let stats = rt.memo.parkedMemoStatistics
        #expect(stats.count == 8)
        #expect(stats.accountedBytes <= ParkedMemoStore.byteLimit)
        #expect(stats.leaseBytes <= ParkedMemoStore.byteLimit)
        // A warm projection must leave the fresh layout in place even if
        // another owner still holds a reference to a previously drawn label.
        for client in clients { client.textSystem.clearLayoutCaches() }
        step(clients, 9, tab: 0)
        #expect(rt.memo.parkedMemoStatistics.splices > stats.splices)
        for (id, box) in original {
            let layout = try #require(rt.nodeTextLayouts[id])
            #expect(layout.box !== box)
            #expect(layout.box.shapeKey == box.shapeKey)
            #expect(layout.box.shaped.size == box.shaped.size)
        }
    }

    @MainActor @Test func oversizedCustomGeometryDropsOnlyTheLayout() {
        final class Heavy: TextMeasurer {
            func layout(_ request: TextMeasureRequest) -> MeasuredText? {
                let clusters = (0..<2500).map { k in
                    VisualCluster(bytes: 0..<1, x: Float(k)..<Float(k + 1))
                }
                let carets = (0..<2500).map { CaretStop(byte: 0, x: Float($0)) }
                return MeasuredText(lines: [
                    MeasuredLine(bytes: 0..<request.display.utf8.count, top: 0, height: 16,
                                 baseline: 12, advance: 40, clusters: clusters, carets: carets)
                ])
            }
        }
        let system = TextSystem.withConfig(FontConfig().bundledFonts(false).measurer(Heavy()))
        let rt = Runtime(state: 0, viewport: Vec2(240, 120), pixelScale: 1, textSystem: system) { tab, _ in
            let body: El<Int> = memo("ct-\(tab)", deps: tab) {
                var body: El<Int> = col().wFull().child(text("x").key("heavy"))
                for i in 0..<15 { body = body.child(el().size(4, 4).key("p-\(i)")) }
                return body
            }
            return col().key("root").sizeFull().child(body)
        }
        _ = rt.frame(at: 0)
        let original = rt.nodeTextLayouts.values.first { $0.box.shaped.custom != nil }?.box
        #expect(original != nil)
        rt.update(at: 0.02) { tab, tx in tab = 1; tx.instant() }
        _ = rt.frame(at: 0.02)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        rt.textSystem.clearLayoutCaches()
        rt.update(at: 0.04) { tab, tx in tab = 0; tx.instant() }
        _ = rt.frame(at: 0.04)
        let current = rt.nodeTextLayouts.values.first { $0.box.shaped.custom != nil }?.box
        #expect(current != nil && current !== original)
        #expect(current?.shaped.size == original?.shaped.size)
    }

    @Test func oneLargeDetachParksInDocumentOrderWithinTheStagingBudget() {
        let total = ParkedMemoStore.countLimit + 4
        let rt = Runtime(state: false, viewport: Vec2(400, 200)) { hidden, _ in
            var page: El<Bool> = col().sizeFull()
            guard !hidden else { return page }
            for i in 0..<total {
                let panel: El<Bool> = memo("panel-\(i)", deps: i) {
                    var strip: El<Bool> = row().wFull().h(6)
                    for j in 0..<16 {
                        strip = strip.child(el().key("cell-\(j)").size(4, 4).bg(.black))
                    }
                    return strip
                }
                page = page.child(panel)
            }
            return page
        }
        _ = rt.frame(at: 0)
        let ids = rt.flatNodes.compactMap { n in n.parentIndex == 0 ? n.nodeId : nil }
        #expect(ids.count == total)
        rt.update(at: 0.01) { hidden, tx in hidden = true; tx.instant() }
        _ = rt.frame(at: 0.01)
        let parked = rt.memo.parkedMemoRecords()
        #expect(!parked.isEmpty)
        #expect(parked.count <= ParkedMemoStore.countLimit)
        #expect(parked.map(\.root) == Array(ids.prefix(parked.count)))
        #expect(parked.reduce(0) { $0 + $1.bytes } <= ParkedMemoStore.byteLimit)
        #expect(parked.reduce(0) { $0 + $1.nodes } <= ParkedMemoStore.nodeLimit)
        #expect(rt.retainedLayout.liveSlotCount == 1)
    }

    @Test func evictionAndSmallerBudgetsReleaseTheOldestProjections() {
        let rt = runtime()
        step([rt], 0)
        step([rt], 1, tab: 1)
        let singleBytes = rt.memo.parkedMemoStatistics.accountedBytes
        #expect(singleBytes > rt.memo.parkedMemoStatistics.bytes)
        rt.memo.evictPrefix("tab-0")
        #expect(rt.memo.parkedMemoStatistics.count == 0)
        #if DEBUG
        rt.memo.setParkedMemoLimitForTesting(singleBytes + 256)
        step([rt], 2, tab: 2)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        let first = rt.memo.parkedMemoRecords().first?.root
        step([rt], 3, tab: 3)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        #expect(rt.memo.parkedMemoStatistics.accountedBytes <= singleBytes + 256)
        #expect(rt.memo.parkedMemoStatistics.leaseBytes <= singleBytes + 256)
        #expect(rt.memo.parkedMemoRecords().first?.root != first)
        rt.memo.rest()
        rt.memo.setParkedMemoLimitForTesting(1)
        step([rt], 4, tab: 4)
        #expect(rt.memo.parkedMemoStatistics.count == 0)
        #expect(rt.memo.parkedMemoStatistics.leaseBytes == 0)
        #endif
    }

    @Test func ineligibleBodiesNeverPark() {
        for kind: Kind in [.small, .field, .secure] {
            let rt = runtime(true, kind)
            step([rt], 0)
            step([rt], 1, tab: 1)
            step([rt], 2, tab: 0)
            #expect(rt.memo.parkedMemoStatistics.count == 0)
            #expect(rt.memo.parkedMemoStatistics.splices == 0)
        }
    }

    @Test func protectedAncestorPreventsReusingAnUnprotectedProjection() {
        for kind: Kind in [.cards, .siblings] {
            let rt = runtime(true, kind), clients = [rt, runtime(false, kind)]
            step(clients, 0)
            step(clients, 1, tab: 1)
            #expect(rt.memo.parkedMemoStatistics.count == 1)
            step(clients, 2, tab: 0) { $0.protected = true }
            #expect(rt.memo.parkedMemoStatistics.splices == 0)
            #expect(!rt.elements().contains { $0.text?.contains("item") == true || $0.text?.contains("Sibling row") == true })
        }
    }

    @Test func siblingHostMustBeStagedExactlyOnceAtItsAddress() throws {
        let rt = runtime(true, .siblings)
        step([rt], 0)
        let mounted = try #require(rt.flatNodes.first { $0.el._cold?.retainedRegion != nil })
        let host = mounted.el
        let id = try #require(host._cold?.retainedRegion?.id)
        let registry = RetainedRegistry<Model>()
        let address = FlatChildPaths.Address(path: mounted.path, key: host.storageKeyId, id: mounted.nodeId)
        let wrong = FlatChildPaths.Address(path: "other", key: "other", id: NodeId.hash("other"))
        #expect(!registry.permitsSiblingRestore(id, host: host, at: address))
        registry.stage(id)
        #expect(registry.permitsSiblingRestore(id, host: host, at: address))
        #expect(!registry.permitsSiblingRestore(id, host: host, at: wrong))
        registry.stage(id)
        #expect(!registry.permitsSiblingRestore(id, host: host, at: address))
    }

    @Test func rapidRestoreWhileExitingMatchesFreshAnimation() {
        let rt = runtime(), clients = [rt, runtime(false)]
        step(clients, 0)
        step(clients, 1, tab: 1, instant: false)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        #expect(rt.elements().contains { $0.exiting })
        step(clients, 2)
        step(clients, 3)
        step(clients, 4, tab: 0, instant: false)
        #expect(rt.memo.parkedMemoStatistics.splices == 1)
        for frame in 5...49 { step(clients, frame) }
        #expect(!rt.elements().contains { $0.exiting })
    }

    @Test func retryDoesNotConsumeTheParkedSnapshotOrLoseTheOutgoingTab() {
        let rt = runtime(true, .retry), clients = [rt, runtime(false, .retry)]
        step(clients, 0)
        step(clients, 1, tab: 1)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        step(clients, 2, tab: 0)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        #expect(rt.memo.parkedMemoStatistics.splices >= 2)
        #expect(rt.element(byKey: "seen")?.text == "seen 24")
    }

    @Test func retainedSiblingRangeRestoresWithoutRevivingTheHost() {
        let rt = runtime(true, .siblings), clients = [rt, runtime(false, .siblings)]
        step(clients, 0)
        step(clients, 1, tab: 1)
        #expect(rt.memo.parkedMemoStatistics.count == 1)
        step(clients, 2, tab: 0) { $0.tick = 7 }
        #expect(rt.memo.parkedMemoStatistics.splices == 1)
        #expect(rt.memo.parkedMemoStatistics.count == 0)
        #expect(rt.element(byKey: "status-lbl")?.text == "step=7")
        #expect(rt.verifyRetainedRegions().isEmpty)
    }
}
