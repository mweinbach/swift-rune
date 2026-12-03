import Foundation
import Rune

// Live rect & scroll-offset registry for `SortableList` (`rune_kit::sortable::measure`,
// upstream 4f64f825d).
//
// Uses `El.drawnRectInto` and `El.chainScrollOffset` so measured item/header/body rects and
// viewport scroll position stay current on every frame with zero extra view rebuilds.

struct SortableMeasuredItem {
    var id: String
    var label: String
    var rect: Live<SIMD4<Float>>
}

struct SortableMeasuredGroup {
    var id: String?
    var label: String
    var collapsed: Bool
    var headerRect: Live<SIMD4<Float>>?
    var bodyRect: Live<SIMD4<Float>>
    var items: [SortableMeasuredItem]
}

/// Shared live measurement handles for one `SortableList`.
final class SortableMeasure: @unchecked Sendable {
    let viewportRect = Live<SIMD4<Float>>(SIMD4<Float>(repeating: 0))
    private let lock = NSLock()
    private var scrollPos = ScrollPos()
    private var hasViewport = false
    private var groups: [SortableMeasuredGroup] = []

    /// Upper bound on cached list entries across views; once exceeded, stale entries clear and
    /// rebuild cleanly on their next commit.
    static let kept = 64

    private struct RegistryKey: Hashable {
        var runtime: UInt64
        var list: String
    }

    nonisolated(unsafe) private static var registry: [RegistryKey: SortableMeasure] = [:]
    private static let registryLock = NSLock()

    /// Returns the live measurement handle for the sortable list keyed `listKey` in the current
    /// runtime (`measure::for_list`).
    static func forList(_ listKey: String) -> SortableMeasure {
        let id = RegistryKey(runtime: currentRuntimeId() ?? 0, list: listKey)
        registryLock.lock()
        defer { registryLock.unlock() }
        if registry.count >= kept && registry[id] == nil {
            registry.removeAll()
        }
        if let existing = registry[id] {
            return existing
        }
        let created = SortableMeasure()
        registry[id] = created
        return created
    }

    func setScrollPos(_ at: ScrollPos) {
        lock.lock()
        scrollPos = at
        lock.unlock()
    }

    func markHasViewport() {
        lock.lock()
        hasViewport = true
        lock.unlock()
    }

    /// Replaces the tracked group/item handles for the current view build, seeding each new
    /// `Live<SIMD4<Float>>` with the previous rect for that key so already-measured rects stay
    /// valid immediately before the next paint completes.
    func syncGroups(_ next: [SortableMeasuredGroup]) {
        lock.lock()
        defer { lock.unlock() }
        var oldHeaders: [String?: SIMD4<Float>] = [:]
        var oldBodies: [String?: SIMD4<Float>] = [:]
        var oldItems: [String: SIMD4<Float>] = [:]

        for g in groups {
            if let hr = g.headerRect {
                oldHeaders[g.id] = hr.get()
            }
            oldBodies[g.id] = g.bodyRect.get()
            for it in g.items {
                oldItems[it.id] = it.rect.get()
            }
        }

        for g in next {
            if let hr = g.headerRect, let r = oldHeaders[g.id] {
                hr.set(r)
            }
            if let r = oldBodies[g.id] {
                g.bodyRect.set(r)
            }
            for it in g.items {
                if let r = oldItems[it.id] {
                    it.rect.set(r)
                }
            }
        }
        groups = next
    }

    /// Updates the cached vertical scroll offset immediately after an auto-scroll step, before
    /// the next paint's `onScrollOffset` arrives.
    func setScrollY(_ y: Float) {
        lock.lock()
        scrollPos.offset.y = y
        lock.unlock()
    }

    /// Reads a plain-data `SortableLayout` snapshot from the live rect handles.
    func snapshot() -> SortableLayout {
        lock.lock()
        let groupsCopy = groups
        let pos = scrollPos
        let viewportOn = hasViewport
        lock.unlock()

        let layoutGroups = groupsCopy.map { g in
            SortableGroupLayout(
                id: g.id,
                label: g.label,
                headerRect: g.headerRect?.get(),
                bodyRect: g.bodyRect.get(),
                collapsed: g.collapsed,
                items: g.items.map { it in
                    SortableItemLayout(id: it.id, label: it.label, rect: it.rect.get())
                }
            )
        }

        let vr = viewportRect.get()
        let viewport: SIMD4<Float>? = (viewportOn && vr[3] > 0.0) ? vr : nil

        return SortableLayout(
            groups: layoutGroups,
            viewportRect: viewport,
            scrollOffset: pos.offset.y,
            maxScroll: pos.max.y
        )
    }
}

/// Wires an external scroll viewport `scroll` so a `SortableList` with key `listKey` can read
/// its drawn rect and scroll offset for edge auto-scroll (`rune_kit::sortable::watch_scroll_viewport`).
///
/// Pair this with `SortableList.scrollViewportKey(_:)` when the list lives inside an app-owned
/// scroll container instead of using `SortableList.scrollable(_:)`.
public func watchScrollViewport<State>(_ scroll: El<State>, listKey: String) -> El<State> {
    let m = SortableMeasure.forList(listKey)
    return sortableWatchScrollInner(scroll, m)
}

func sortableWatchScrollInner<State>(_ scroll: El<State>, _ m: SortableMeasure) -> El<State> {
    m.markHasViewport()
    return scroll
        .drawnRectInto(m.viewportRect)
        .chainScrollOffset { at in m.setScrollPos(at) }
}
