import Rune
@testable import RuneKit
import Testing

@MainActor
struct ScrollBarKeeperTests {
    private final class Probe: @unchecked Sendable {
        weak var slot: ScrollBarLiveSlot?
        var scope: AnyObject?
    }

    @Test func pathLifetimeIsWindowScopedEvenWithExternalCacheOwners() {
        let store = ScrollBarLiveStore.shared
        let style = KitScrollBarStyle.neutral(dark: true)

        func make(_ probe: Probe) -> Runtime<Int> {
            let runtime = Runtime(state: 0, viewport: Vec2(100, 100)) { _, _ in
                probe.scope = MemoScope.activeCacheObject
                probe.slot = store.slotByPath(runtimeId: currentRuntimeId()!, areaPath: "/@scroll-scroll-area",
                    style: style, legacyAliasKey: "window-test", viewportKey: "scroll", scope: probe.scope)
                return el().size(100, 100)
            }
            _ = runtime.frame(at: 0)
            return runtime
        }

        let first = Probe(), second = Probe()
        var left: Runtime<Int>? = make(first)
        let right = make(second)
        #expect(left != nil && first.slot != nil && second.slot != nil)
        #expect(first.slot !== second.slot)
        #expect(first.scope != nil && second.scope != nil)
        #expect(store.slot(for: "window-test", style: style, scope: first.scope) === first.slot)
        #expect(store.slot(for: "window-test", style: style, scope: second.scope) === second.slot)
        left = nil
        #expect(first.slot == nil)
        withExtendedLifetime(right) { #expect(second.slot != nil) }
    }

    @Test func pressureReclaimsOrphansBeforeClearingMountedBars() {
        let store = ScrollBarLiveStore()
        let style = KitScrollBarStyle.neutral(dark: true)
        func bar(_ path: String) -> ScrollBarLiveSlot {
            store.slotByPath(runtimeId: 0, areaPath: path, style: style, legacyAliasKey: path)
        }
        let kept = bar("visible")
        let orphan = Probe()
        orphan.slot = bar("old")
        #expect(orphan.slot != nil)
        for index in 0..<ScrollBarMetrics.keptLimit { _ = bar("other-\(index)") }
        #expect(orphan.slot == nil)
        #expect(bar("visible") === kept)
    }
}
