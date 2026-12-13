import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Prebuilt retained subtrees")
struct PrebuiltRetainedTests {
    private final class Model {
        var show = false
        var move = false
        var tick = 0
        var views = 0
        var builds: [String] = []
    }

    private static func cached(_ region: RetainedRegion, _ tag: String) -> El<Model> {
        let host: El<Model> = region.view("\(tag)-reg") { state, _ in
            state.builds.append(tag)
            return text("\(tag):\(state.tick)").key("\(tag)-txt").size(200, 32)
        }
        return col().key("\(tag)-wrap").size(200, 32).child(host.size(200, 32))
    }

    @Test func clonedAndMovedPrebuiltRegionsMountAndSplice() {
        let first = RetainedRegion(), second = RetainedRegion()
        let prebuilt = Self.cached(first, "pre")
        var moved: El<Model>? = Self.cached(second, "mv")
        let rt = Runtime(state: Model(), viewport: Vec2(240, 120), pixelScale: 1) { state, _ in
            state.views += 1
            var root: El<Model> = col().sizeFull()
            if state.show { root.pushChild(prebuilt) }
            if state.move, let inner = moved {
                moved = nil
                root.children.append(inner)
            }
            return root
        }
        _ = rt.frame(at: 0)
        #expect(!first.isMounted && !second.isMounted)
        rt.update { s, tx in s.show = true; tx.instant() }
        _ = rt.frame(at: 0.02)
        #expect(first.isMounted)
        #expect(rt.element(byKey: "pre-txt")?.text == "pre:0")
        let views = rt.state.views
        rt.updateRetained { s, tx in s.tick = 1; tx.instant(); first.invalidate() }
        _ = rt.frame(at: 0.04)
        #expect(rt.state.views == views)
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.element(byKey: "pre-txt")?.text == "pre:1")
        rt.update { s, tx in s.show = false; s.move = true; tx.instant() }
        _ = rt.frame(at: 0.06)
        #expect(!first.isMounted && second.isMounted)
        #expect(rt.element(byKey: "mv-txt")?.text == "mv:1")
        #expect(prebuilt.children.first?.children.isEmpty == true)
    }

    private final class Items: WindowedVirtualItems {
        let cached: El<Model>
        var include = false
        init(_ value: El<Model>) { cached = value }
        func version() -> UInt64 { include ? 2 : 1 }
        func keys() -> [String] { include ? ["regular", "r-item"] : ["regular"] }
        func build(_ key: String) -> El<Model> {
            if key == "r-item" { return cached }
            return el().size(200, 32).child(text(key))
        }
    }

    @Test func retainedItemsAndPortalRowsExpandOnlyInTheLiveWindow() {
        let itemRegion = RetainedRegion(), portalRegion = RetainedRegion()
        let items = Items(Self.cached(itemRegion, "vi"))
        let cached = Self.cached(portalRegion, "pv")
        let rt = Runtime(state: Model(), viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            var trigger: El<Model> = el().key("trigger").size(80, 28)
            if state.show {
                let list: El<Model> = col().key("list").w(200).growth().virtualRows(
                    4, 32, key: { _, i in "pr-\(i)" }
                ) { _, i in
                    if i == 0 { return cached }
                    return el().size(200, 32).child(text("plain-\(i)"))
                }
                trigger = trigger.portal("pop", col().key("vp").size(200, 80).scrollY().child(list))
            }
            return col().sizeFull()
                .child(col().key("vitems").size(200, 80).virtualItems(items))
                .child(trigger)
                .child(el().absolute(x: 0, y: 0).size(300, 200).overlayTarget("pop"))
        }
        _ = rt.frame(at: 0)
        #expect(!itemRegion.isMounted && !portalRegion.isMounted)
        _ = rt.updateIf { _, tx in items.include = true; tx.instant(); return false }
        _ = rt.frame(at: 0.02)
        #expect(itemRegion.isMounted)
        #expect(rt.element(byKey: "vi-txt")?.text == "vi:0")
        #expect(rt.state.builds.filter { $0 == "vi" }.count == 1)
        rt.update { s, tx in s.show = true; tx.instant() }
        _ = rt.frame(at: 0.04)
        #expect(portalRegion.isMounted)
        #expect(rt.element(byKey: "pv-txt")?.text == "pv:0")
        #expect(rt.portalWarnings().isEmpty)
    }

    @Test func copiedOwnerAndOverlayHostRelocateRetainedContent() throws {
        let region = RetainedRegion()
        let owner: El<Model> = el().key("trigger").size(80, 28).portal("pop", Self.cached(region, "cp"))
        let host: El<Model> = el().key("host").absolute(x: 0, y: 0).size(300, 200).overlayTarget("pop")
        let rt = Runtime(state: Model(), viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            el().key("root").sizeFull().children(state.show ? [owner, host] : [host])
        }
        _ = rt.frame(at: 0)
        #expect(!region.isMounted)
        #expect(rt.portalScans == 0)
        rt.update { state, tx in state.show = true; tx.instant() }
        _ = rt.frame(at: 0.02)
        #expect(region.isMounted)
        #expect(rt.portalWarnings().isEmpty)
        let info = try #require(rt.element(byKey: "cp-txt"))
        #expect(info.text == "cp:0")
        #expect(info.path.contains("/#p"))
        rt.update { state, tx in state.show = false; tx.instant() }
        _ = rt.frame(at: 0.04)
        #expect(!region.isMounted)
    }

    @Test func eagerVirtualRowsNeverStageOffscreenRetainedBodies() {
        let first = RetainedRegion(), last = RetainedRegion()
        var rows: [El<Model>] = [Self.cached(first, "first")]
        rows += (1..<99).map { el().key("row-\($0)").size(200, 32) }
        rows.append(Self.cached(last, "last"))
        let list: El<Model> = col().key("rows").wFull().growth().children(rows)
            .virtualOverscan(0, 0).virtualize(32)
        let rt = Runtime(state: Model(), viewport: Vec2(200, 96), pixelScale: 1) { _, _ in
            col().key("vp").sizeFull().scrollY().child(list)
        }
        _ = rt.frame(at: 0)
        #expect(first.isMounted && !last.isMounted)
        #expect(rt.state.builds.contains("first"))
        #expect(!rt.state.builds.contains("last"))
        rt.update { _, tx in tx.scrollTo("vp", x: 0, y: 3_104); tx.instant() }
        _ = rt.frame(at: 0.1)
        #expect(last.isMounted && !first.isMounted)
        #expect(rt.element(byKey: "last-txt")?.text == "last:0")
    }

    private final class UnmountCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private func mountedRow(_ owner: RetainedRegion, key: String) -> El<Model> {
        let body: El<Model> = owner.view("vr-\(key)") { state, _ in
            state.builds.append(key)
            return text("\(key):\(state.tick)").key("vr-\(key)-txt").size(300, 40)
        }
        return col().size(300, 40).child(body.size(300, 40))
    }

    private func jump(_ rt: Runtime<Model>, to position: Float, bothAxes: Bool = false) {
        _ = rt.updateIf { _, tx in
            tx.instant()
            if bothAxes { tx.scrollTo("vp", x: 0, y: position) }
            else { tx.scrollToY("vp", position) }
            return false
        }
        _ = rt.frame(at: rt.currentTime + 1 / 60)
    }

    private func settle(_ rt: Runtime<Model>) {
        for _ in 0..<100 {
            _ = rt.frame(at: rt.currentTime + 1 / 120)
            if !rt.isAnimating && !rt.hasPendingCommit { break }
        }
    }

    @Test(arguments: [false, true])
    func stayingRowCanSpliceButEnteringAndLeavingRowsRebuild(finishOverscan: Bool) throws {
        let near = RetainedRegion(), far = RetainedRegion()
        let cached8 = mountedRow(near, key: "r8")
        let cached45 = mountedRow(far, key: "r45")
        let rt = Runtime(state: Model(), viewport: Vec2(300, 200), pixelScale: 1) { state, _ in
            state.views += 1
            let list: El<Model> = col().key("list").w(300).growth().virtualOverscan(1, 0.5)
                .virtualRows(60, 40, key: { _, i in "r\(i)" }) { _, i in
                    if i == 8 { return cached8 }
                    if i == 45 { return cached45 }
                    return el().size(300, 40).child(text("plain-\(i)"))
                }
            return col().size(300, 200).child(col().key("vp").sizeFull().scrollY().child(list))
        }
        settle(rt)
        try #require(near.isMounted && !far.isMounted)
        let fired = UnmountCount()
        let subscription = try #require(near.onUnmount { fired.increment() })
        defer { withExtendedLifetime(subscription) {} }
        let views = rt.state.views
        let before = rt.stats
        #expect(rt.nextCommitKind() == .remount)
        jump(rt, to: 320)
        #expect(rt.stats.remounts > before.remounts)
        #expect(rt.stats.rebuilds == before.rebuilds)
        #expect(rt.state.views == views)
        #expect(near.isMounted && fired.value == 0)
        if finishOverscan { settle(rt) }
        let previous = rt.retainedStats()
        rt.updateRetained { state, tx in state.tick += 1; tx.instant(); near.invalidate() }
        _ = rt.frame(at: rt.currentTime + 1 / 60)
        #expect(rt.retainedStats().splices == previous.splices + 1, "\(rt.retainedStats())")
        #expect(rt.element(byKey: "vr-r8-txt")?.text == "r8:1")
        #expect(rt.state.views == views)
        // The next instant jump must use the spliced row cache even
        // when the two-axis request carries a default glide spring.
        let afterSplice = rt.stats
        jump(rt, to: 400, bothAxes: true)
        #expect(rt.stats.remounts > afterSplice.remounts)
        #expect(rt.stats.rebuilds == afterSplice.rebuilds)
        #expect(rt.element(byKey: "vr-r8-txt")?.text == "r8:1")
        #expect(rt.state.views == views)
        let prior = rt.stats.rebuilds
        jump(rt, to: 960)
        #expect(rt.stats.rebuilds > prior)
        #expect(!near.isMounted && !far.isMounted)
        #expect(fired.value == 1)
        let afterExit = rt.stats.rebuilds
        jump(rt, to: 1760)
        #expect(rt.stats.rebuilds > afterExit)
        #expect(far.isMounted)
        #expect(rt.element(byKey: "vr-r45-txt")?.text == "r45:1")
        settle(rt)
        let beforeSplice = rt.stats.rebuilds
        rt.updateRetained { state, tx in state.tick += 1; tx.instant(); far.invalidate() }
        _ = rt.frame(at: rt.currentTime + 1 / 60)
        #expect(rt.stats.rebuilds == beforeSplice)
        #expect(rt.retainedStats().splices == previous.splices + 2)
        #expect(rt.element(byKey: "vr-r45-txt")?.text == "r45:2")
        jump(rt, to: 0)
        #expect(!far.isMounted)
        jump(rt, to: 1760)
        #expect(far.isMounted)
        let current = rt.elements().filter { !$0.exiting && $0.key == "vr-r45-txt" }
        #expect(current.count == 1)
        #expect(current.first?.text == "r45:2")
    }

    @Test func isolatedStatusSplicesKeepTheVerticalCamera() {
        let status = RetainedRegion()
        let rt = Runtime(state: Model(), viewport: Vec2(300, 240), pixelScale: 1) { state, _ in
            state.views += 1
            let header: El<Model> = status.view("status") { model, _ in
                text("tick=\(model.tick)").key("tick").size(300, 32)
            }
            let rows: El<Model> = col().key("rows").w(300).growth().virtualRows(
                90, 40, key: { _, i in "msg-\(i)" }
            ) { _, i in el().size(300, 40).child(text("Line \(i)")) }
            return col().sizeFull().child(header.size(300, 32))
                .child(col().key("vp").size(300, 208).scrollY().child(rows))
        }
        _ = rt.frame(at: 0)
        jump(rt, to: 600)
        settle(rt)
        let baseline = rt.scrollOffset(forKey: "vp").y
        #expect(baseline > 0)
        let views = rt.state.views
        let splices = rt.retainedStats().splices
        for i in 1...8 {
            rt.updateRetained { state, tx in state.tick = i; tx.instant(); status.invalidate() }
            _ = rt.frame(at: rt.currentTime + 1 / 60)
            #expect(abs(rt.scrollOffset(forKey: "vp").y - baseline) <= 0.01)
            #expect(rt.element(byKey: "tick")?.text == "tick=\(i)")
        }
        #expect(rt.state.views == views)
        #expect(rt.retainedStats().splices == splices + 8)
    }

    @Test func replacingTrailingChildRecomputesRetainedMarkers() {
        let badge = RetainedRegion(), other = RetainedRegion()
        let host: El<Model> = text("hello")
        let retained = host.trailingOnLastLine(4, Self.cached(badge, "badge"))
        #expect(retained.subtreeTraits.contains(.retainedRegion))
        let plain = retained.trailingOnLastLine(4, text("plain"))
        #expect(!plain.subtreeTraits.contains(.retainedRegion))
        let mixed = host.child(Self.cached(other, "other")).trailingOnLastLine(4, Self.cached(badge, "badge"))
        #expect(mixed.trailingOnLastLine(4, text("plain")).subtreeTraits.contains(.retainedRegion))
    }
}
