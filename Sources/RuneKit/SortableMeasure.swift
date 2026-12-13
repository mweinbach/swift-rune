#if !RuneKitCoreOnly || RuneKitSortable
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
    var allowDropOnto = false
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
    let hostRect = Live<SIMD4<Float>>(.zero)
    let listRect = Live<SIMD4<Float>>(.zero)
    let ghostRect = Live<SIMD4<Float>>(.zero)
    let ghostOffset = Live<Vec2>(.zero)
    private var hostUsesList = false
    private var builtInHost = false
    private var externalHost = false
    private var pointerDragging = false
    private var lastListOrigin: Vec2?
    private var needsResync = false
    private var ghostOptions = SortableGhostOptions()
    private var ghostRaw: Vec2?
    private var lockedX: Float?
    private var fallbackSize = Vec2.zero
    private var lastClampedSize = Vec2.zero
    private var lastBounds: SIMD4<Float>?
    private var pendingGhost: Any?
    private let lock = NSLock()
    private var scrollPos = ScrollPos()
    private var paintedScroll = Vec2.zero
    private var hostIsScrolled = false
    private var hasViewport = false
    private var groups: [SortableMeasuredGroup] = []
    private var cache = SortableLayoutSource(layout: SortableLayout())

    static let kept = 64

    private struct Registry {
        var entries: [KitSourceKey: SortableMeasure] = [:]
        var pruneAt = SortableMeasure.kept

        mutating func pruneUnused() {
            for key in Array(entries.keys) where isKnownUniquelyReferenced(&entries[key]) {
                entries[key] = nil
            }
            pruneAt = max(SortableMeasure.kept, entries.count * 2)
            if entries.capacity > pruneAt * 2 {
                entries = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
            }
        }

        mutating func measure(_ listKey: String) -> SortableMeasure {
            let key = KitSourceKey(listKey)
            if let entry = entries[key] { return entry }
            if entries.count >= pruneAt { pruneUnused() }
            let entry = SortableMeasure()
            entries[key] = entry
            return entry
        }
    }

    static func forList(_ listKey: String) -> SortableMeasure {
        runtimeSlot(Registry.init, rest: { entries, _ in entries.pruneUnused() })
            .withValue { $0.measure(listKey) }
    }

    func setScrollPos(_ at: ScrollPos) {
        lock.lock()
        let previous = paintedScroll
        scrollPos = at
        paintedScroll = at.offset
        var next: Vec2?
        let dx = at.offset.x - previous.x, dy = at.offset.y - previous.y
        if pointerDragging && (abs(dx) > 0.0001 || abs(dy) > 0.0001) {
            needsResync = true
            if hostIsScrolled { next = ghostOffsetLocked(compensation: Vec2(dx, dy)) }
        }
        lock.unlock()
        if let next { ghostOffset.set(next) }
    }

    func markHasViewport() {
        lock.lock()
        hasViewport = true
        lock.unlock()
    }

    func setHostIsScrolled(_ value: Bool) {
        lock.lock()
        hostIsScrolled = value
        lock.unlock()
    }

    func markExternalHost() {
        lock.withLock { externalHost = true }
    }

    func configureHost(inline: Bool, localScroll: Bool, externalScroll: Bool) {
        lock.withLock {
            if inline {
                externalHost = false
                builtInHost = localScroll
                hostUsesList = !localScroll
                hostIsScrolled = !localScroll && externalScroll
            } else {
                if builtInHost && !externalHost { hostRect.storeQuiet(.zero) }
                builtInHost = false
                hostUsesList = false
                hostIsScrolled = false
            }
        }
    }

    func configureGhost(lockX: Bool?, clamp: Bool?, preserveDefaults: Bool = false) {
        lock.withLock {
            if !preserveDefaults { ghostOptions = .init() }
            if let lockX { ghostOptions.lockX = lockX }
            if let clamp { ghostOptions.clampToViewport = clamp }
        }
    }

    func setPending<State>(_ ghost: SortablePendingGhost<State>?) {
        lock.withLock { pendingGhost = ghost }
    }

    func pending<State>(_ id: String) -> SortablePendingGhost<State>? {
        lock.withLock {
            guard let p = pendingGhost as? SortablePendingGhost<State>, KitSourceKey.equalBytes(p.id, id)
            else { return nil }
            return p
        }
    }

    func setPointerDragging(_ active: Bool) {
        lock.withLock {
            pointerDragging = active
            if !active {
                needsResync = false
                lastListOrigin = nil
                ghostRaw = nil
                lockedX = nil
                fallbackSize = .zero
                lastClampedSize = .zero
                lastBounds = nil
                pendingGhost = nil
                ghostRect.storeQuiet(.zero)
            }
        }
    }

    var isPointerDragging: Bool { lock.withLock { pointerDragging } }
    var scrollResyncPending: Bool { lock.withLock { needsResync } }

    /// A pending scroll can first be observed by the list or by a newly mounted row.
    func takeScrollResync(_ drawn: [Float]? = nil) -> Bool {
        lock.withLock {
            guard pointerDragging else { return false }
            if let drawn, drawn.count >= 2 {
                if let prev = lastListOrigin, abs(prev.x - drawn[0]) > 0.001 || abs(prev.y - drawn[1]) > 0.001 {
                    needsResync = true
                }
                lastListOrigin = Vec2(drawn[0], drawn[1])
            }
            defer { needsResync = false }
            return needsResync
        }
    }

    func markScrollResync() {
        lock.withLock { if pointerDragging { needsResync = true } }
    }

    private func clampBoundsLocked() -> SIMD4<Float>? {
        let viewport = viewportRect.get()
        if hasViewport && sortableUsableRect(viewport) { return viewport }
        let list = listRect.get()
        return sortableUsableRect(list) ? list : nil
    }

    private func sizeLocked() -> Vec2 {
        let r = ghostRect.get()
        return sortableUsableRect(r) ? Vec2(r.z, r.w) : fallbackSize
    }

    private func ghostOffsetLocked(compensation: Vec2? = nil) -> Vec2? {
        guard let ghostRaw else { return nil }
        lastBounds = ghostOptions.clampToViewport ? clampBoundsLocked() : nil
        lastClampedSize = ghostOptions.clampToViewport ? sizeLocked() : .zero
        let point = clampGhostWindowPosition(
            ghostRaw, lockedX: lockedX, bounds: lastBounds, size: lastClampedSize, options: ghostOptions)
        let host = hostUsesList ? listRect.get() : hostRect.get()
        let x = compensation?.x ?? (hostIsScrolled ? scrollPos.offset.x - paintedScroll.x : 0)
        let y = compensation?.y ?? (hostIsScrolled ? scrollPos.offset.y - paintedScroll.y : 0)
        return Vec2(point.x - host.x + x, point.y - host.y + y)
    }

    func updateGhostOffset(_ point: Vec2?, lockedX: Float? = nil, fallback: Vec2? = nil) {
        let next = lock.withLock { () -> Vec2? in
            if let fallback { fallbackSize = fallback }
            guard let point, point.x.isFinite, point.y.isFinite else {
                ghostRaw = nil
                self.lockedX = nil
                return nil
            }
            ghostRaw = point
            self.lockedX = lockedX
            return ghostOffsetLocked()
        }
        if let next { ghostOffset.set(next) }
    }

    /// A custom preview may be measured for the first time after the pointer
    /// stops moving. Re-clamp it when its size or viewport bounds change.
    func refreshClampedGhost() {
        let next = lock.withLock { () -> Vec2? in
            guard ghostOptions.clampToViewport, ghostRaw != nil else { return nil }
            let size = sizeLocked()
            let resized = abs(size.x - lastClampedSize.x) > 0.5 || abs(size.y - lastClampedSize.y) > 0.5
            let bounds = clampBoundsLocked()
            let moved: Bool
            if let bounds, let lastBounds {
                moved = (0..<4).contains { abs(bounds[$0] - lastBounds[$0]) > 0.001 }
            } else { moved = bounds != lastBounds }
            return resized || moved ? ghostOffsetLocked() : nil
        }
        if let next { ghostOffset.set(next) }
    }

    func syncGroups(_ next: [SortableMeasuredGroup]) {
        lock.lock()
        defer { lock.unlock() }
        refreshRects()
        var oldItems: [String: SIMD4<Float>]?
        for (index, group) in next.enumerated() {
            let oldGroups = cache.layout.groups
            let positional = oldGroups.indices.contains(index) && oldGroups[index].id == group.id
                ? oldGroups[index] : nil
            if let previous = positional ?? oldGroups.first(where: { $0.id == group.id }) {
                if let rect = previous.headerRect { group.headerRect?.storeQuiet(rect) }
                if let rect = previous.bodyRect { group.bodyRect.storeQuiet(rect) }
            }
            for (i, item) in group.items.enumerated() {
                if let positional, positional.items.indices.contains(i), positional.items[i].id == item.id {
                    item.rect.storeQuiet(positional.items[i].rect)
                } else {
                    if oldItems == nil {
                        oldItems = [:]
                        for row in oldGroups {
                            for old in row.items { oldItems?[old.id] = old.rect }
                        }
                    }
                    if let previous = oldItems?[item.id] { item.rect.storeQuiet(previous) }
                }
            }
        }
        groups = next
        cache.dropOnto = next.map { $0.items.map(\.allowDropOnto) }
        cache.layout.groups = next.map { group in
            SortableGroupLayout(
                id: group.id, label: group.label,
                headerRect: group.headerRect?.get(), bodyRect: group.bodyRect.get(),
                collapsed: group.collapsed, items: group.items.map {
                    SortableItemLayout(id: $0.id, label: $0.label, rect: $0.rect.get())
                }
            )
        }
    }

    /// Keep labels and IDs shared across pointer ticks. Refresh only measured geometry.
    private func refreshRects() {
        for (i, group) in groups.enumerated() {
            cache.layout.groups[i].headerRect = group.headerRect?.get()
            cache.layout.groups[i].bodyRect = group.bodyRect.get()
            for (j, item) in group.items.enumerated() {
                cache.layout.groups[i].items[j].rect = item.rect.get()
            }
        }
    }

    func setScrollY(_ y: Float) {
        lock.lock()
        scrollPos.offset.y = y
        lock.unlock()
    }

    func setScrollX(_ x: Float) {
        lock.lock()
        scrollPos.offset.x = x
        lock.unlock()
    }

    func scrollXBounds() -> (offset: Float, maximum: Float) {
        lock.lock()
        defer { lock.unlock() }
        return (scrollPos.offset.x, scrollPos.max.x)
    }

    private func viewport() -> SIMD4<Float>? {
        let rect = viewportRect.get()
        return hasViewport && rect.w > 0 ? rect : nil
    }

    func viewportSnapshot() -> (rect: SIMD4<Float>?, offset: Float, maximum: Float) {
        lock.lock()
        defer { lock.unlock() }
        return (viewport(), scrollPos.offset.y, scrollPos.max.y)
    }

    func dragSnapshot() -> SortableLayoutSource {
        lock.lock()
        defer { lock.unlock() }
        refreshRects()
        cache.layout.viewportRect = viewport()
        cache.layout.scrollOffset = scrollPos.offset.y
        cache.layout.maxScroll = scrollPos.max.y
        return cache
    }

    func snapshot() -> SortableLayout { dragSnapshot().layout }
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
        .chainOnDrawnLayoutTx { _, _, tx in
            m.refreshClampedGhost()
            tx.liveOnly()
        }
}
#endif
