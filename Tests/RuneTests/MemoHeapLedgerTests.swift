import Testing
@testable import Rune

@Suite struct MemoHeapLedgerTests {
    @Test func sharedPressAndErasedHandlersAreCountedOncePerSeal() throws {
        var invocations = 0
        let shared = TxHandler.any { _ in invocations += 1 }
        let first: El<Int> = el().onPress(shared)
        let second: El<Int> = el().onPress(shared)
        let third: El<Int> = el().onPress { $0 += 1 }
        let box1 = try #require(first._cold?.handlersBox)
        let box2 = try #require(second._cold?.handlersBox)
        let box3 = try #require(third._cold?.handlersBox)
        var census = HandlerHeap()
        census.include(box1)
        let one = census.bytes
        census.include(box1)
        #expect(one > 0 && census.bytes == one)
        census.include(box2)
        #expect(census.bytes > one && census.bytes < 2 * one)
        let two = census.bytes
        census.include(box3)
        #expect(census.bytes == two + one)
        #expect(invocations == 0)
    }

    @Test func tableSpareAndHandlerLeasesFollowReplacementRevivalAndClear() {
        let cache = MemoCache()
        let shared = TxHandler.any { _ in }
        func visit(_ version: Int) -> Bool {
            cache.getOrBuild(id: "item", deps: version) { () -> El<Int> in
                version == 0 ? col().child(el().onPress(shared)) : col().child(el())
            }.hit
        }
        #expect(!visit(0))
        let attributed = cache.liveClosureBytes
        let total = cache.liveBytes
        #expect(attributed > 0 && cache.tableBytes > 0 && cache.coldClosureBytes == 0)
        #expect(total > attributed)
        cache.keepSince(cache.advancePass(), now: 2, byteLimit: total)
        #expect(cache.coldCount == 1 && cache.coldBytes == total)
        #expect(cache.liveClosureBytes == 0 && cache.coldClosureBytes == attributed)
        #expect(visit(0))
        #expect(cache.liveClosureBytes == attributed && cache.coldClosureBytes == 0)
        #expect(cache.liveBytes == total)
        // Removing only the closure allowance must evict the entry.
        cache.keepSince(cache.advancePass(), now: 3, byteLimit: total - attributed)
        #expect(cache.len == 0 && cache.coldBytes == 0 && cache.coldClosureBytes == 0)
        #expect(!visit(0))
        cache.keepSince(cache.advancePass())
        #expect(!visit(1))
        #expect(cache.liveClosureBytes == 0 && cache.coldClosureBytes == 0)
        cache.clear()
        #expect(cache.tableBytes == 0 && cache.liveBytes == 0 && cache.coldBytes == 0)
    }

    @Test func sharedHandlersOnTheRootAndItsChildrenAreDeduplicatedTogether() {
        func total(shared: Bool) -> Int {
            let cache = MemoCache()
            let root = TxHandler.any { _ in }
            let child = shared ? root : TxHandler.any { _ in }
            _ = cache.getOrBuild(id: "root", deps: 0) { () -> El<Void> in
                col().onPress(root).child(el().onPress(child))
            }
            return cache.liveClosureBytes
        }
        let shared = total(shared: true)
        #expect(shared > 0 && shared < total(shared: false))
    }

    @Test func coldCallbacksAndTypedPayloadHandlersKeepIndependentCharges() {
        var calls = 0
        let shared = PayloadDropHandler.any { _, _, _ in calls += 1 }
        let single: El<Int> = el().onPayloadDropHandler(shared)
        let multi: El<Int> = el()
            .onPayloadDropAs(String.self) { _, _, _, _ in calls += 1 }
            .onPayloadDropAs(Int.self) { _, _, _, _ in calls += 1 }
        let collapsed = multi.onPayloadDropHandler(shared)
        let a = MemoFootprint.root(single)
        let b = MemoFootprint.root(multi)
        let c = MemoFootprint.root(collapsed)
        #expect(a.handlerBytes > 0 && b.handlerBytes == 2 * a.handlerBytes)
        #expect(c.handlerBytes == a.handlerBytes && c.own > a.own && b.own > a.own)
        let cold = single.selectionCopy { _ in calls += 1; return nil }
            .onWindowFocus { _, _, _ in calls += 1 }
            .onGrowthSettled { _ in calls += 1 }
        #expect(MemoFootprint.root(cold).handlerBytes > a.handlerBytes)
        let cache = MemoCache()
        _ = cache.getOrBuild(id: "drop", deps: 0) { () -> El<Int> in
            single.child(collapsed)
        }
        #expect(cache.liveClosureBytes == a.handlerBytes)
        #expect(calls == 0)
    }

    @Test func menuBuildersAndActionsAreSharedButFieldHandlersStayDistinct() {
        var calls = 0
        let build = SystemContextMenuBuildHandler { (_: Int) in calls += 1; return PopupMenu() }
        let pick = SystemContextMenuActionHandler { (_: inout Int, _: String, _: inout Tx) in calls += 1 }
        let menu: El<Int> = el().systemContextMenuHandler(build, onAction: pick)
        let shared = menu.child(el().systemContextMenuHandler(build, onAction: pick))
        let distinct = menu.child(el().systemContextMenu({ _ in calls += 1; return PopupMenu() },
                                                        onAction: { _, _, _ in calls += 1 }))
        let field = menu.fieldMenu({ _, _, value in calls += 1; return value },
                                   onPick: { _, _, _, _ in calls += 1 })
        let one = MemoFootprint.root(menu).handlerBytes
        #expect(one > 0 && MemoFootprint.root(field).handlerBytes > one)
        func total(_ root: El<Int>) -> Int {
            let cache = MemoCache()
            _ = cache.getOrBuild(id: "menu", deps: 0) { root }
            return cache.liveClosureBytes
        }
        #expect(total(shared) < total(distinct))
        #expect(calls == 0)
    }

    @Test func sharedKeymapAndDropCallbacksAreMeasuredWithoutInvokingThem() {
        var calls = 0
        func action() -> ActionHandler {
            .any { _ in calls += 1; return false }
        }
        let one = action()
        let item: El<Int> = el().onActionHandler("next", one)
        let shared = item.onActionHandler("prev", one)
        let distinct = item.onActionHandler("prev", action())
        let drop = shared.onDropText { _, _, _ in calls += 1 }
        let a = MemoFootprint.root(shared).handlerBytes
        #expect(a > 0 && MemoFootprint.root(distinct).handlerBytes > a)
        #expect(MemoFootprint.root(drop).handlerBytes > a)
        #expect(calls == 0)
    }

    @Test(arguments: [false, true])
    func nestedRootChargesSharedStorageOnceAndCountsOverrides(asChild: Bool) {
        func measured(length: Int, innerAction: Bool, outerAction: Bool, replacement: Int? = nil)
            -> (bytes: Int, closures: Int) {
            let cache = MemoCache()
            MemoScope.enter(cache: cache, envHash: 0) {
                let _: El<Void> = memo("outer", deps: 0) {
                    var node: El<Void> = memo("inner", deps: 0) {
                        let leaf: El<Void> = text(String(repeating: "a", count: length))
                        return innerAction ? leaf.onPress { _ in } : leaf
                    }
                    if let replacement { node.plainText = String(repeating: "b", count: replacement) }
                    if outerAction { node = node.onPress { _ in } }
                    return asChild ? col().child(node) : node
                }
            }
            return (cache.liveBytes, cache.liveClosureBytes)
        }
        let baseline = measured(length: 1_024, innerAction: true, outerAction: false)
        let shared = measured(length: 4_096, innerAction: true, outerAction: false)
        let replaced = measured(length: 4_096, innerAction: true, outerAction: false, replacement: 2_048)
        let overridden = measured(length: 4_096, innerAction: true, outerAction: true)
        let outer = measured(length: 4_096, innerAction: false, outerAction: true)
        #expect(shared.bytes - baseline.bytes == 3_072)
        #expect(replaced.bytes - shared.bytes == 2_048)
        #expect(shared.closures > 0 && replaced.closures == shared.closures)
        #expect(outer.closures == shared.closures)
        #expect(overridden.closures == 2 * shared.closures)
        #expect(overridden.bytes - shared.bytes == MemoryLayout<ElementHandlers<Void>>.stride + shared.closures)
    }

    @Test func enclosingMemoDoesNotChargeAnInnerHandlerTwice() {
        func make(_ nested: Bool) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(90, 40)) { _, _ in
                func inner() -> El<Void> {
                    memo("inner", deps: 0) { el().size(30, 30).label("Choose").onPress { _ in } }
                }
                return nested ? memo("outer", deps: 0) { inner() } : inner()
            }
        }
        let direct = make(false), nested = make(true)
        _ = direct.frame(at: 0)
        _ = nested.frame(at: 0)
        #expect(direct.memo.liveClosureBytes > 0)
        #expect(direct.memo.liveClosureBytes == nested.memo.liveClosureBytes)
    }
}
