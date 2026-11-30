import Foundation
import Rune
import RuneMotion

// MARK: - SplitPane & SplitAxis (`rune_kit::shell::split_pane`, #2834 / #2925)

private let splitDefaultDividerWidth: Float = 1.0
private let splitDefaultHandleSize: Float = 6.0
private let splitDefaultFineStep: Float = 0.02
private let splitDefaultCoarseStep: Float = 0.10
private let splitDefaultLabel: String = "Resize panes"
private let splitKeptSplits: Int = 256

extension SplitAxis {
    internal var cursor: Cursor {
        switch self {
        case .horizontal: return .resizeEw
        case .vertical: return .resizeNs
        }
    }

    /// WAI-ARIA `aria-orientation` of the separator bar itself: a vertical bar divides side-by-side
    /// panes, and a horizontal bar divides top-and-bottom panes.
    internal var ariaOrientation: Orientation {
        switch self {
        case .horizontal: return .vertical
        case .vertical: return .horizontal
        }
    }

    internal func span(_ size: [Float]) -> Float {
        guard size.count >= 2 else { return 0.0 }
        switch self {
        case .horizontal: return size[0]
        case .vertical: return size[1]
        }
    }

    internal func travel(_ drag: Drag) -> Float {
        switch self {
        case .horizontal:
            return drag.direction == .rtl ? -drag.delta.x : drag.delta.x
        case .vertical:
            return drag.delta.y
        }
    }
}

/// Inclusive ratio bounds `(min, max)` in `0.0...1.0` that keep both panes at or above their
/// minimum point sizes within `available` points of pane space. When `minFirst + minSecond`
/// meets or exceeds `available`, both bounds collapse to the proportional split so clamping never fails.
internal func splitRatioBounds(available: Float, minFirst: Float, minSecond: Float) -> (Float, Float) {
    guard available.isFinite, available > 0.0 else { return (0.0, 1.0) }
    let minF: Float = minFirst.isFinite ? max(minFirst, 0.0) : 0.0
    let minS: Float = minSecond.isFinite ? max(minSecond, 0.0) : 0.0
    let sum = minF + minS
    if sum >= available {
        let mid: Float = sum > 0.0 ? (minF / sum).clamped(to: 0.0...1.0) : 0.5
        return (mid, mid)
    }
    let lo = (minF / available).clamped(to: 0.0...1.0)
    let hi = (1.0 - minS / available).clamped(to: lo...1.0)
    return (lo, hi)
}

/// Clamps `ratio` into the valid bounds for `available` points with `minFirst` and `minSecond`.
internal func splitClampRatio(_ ratio: Float, available: Float, minFirst: Float, minSecond: Float) -> Float {
    let r: Float = ratio.isFinite ? ratio.clamped(to: 0.0...1.0) : 0.5
    let (lo, hi) = splitRatioBounds(available: available, minFirst: minFirst, minSecond: minSecond)
    return r.clamped(to: lo...hi)
}

internal struct SplitDragStart: Sendable, Equatable {
    var ratio: Float
    var available: Float
}

/// Per-instance drag tracking kept across rebuilds by `(runtimeId, containerPath)` so
/// arbitrarily many nested `SplitPane`s recover lost releases with no app-side grip state.
internal final class SplitDrag: @unchecked Sendable {
    var grip: Grip<SplitDragStart> = .idle
    var span: Float = 0.0
    var axis: SplitAxis
    var lastEmitted: Float = 0.5

    init(axis: SplitAxis) {
        self.axis = axis
    }

    var isDragging: Bool {
        grip.isHeld
    }

    func press(_ start: SplitDragStart, at point: Vec2) {
        grip.press(start, at: point)
        lastEmitted = start.ratio
    }

    func moved(to point: Vec2) -> SplitDragStart? {
        grip.moved(to: point)
    }

    @discardableResult
    func release() -> SplitDragStart? {
        grip.release()
    }

    func pointer(at point: Vec2) -> Bool {
        grip.pointerMoved(to: point) != nil
    }
}

private struct SplitDragKey: Hashable {
    let runtimeId: UInt64
    let path: String
}

private final class SplitDragStore {
    var splits: [SplitDragKey: SplitDrag] = [:]
}

private func splitDragStore() -> SplitDragStore {
    runeExecutionLocal(forKey: "RuneKit.SplitPaneDragStore") { SplitDragStore() }
}

internal func splitPaneKept(runtimeId: UInt64, path: String, axis: SplitAxis) -> SplitDrag {
    let key = SplitDragKey(runtimeId: runtimeId, path: path)
    let store = splitDragStore()
    if store.splits.count >= splitKeptSplits && store.splits[key] == nil {
        store.splits = store.splits.filter { $0.value.isDragging }
    }
    if let existing = store.splits[key] {
        existing.axis = axis
        return existing
    }
    let created = SplitDrag(axis: axis)
    store.splits[key] = created
    return created
}

internal func splitPaneActiveDrag(runtimeId: UInt64) -> (path: String, axis: SplitAxis)? {
    let store = splitDragStore()
    for (k, drag) in store.splits where k.runtimeId == runtimeId && drag.isDragging {
        return (k.path, drag.axis)
    }
    return nil
}

internal func splitPanePointerAll(runtimeId: UInt64, at point: Vec2) -> Bool {
    let store = splitDragStore()
    var held: [SplitDrag] = []
    for (k, drag) in store.splits where k.runtimeId == runtimeId && drag.isDragging {
        held.append(drag)
    }
    var released = false
    for drag in held {
        if drag.pointer(at: point) {
            released = true
        }
    }
    return released
}

internal func splitPanePathContains(ancestor: String, target: String) -> Bool {
    if target == ancestor { return true }
    guard target.hasPrefix(ancestor) else { return false }
    return target.dropFirst(ancestor.count).first == "/"
}

/// Releases any active nested split drag beneath `containerKey`'s first or second slot if that
/// nested split was unmounted from the rebuilt subtree (handles unmount mid-drag cleanly even
/// before a pointer event arrives).
private func releaseUnmountedDescendantDrags<State>(
    runtimeId: UInt64,
    containerKey: String,
    first: El<State>,
    second: El<State>
) {
    let store = splitDragStore()
    guard store.splits.contains(where: { $0.key.runtimeId == runtimeId && $0.value.isDragging }) else {
        return
    }
    let firstMarkers = [
        "/@\(containerKey)/@split-panes/@split-first/",
        "/\(containerKey)/split-panes/split-first/",
    ]
    let secondMarkers = [
        "/@\(containerKey)/@split-panes/@split-second/",
        "/\(containerKey)/split-panes/split-second/",
    ]

    func containsKeyPath(_ node: El<State>, segments: ArraySlice<Substring>) -> Bool {
        guard let rawTarget = segments.first else { return true }
        let target = rawTarget.hasPrefix("@") ? String(rawTarget.dropFirst()) : String(rawTarget)
        if node.keyId == target {
            let rest = segments.dropFirst()
            if rest.isEmpty { return true }
            return node.children.contains { containsKeyPath($0, segments: rest) }
        }
        return node.children.contains { containsKeyPath($0, segments: segments) }
    }

    for (key, drag) in store.splits where key.runtimeId == runtimeId && drag.isDragging {
        if let r = firstMarkers.lazy.compactMap({ key.path.range(of: $0) }).first {
            let suffix = key.path[r.upperBound...]
            let segs = suffix.split(separator: "/")
            if !segs.isEmpty && !containsKeyPath(first, segments: segs[...]) {
                drag.release()
            }
        } else if let r = secondMarkers.lazy.compactMap({ key.path.range(of: $0) }).first {
            let suffix = key.path[r.upperBound...]
            let segs = suffix.split(separator: "/")
            if !segs.isEmpty && !containsKeyPath(second, segments: segs[...]) {
                drag.release()
            }
        }
    }
}

private final class SplitCell<T> {
    var value: T
    init(_ value: T) {
        self.value = value
    }
}

private struct SplitHandleCfg {
    var axis: SplitAxis
    var ratio: Float
    var minFirst: Float
    var minSecond: Float
    var dividerWidth: Float
    var fine: Float
    var coarse: Float
    var tabStop: Bool

    func available(drag: SplitDrag?, measured: Float?) -> Float {
        let dragSpan = drag.map(\.span).flatMap { $0 > 0.0 ? $0 : nil }
        let span = dragSpan ?? measured ?? 0.0
        return max(span - dividerWidth, 0.0)
    }
}

/// A nestable two-pane flex split with a draggable divider handle (`rune_kit::SplitPane`).
///
/// The app owns the split tree and each split's `ratio` in `0.0...1.0`. Nest `SplitPane`s
/// arbitrarily deep (for example `A | (B / C)`) with a unique `key(_:)` on each split.
///
/// While a divider is dragged, every other pane in the split tree is shielded from pointer move
/// and hover events so drags passing over interactive surfaces never leak into them, and lost
/// releases recover automatically on blur, cancel, unmount, or subsequent pointer motion.
public struct SplitPane<State> {
    private var axis: SplitAxis
    private var ratio: Float
    private var first: El<State>
    private var second: El<State>
    private var keyValue: String?
    private var handleKeyValue: String?
    private var minFirstValue: Float = 0.0
    private var minSecondValue: Float = 0.0
    private var dividerWidthValue: Float = splitDefaultDividerWidth
    private var handleSizeValue: Float = splitDefaultHandleSize
    private var dividerColorValue: Color?
    private var activeColorValue: Color?
    private var labelValue: String?
    private var tabStopValue: Bool = false
    private var stepValue: (Float, Float) = (splitDefaultFineStep, splitDefaultCoarseStep)
    private var onChangeHandler: ((inout State, Float, inout Tx) -> Void)?
    private var onDoublePressHandler: ((inout State, inout Tx) -> Void)?

    /// Creates a two-pane split along `axis` with `first` taking `ratio` (`0.0...1.0`) of the
    /// available space and `second` taking `1.0 - ratio`.
    public init(_ axis: SplitAxis, _ ratio: Float, _ first: El<State>, _ second: El<State>) {
        self.axis = axis
        self.ratio = ratio.isFinite ? ratio.clamped(to: 0.0...1.0) : 0.5
        self.first = first
        self.second = second
    }

    /// Labelled initializer for a two-pane split along `axis`.
    public init(axis: SplitAxis, ratio: Float, first: El<State>, second: El<State>) {
        self.init(axis, ratio, first, second)
    }

    /// Shorthand for `SplitPane(.horizontal, ratio, first, second)`.
    public static func horizontal(_ ratio: Float, _ first: El<State>, _ second: El<State>) -> SplitPane<State> {
        SplitPane(.horizontal, ratio, first, second)
    }

    /// Shorthand for `SplitPane(.vertical, ratio, first, second)`.
    public static func vertical(_ ratio: Float, _ first: El<State>, _ second: El<State>) -> SplitPane<State> {
        SplitPane(.vertical, ratio, first, second)
    }

    /// Sets the split container's key (default `"split-pane"`) and derives the handle's key as
    /// `"\(key)-handle"` unless `handleKey(_:)` is set. Give each nested `SplitPane` its own key.
    public func key(_ key: String) -> Self {
        var copy = self
        copy.keyValue = key
        return copy
    }

    /// Sets an explicit key for the draggable divider handle element.
    public func handleKey(_ key: String) -> Self {
        var copy = self
        copy.handleKeyValue = key
        return copy
    }

    /// Minimum size in points for the first pane (clamped against the measured container size). Default `0.0`.
    public func minFirst(_ points: Float) -> Self {
        var copy = self
        copy.minFirstValue = points.isFinite ? max(points, 0.0) : 0.0
        return copy
    }

    /// Minimum size in points for the second pane (clamped against the measured container size). Default `0.0`.
    public func minSecond(_ points: Float) -> Self {
        var copy = self
        copy.minSecondValue = points.isFinite ? max(points, 0.0) : 0.0
        return copy
    }

    /// Sets minimum sizes in points for both `first` and `second` panes.
    public func minSizes(_ first: Float, _ second: Float) -> Self {
        minFirst(first).minSecond(second)
    }

    /// Thickness in points of the visible divider line between the panes (default `1.0`).
    public func dividerWidth(_ points: Float) -> Self {
        var copy = self
        copy.dividerWidthValue = points.isFinite ? max(points, 0.0) : splitDefaultDividerWidth
        return copy
    }

    /// Hit-target width (horizontal) or height (vertical) of the grab handle in points (default `6.0`).
    public func handleSize(_ points: Float) -> Self {
        var copy = self
        copy.handleSizeValue = (points.isFinite && points > 0.0) ? points : splitDefaultHandleSize
        return copy
    }

    /// Color of the divider line at rest (default `kit.c.borderMuted`).
    public func dividerColor(_ color: Color) -> Self {
        var copy = self
        copy.dividerColorValue = color
        return copy
    }

    /// Color of the divider line while dragged (default `kit.c.borderFocus`).
    public func activeColor(_ color: Color) -> Self {
        var copy = self
        copy.activeColorValue = color
        return copy
    }

    /// Accessible name for the `separator` handle (default `"Resize panes"`). Blank strings keep the default.
    public func label(_ label: String) -> Self {
        var copy = self
        copy.labelValue = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : label
        return copy
    }

    /// Makes the divider handle a keyboard Tab stop with a visible focus ring (default `false`,
    /// matching `SplitView`). While focused, axis arrows step by `fine` (Shift for `coarse`),
    /// `Home`/`End` jump to the clamped bounds, and `Enter`/`Space` invoke `onDoublePress`.
    public func tabStop(_ on: Bool = true) -> Self {
        var copy = self
        copy.tabStopValue = on
        return copy
    }

    /// Ratio increments for plain (`fine`) and Shift-modified (`coarse`) arrow keys, and the step
    /// reported for assistive technology (`fine`). Default `(0.02, 0.10)`.
    public func step(_ fine: Float, _ coarse: Float) -> Self {
        var copy = self
        let resolvedFine: Float = (fine.isFinite && fine > 0.0) ? fine : splitDefaultFineStep
        let resolvedCoarse: Float = (coarse.isFinite && coarse > 0.0) ? coarse : resolvedFine
        copy.stepValue = (resolvedFine, resolvedCoarse)
        return copy
    }

    /// Called with the new clamped ratio (`0.0...1.0`) on drag, keyboard step, assistive range
    /// adjustment, or cancelled-drag restore.
    public func onChange(_ f: @escaping (inout State, Float) -> Void) -> Self {
        onChangeTx { s, ratio, _ in f(&s, ratio) }
    }

    /// `onChange` with access to the commit transaction `Tx`.
    public func onChangeTx(_ f: @escaping (inout State, Float, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onChangeHandler = f
        return copy
    }

    /// Called when the user double-clicks the divider handle, or presses `Enter`/`Space` while
    /// focused (`tabStop(true)`). Never forces a hardcoded `0.5` reset.
    public func onDoublePress(_ f: @escaping (inout State) -> Void) -> Self {
        onDoublePressTx { s, _ in f(&s) }
    }

    /// `onDoublePress` with access to the commit transaction `Tx`.
    public func onDoublePressTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onDoublePressHandler = f
        return copy
    }

    /// Builds the split layout element using semantic tokens from `k`.
    public func build(_ k: Kit) -> El<State> {
        let axis = self.axis
        let hasExplicitKey = keyValue != nil
        let containerKey = keyValue ?? "split-pane"
        let resolvedHandleKey = handleKeyValue ?? (hasExplicitKey ? "\(containerKey)-handle" : "split-handle")

        if let rtId = currentRuntimeId() {
            releaseUnmountedDescendantDrags(
                runtimeId: rtId,
                containerKey: containerKey,
                first: first,
                second: second
            )
        }

        let measured: Float? = hasExplicitKey ? Rune.layoutSize(containerKey).map { axis.span($0) } : nil
        let available: Float = measured.map { max($0 - dividerWidthValue, 0.0) } ?? 0.0
        let (minR, maxR) = splitRatioBounds(available: available, minFirst: minFirstValue, minSecond: minSecondValue)
        let clamped = splitClampRatio(ratio, available: available, minFirst: minFirstValue, minSecond: minSecondValue)
        let resolvedDividerColor = dividerColorValue ?? k.c.borderMuted
        let resolvedActiveColor = activeColorValue ?? k.c.borderFocus
        let resolvedLabel = labelValue ?? splitDefaultLabel
        let cfg = SplitHandleCfg(
            axis: axis,
            ratio: clamped,
            minFirst: minFirstValue,
            minSecond: minSecondValue,
            dividerWidth: dividerWidthValue,
            fine: stepValue.0,
            coarse: stepValue.1,
            tabStop: tabStopValue
        )
        let dragCell = SplitCell<SplitDrag?>(nil)

        func makeSlot(key slotKey: String, weight: Float, content: El<State>) -> El<State> {
            var s: El<State> = el()
                .key(slotKey)
                .grow(weight)
                .minW(0.0)
                .minH(0.0)
                .child(content.wFull().hFull().minW(0.0).minH(0.0))
            s = axis == .horizontal ? s.hFull() : s.wFull()
            return s.bindPath { slotPath, patch in
                let rtId = currentRuntimeId() ?? 0
                if let (activePath, activeAxis) = splitPaneActiveDrag(runtimeId: rtId),
                   !splitPanePathContains(ancestor: slotPath, target: activePath) {
                    patch.child(
                        el()
                            .key("split-drag-shield")
                            .pin(top: 0.0, right: 0.0, bottom: 0.0, left: 0.0)
                            .hit()
                            .cursor(activeAxis.cursor)
                            .bg(.transparent)
                            .a11yHidden()
                            .transition(.none)
                    )
                }
            }
        }

        var divider: El<State> = el()
            .key("split-divider")
            .bg(resolvedDividerColor)
            .a11yHidden()
            .bindPath { divPath, patch in
                let rtId = currentRuntimeId() ?? 0
                if let (activePath, _) = splitPaneActiveDrag(runtimeId: rtId),
                   divPath == "\(activePath)/@split-panes/@split-divider"
                       || divPath == "\(activePath)/split-panes/split-divider" {
                    patch.child(
                        el()
                            .key("split-divider-active")
                            .pin(top: 0.0, right: 0.0, bottom: 0.0, left: 0.0)
                            .bg(resolvedActiveColor)
                            .a11yHidden()
                            .transition(.none)
                    )
                }
            }
        switch axis {
        case .horizontal:
            divider = divider.w(dividerWidthValue).minW(dividerWidthValue).hFull()
        case .vertical:
            divider = divider.wFull().h(dividerWidthValue).minH(dividerWidthValue)
        }

        let panesBase: El<State> = axis == .horizontal ? row() : col()
        let panes = panesBase
            .key("split-panes")
            .wFull()
            .hFull()
            .minW(0.0)
            .minH(0.0)
            .child(makeSlot(key: "split-first", weight: clamped, content: first))
            .child(divider)
            .child(makeSlot(key: "split-second", weight: 1.0 - clamped, content: second))

        let pad = max((handleSizeValue - dividerWidthValue) * 0.5, 0.0)
        var handle: El<State> = el()
            .key(resolvedHandleKey)
            .role(.separator)
            .orientation(axis.ariaOrientation)
            .label(resolvedLabel)
            .rangeValue(Double(clamped), min: Double(minR), max: Double(maxR))
            .rangeStep(Double(stepValue.0))
            .cursor(axis.cursor)
            .bg(.transparent)
            .transition(.none)
        switch axis {
        case .horizontal:
            handle = handle.pin(top: 0.0, right: -pad, bottom: 0.0, left: -pad)
        case .vertical:
            handle = handle.pin(top: -pad, right: 0.0, bottom: -pad, left: 0.0)
        }

        if let onChange = onChangeHandler {
            let live = SplitCell<Float>(cfg.ratio)
            handle = handle
                .onDrag { s, drag, tx in
                    guard let d = dragCell.value else {
                        tx.liveOnly()
                        return
                    }
                    switch drag.phase {
                    case .down:
                        let avail = cfg.available(drag: d, measured: measured)
                        let startRatio = splitClampRatio(live.value, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                        live.value = startRatio
                        d.press(SplitDragStart(ratio: startRatio, available: avail), at: drag.window)
                    case .move:
                        guard let start = d.moved(to: drag.window), start.available > 0.0 else {
                            tx.liveOnly()
                            return
                        }
                        let raw = start.ratio + cfg.axis.travel(drag) / start.available
                        let next = splitClampRatio(raw, available: start.available, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                        if abs(next - d.lastEmitted) > Float.ulpOfOne {
                            d.lastEmitted = next
                            live.value = next
                            tx.instant()
                            onChange(&s, next, &tx)
                        } else {
                            tx.liveOnly()
                        }
                    case .up:
                        guard let start = d.release() else {
                            tx.liveOnly()
                            return
                        }
                        if drag.isCancelled && abs(start.ratio - d.lastEmitted) > Float.ulpOfOne {
                            d.lastEmitted = start.ratio
                            live.value = start.ratio
                            tx.instant()
                            onChange(&s, start.ratio, &tx)
                        }
                    }
                }
                .onStep { s, steps, tx in
                    let avail = cfg.available(drag: dragCell.value, measured: measured)
                    let before = live.value
                    let next = splitClampRatio(before + Float(steps) * cfg.fine, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    if abs(next - before) > Float.ulpOfOne {
                        live.value = next
                        onChange(&s, next, &tx)
                    } else {
                        tx.liveOnly()
                    }
                }
                .onStepLimit { s, toMax, tx in
                    let avail = cfg.available(drag: dragCell.value, measured: measured)
                    let before = live.value
                    let next = splitClampRatio(toMax ? 1.0 : 0.0, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    if abs(next - before) > Float.ulpOfOne {
                        live.value = next
                        onChange(&s, next, &tx)
                    } else {
                        tx.liveOnly()
                    }
                }
                .onSetValue { s, value, tx in
                    guard value.isFinite else {
                        tx.liveOnly()
                        return
                    }
                    let avail = cfg.available(drag: dragCell.value, measured: measured)
                    let before = live.value
                    let next = splitClampRatio(Float(value), available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    if abs(next - before) > Float.ulpOfOne {
                        live.value = next
                        onChange(&s, next, &tx)
                    } else {
                        tx.liveOnly()
                    }
                }

            if cfg.tabStop {
                handle = handle.onKey { s, ev, tx in
                    if ev.mods.cmd || ev.mods.ctrl || ev.mods.alt || ev.mods.logo {
                        return false
                    }
                    let avail = cfg.available(drag: dragCell.value, measured: measured)
                    let before = live.value
                    let next: Float
                    switch (cfg.axis, ev.key) {
                    case (.horizontal, .arrowLeft), (.horizontal, .arrowRight):
                        let amount = ev.mods.shift ? cfg.coarse : cfg.fine
                        let dir: Float = ev.key == .arrowRight ? 1.0 : -1.0
                        let sign: Float = tx.keyDirection() == .rtl ? -1.0 : 1.0
                        next = splitClampRatio(before + dir * sign * amount, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    case (.vertical, .arrowUp), (.vertical, .arrowDown):
                        let amount = ev.mods.shift ? cfg.coarse : cfg.fine
                        let dir: Float = ev.key == .arrowDown ? 1.0 : -1.0
                        next = splitClampRatio(before + dir * amount, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    case (_, .home) where !ev.mods.shift:
                        next = splitClampRatio(0.0, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    case (_, .end) where !ev.mods.shift:
                        next = splitClampRatio(1.0, available: avail, minFirst: cfg.minFirst, minSecond: cfg.minSecond)
                    default:
                        return false
                    }
                    if abs(next - before) > Float.ulpOfOne {
                        live.value = next
                        onChange(&s, next, &tx)
                    } else {
                        tx.liveOnly()
                    }
                    return true
                }
            }
        }

        if tabStopValue {
            handle = handle.focusable(true).focusRing(2.0, offset: -2.0, k.c.borderFocus)
        } else {
            handle = handle.focusable(false)
        }

        var handleAnchor: El<State> = el().key("split-handle-anchor")
        switch axis {
        case .horizontal:
            handleAnchor = handleAnchor.w(dividerWidthValue).minW(dividerWidthValue).hFull()
        case .vertical:
            handleAnchor = handleAnchor.wFull().h(dividerWidthValue).minH(dividerWidthValue)
        }

        if let onDouble = onDoublePressHandler {
            handle = handle.onDoubleClick { s, tx in
                onDouble(&s, &tx)
            }
            if tabStopValue {
                handleAnchor = handleAnchor.onKey { s, ev, tx in
                    if ev.mods.cmd || ev.mods.ctrl || ev.mods.alt || ev.mods.logo || ev.mods.shift {
                        return false
                    }
                    let isActivate: Bool
                    switch ev.key {
                    case .enter, .space:
                        isActivate = true
                    case .text(let t) where t == " ":
                        isActivate = true
                    default:
                        isActivate = false
                    }
                    guard isActivate else { return false }
                    if tx.keyRepeat() {
                        tx.liveOnly()
                    } else {
                        onDouble(&s, &tx)
                    }
                    return true
                }
            }
        }
        handleAnchor = handleAnchor.child(handle)

        func makeSpacer(key spacerKey: String, weight: Float) -> El<State> {
            let s: El<State> = el().key(spacerKey).grow(weight).minW(0.0).minH(0.0).a11yHidden()
            return axis == .horizontal ? s.hFull() : s.wFull()
        }

        let trackBase: El<State> = axis == .horizontal ? row() : col()
        let handleTrack = trackBase
            .key("split-handle-track")
            .pin(top: 0.0, right: 0.0, bottom: 0.0, left: 0.0)
            .child(makeSpacer(key: "split-spacer-first", weight: clamped))
            .child(handleAnchor)
            .child(makeSpacer(key: "split-spacer-second", weight: 1.0 - clamped))

        let rawRatio = self.ratio
        let minFirst = self.minFirstValue
        let minSecond = self.minSecondValue
        let dividerWidth = self.dividerWidthValue

        return el()
            .key(containerKey)
            .wFull()
            .hFull()
            .minW(0.0)
            .minH(0.0)
            .bindPath { path, patch in
                let rtId = currentRuntimeId() ?? 0
                let drag = splitPaneKept(runtimeId: rtId, path: path, axis: axis)
                if let sp = measured {
                    drag.span = sp
                }
                if dragCell.value == nil {
                    dragCell.value = drag
                }
                patch.onPointerMoveAny { p, tx in
                    if !splitPanePointerAll(runtimeId: rtId, at: Vec2(p.windowX, p.windowY)) {
                        tx.liveOnly()
                    }
                }
            }
            .onLayoutAny { rect, tx in
                guard let drag = dragCell.value, rect.count >= 4 else {
                    tx.liveOnly()
                    return
                }
                let newSpan = axis.span([rect[2], rect[3]])
                if abs(drag.span - newSpan) > 0.5 {
                    drag.span = newSpan
                    if !hasExplicitKey {
                        let next = splitClampRatio(
                            rawRatio,
                            available: max(newSpan - dividerWidth, 0.0),
                            minFirst: minFirst,
                            minSecond: minSecond
                        )
                        if abs(next - clamped) > 1e-4 {
                            return
                        }
                    }
                }
                tx.liveOnly()
            }
            .child(panes)
            .child(handleTrack)
    }
}
