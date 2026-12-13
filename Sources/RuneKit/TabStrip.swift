import Foundation
import Rune
import RuneMotion

// MARK: - TabStrip, TabDragState & TabAutoScroll (`rune_kit::shell::tab_strip`)

public enum TabOrientation: Sendable, Equatable, Hashable {
    case horizontal
    case vertical
}

public enum TabDensity: Sendable, Equatable, Hashable {
    case full
    case compact
    case iconOnly

    public static let comfortable = TabDensity.full
    public static let spacious = TabDensity.full

    public var height: Float {
        switch self {
        case .full: return 34.0
        case .compact: return 28.0
        case .iconOnly: return 28.0
        }
    }

    public static func `default`(for orientation: TabOrientation) -> TabDensity {
        switch orientation {
        case .horizontal: return .full
        case .vertical: return .compact
        }
    }
}

public enum TabOverflow: Sendable, Equatable {
    case scroll(fadeWidth: Float = 16.0)
    case shrink(minWidth: Float = 88.0, maxWidth: Float = 200.0)
    case shrinkThenScroll(
        minWidth: Float = 28.0,
        maxWidth: Float = 224.0,
        pinnedWidth: Float = 36.0,
        fadeWidth: Float = 24.0
    )

    public static let horizontalDefault = TabOverflow.shrinkThenScroll()
    public static let verticalDefault = TabOverflow.scroll()

    /// Text size at which titles remain useful on a crowded strip.
    public static let titleFloor: Float = 96

    public func withTitleFloor(_ floor: Float, scale: Float) -> Self {
        guard case .shrinkThenScroll(let lo, let hi, let pin, let fade) = self,
              scale.isFinite, floor.isFinite, !lo.isNaN else { return self }
        let ramp = min(1, max(0, (scale - 1) / 0.3))
        guard ramp > 0 else { return self }
        let raised = lo + (max(0, floor) * scale - lo) * ramp
        return .shrinkThenScroll(minWidth: max(lo, raised), maxWidth: hi, pinnedWidth: pin, fadeWidth: fade)
    }

    fileprivate func scaled(_ k: Kit) -> Self {
        switch self {
        case .shrinkThenScroll(let lo, let hi, let pin, let fade):
            return .shrinkThenScroll(minWidth: k.textSize(lo), maxWidth: k.textSize(hi),
                                     pinnedWidth: k.textSize(pin), fadeWidth: k.textSize(fade))
        case .scroll(let fade): return .scroll(fadeWidth: k.textSize(fade))
        case .shrink(let lo, let hi): return .shrink(minWidth: k.textSize(lo), maxWidth: k.textSize(hi))
        }
    }

    public static func densityFor(_ width: Float) -> TabDensity {
        if width <= 44.0 {
            return .iconOnly
        } else if width <= 64.0 {
            return .compact
        }
        return .full
    }

    /// The widest an unpinned horizontal tab grows (`max_width.max(min_width)`): what each tab is
    /// when the strip was given no width to share. When `minWidth` exceeds `maxWidth` (or `maxWidth`
    /// is NaN), `minWidth` wins. `nil` for `.scroll`, whose tabs upstream have no bound
    /// (`f32::INFINITY`); a horizontal strip then takes `horizontalDefault`'s 224.
    public var maxTabWidth: Float? {
        switch self {
        case .scroll: return nil
        case .shrink(let minW, let maxW): return Float.maximum(maxW, minW)
        case .shrinkThenScroll(let minW, let maxW, _, _): return Float.maximum(maxW, minW)
        }
    }

    /// A pinned tab's width across a horizontal strip (`pinned_width`; 36 where the mode has none).
    public var pinnedTabWidth: Float {
        switch self {
        case .shrinkThenScroll(_, _, let pinnedW, _): return pinnedW
        case .scroll, .shrink: return 36.0
        }
    }

    public var fadeWidth: Float {
        switch self {
        case .scroll(let fadeWidth): return fadeWidth
        case .shrink: return 0.0
        case .shrinkThenScroll(_, _, _, let fadeWidth): return fadeWidth
        }
    }

    /// The width of each unpinned tab when `unpinnedCount` of them and `pinnedCount` pinned ones
    /// share `available` points with `gap` between each (`TabOverflow::tab_width`). When `minWidth`
    /// exceeds `maxWidth` (or `maxWidth` is NaN), `minWidth` wins; a NaN `minWidth` leaves the
    /// lower bound open while still capping at `maxWidth`. `nil` for `.scroll`.
    public func tabWidth(
        available: Float,
        unpinnedCount: Int,
        pinnedCount: Int,
        gap: Float = 2.0
    ) -> Float? {
        switch self {
        case .scroll:
            return nil
        case .shrink(let minW, let maxW):
            return shrinkTabWidth(available: available, unpinned: unpinnedCount, pinned: pinnedCount,
                                  pinnedWidth: 36, minWidth: minW, maxWidth: maxW, gap: gap)
        case .shrinkThenScroll(let minW, let maxW, let pinnedW, _):
            return shrinkTabWidth(available: available, unpinned: unpinnedCount, pinned: pinnedCount,
                                  pinnedWidth: pinnedW, minWidth: minW, maxWidth: maxW, gap: gap)
        }
    }
}

/// Something that stands in a strip before one of its tabs and is not a tab (`TabStrip.breaks`):
/// a group's header down a sidebar, a divider across a titlebar (`rune_kit::shell::TabBreak`).
public struct TabBreak<State> {
    public var key: String
    public var before: Int
    public var element: El<State>
    public var length: Float

    /// Places `element` before the tab at index `before` (the tab count: after the last tab),
    /// `length` long along the strip: its height in a vertical strip, its width in a horizontal
    /// one. `key` names it among the strip's breaks and stays with it while tabs come and go.
    public init(key: String, before: Int, element: El<State>, length: Float) {
        self.key = key
        self.before = before
        self.element = element
        self.length = max(0.0, length)
    }
}

public enum TabItemStatus: Sendable, Equatable {
    case none
    case dirty
    case dot(Color)
    case badge(String, tone: BadgeTone = .neutral)
    case spinner
    case busy
    case attention
    case unread
    case failed
}

/// Assistive technology words for a tab strip's close button and tab status (`rune_kit::shell::TabWords`).
public struct TabWords: Sendable, Equatable {
    public var close: String
    public var busy: String
    public var attention: String
    public var unread: String
    public var failed: String

    public static let `default` = TabWords()

    public init(
        close: String = "Close tab",
        busy: String = "Working",
        attention: String = "Needs attention",
        unread: String = "Unread",
        failed: String = "Failed"
    ) {
        self.close = close
        self.busy = busy
        self.attention = attention
        self.unread = unread
        self.failed = failed
    }
}

public struct TabReorder: Sendable, Equatable {
    public var id: String
    public var from: Int
    public var to: Int

    public init(id: String = "", from: Int, to: Int) {
        self.id = id
        self.from = from
        self.to = to
    }
}

public struct TabTearOut: Sendable, Equatable {
    public var id: String
    public var index: Int
    public var windowPoint: Vec2
    /// Pointer travel `[dx, dy]` since press, in points (`TabTearOut::offset`).
    public var offset: Vec2
    /// Pointer on the desktop in physical pixels when hosted (`TabTearOut::screen_point`).
    public var screenPoint: (Int32, Int32)?

    public init(
        id: String,
        index: Int,
        windowPoint: Vec2,
        offset: Vec2 = .zero,
        screenPoint: (Int32, Int32)? = nil
    ) {
        self.id = id
        self.index = index
        self.windowPoint = windowPoint
        self.offset = offset
        self.screenPoint = screenPoint
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.index == rhs.index && lhs.windowPoint == rhs.windowPoint
    }
}

public struct TabTearMove: Sendable, Equatable {
    public var id: String
    public var index: Int
    public var windowPoint: Vec2
    public var insideStrip: Bool
    /// Off the strip; false once the tab returns within `reattachDistance` (`TabTearMove::torn`).
    public var torn: Bool { !insideStrip }
    /// Where the press landed in the tab, in points from its top-left (`TabTearMove::grab`).
    public var grab: Vec2
    /// Pointer on the desktop in physical pixels when hosted (`TabTearMove::screen_point`).
    public var screenPoint: (Int32, Int32)?

    public init(
        id: String,
        index: Int = 0,
        windowPoint: Vec2,
        insideStrip: Bool,
        grab: Vec2 = .zero,
        screenPoint: (Int32, Int32)? = nil
    ) {
        self.id = id
        self.index = index
        self.windowPoint = windowPoint
        self.insideStrip = insideStrip
        self.grab = grab
        self.screenPoint = screenPoint
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.windowPoint == rhs.windowPoint && lhs.insideStrip == rhs.insideStrip
    }
}

public struct TearOutSpec: Sendable, Equatable {
    /// Points across the strip before a drag detaches (`detach_distance`, default 36).
    public var threshold: Float
    /// Points across the strip within which a torn-out tab rejoins reorder (`reattach_distance`, default 24).
    public var reattachDistance: Float
    public var allowPinned: Bool
    public var lone: Bool
    public var stripBounds: MotionRect?

    public var detachDistance: Float {
        get { threshold }
        set { threshold = max(4.0, newValue) }
    }

    public init(
        threshold: Float = 36.0,
        reattachDistance: Float = 24.0,
        allowPinned: Bool = false,
        lone: Bool = false,
        stripBounds: MotionRect? = nil
    ) {
        self.threshold = max(4.0, threshold)
        self.reattachDistance = max(0.0, reattachDistance)
        self.allowPinned = allowPinned
        self.lone = lone
        self.stripBounds = stripBounds
    }
}

private func motionRectContains(_ rect: MotionRect, _ pt: Vec2) -> Bool {
    pt.x >= rect.left && pt.x <= rect.right && pt.y >= rect.top && pt.y <= rect.bottom
}

public enum TabDragMode: Sendable, Equatable {
    case reorder(from: Int, to: Int, delta: Float, pitch: Float, pinned: Bool)
    case tearOut(from: Int, offset: Vec2)
}

public enum TabDragPhase: Sendable, Equatable {
    case idle
    case pressing(id: String, index: Int, start: Vec2, current: Vec2)
    case dragging(id: String, fromIndex: Int, toIndex: Int, offset: Float)
    case tornOut(id: String, originIndex: Int, windowPoint: Vec2)
}

/// Shared cell for the incoming tab's resolved slot, matching upstream `Rc<Cell<Option<usize>>>`.
private final class IncomingSlotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int? = nil

    func get() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Int?) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// Drag, width-lock, separator suppression, tear-out, reattachment, and cross-window incoming-tab
/// state machine for `TabStrip` (`rune_kit::shell::tab_strip::drag::TabDragState`).
public struct TabDragState: Sendable, Equatable {
    public static let slop: Float = 4.0

    public enum DragOutcome: Sendable, Equatable {
        case none
        case moved(TabReorder)
        case tornOut(TabTearOut)
        case tearMoved(TabTearMove)
    }

    private struct HandedOffTearOut: Sendable, Equatable {
        var id: String
        var originIndex: Int
        var anchor: Vec2
        var pitch: Float
        var grab: Vec2
    }

    public private(set) var phase: TabDragPhase = .idle
    public private(set) var widthLock: Float? = nil

    internal mutating func lockWidthForClose(_ width: Float) {
        widthLock = width > 0 ? width : nil
    }
    public private(set) var hoveredId: String? = nil
    public private(set) var incomingIndex: Int? = nil
    /// Window-point location of a tab dragged in from another strip/window (`set_incoming`).
    public private(set) var incomingPoint: Vec2? = nil
    private var incomingSlotBox: IncomingSlotBox? = nil
    fileprivate var incomingGap: (slot: Int, pitch: Float)? = nil
    public internal(set) var handedOff: Bool = false
    /// Layout rect of the torn-out tab or group header in window points once reported
    /// (`TabDragState::lifted_rect`).
    public internal(set) var liftedRect: MotionRect? = nil
    /// Unclamped pointer travel `[dx, dy]` while torn out (`TabDragMode::TearOut::offset`).
    public private(set) var tearOffset: Vec2 = .zero
    /// Local press origin inside the grabbed tab (`TabDragState::grab`).
    public internal(set) var grabPoint: Vec2 = .zero
    private var handedOffTearOut: HandedOffTearOut? = nil
    var swallowNextClick = false
    /// Crossed the runtime's click slop on either axis, so no `onClick` follows the release.
    var pastSlop = false
    /// The tab-group half of the gesture machine (`Gesture` with a `PressTarget::Group`, e56a8096b).
    var group: TabGroupGesture = .idle
    private var pressAnchor: Vec2? = nil
    private var pressScrollOffset: Float = 0
    fileprivate var draggedPitch: Float? = nil
    fileprivate var draggedPinned = false
    /// Set while the reorder callback commits the model change.
    public fileprivate(set) var dropping: TabReorder?

    public var mode: TabDragMode? {
        switch phase {
        case .dragging(_, let from, let to, let delta):
            return .reorder(from: from, to: to, delta: delta, pitch: draggedPitch ?? 1, pinned: draggedPinned)
        case .tornOut(_, let from, _): return .tearOut(from: from, offset: tearOffset)
        default: return nil
        }
    }
    private var tabRects: [String: MotionRect] = [:]

    public init() {}

    public static func == (lhs: TabDragState, rhs: TabDragState) -> Bool {
        lhs.phase == rhs.phase
            && lhs.widthLock == rhs.widthLock
            && lhs.hoveredId == rhs.hoveredId
            && lhs.incomingIndex == rhs.incomingIndex
            && lhs.incomingPoint == rhs.incomingPoint
            && lhs.incomingSlotBox?.get() == rhs.incomingSlotBox?.get()
            && lhs.incomingGap?.slot == rhs.incomingGap?.slot
            && lhs.incomingGap?.pitch == rhs.incomingGap?.pitch
            && lhs.handedOff == rhs.handedOff
            && lhs.liftedRect == rhs.liftedRect
            && lhs.tearOffset == rhs.tearOffset
            && lhs.grabPoint == rhs.grabPoint
            && lhs.handedOffTearOut == rhs.handedOffTearOut
            && lhs.swallowNextClick == rhs.swallowNextClick
            && lhs.pastSlop == rhs.pastSlop
            && lhs.pressAnchor == rhs.pressAnchor
            && lhs.pressScrollOffset == rhs.pressScrollOffset
            && lhs.draggedPitch == rhs.draggedPitch
            && lhs.mode == rhs.mode
            && lhs.dropping == rhs.dropping
            && lhs.tabRects == rhs.tabRects
            && lhs.group == rhs.group
    }

    public var isDragging: Bool {
        if case .dragging = phase { return true }
        return false
    }

    /// Whether a tab or group is torn out of the strip (`TabDragState::torn_out`).
    public var isTornOut: Bool {
        if case .tornOut = phase { return true }
        return tornOutGroup != nil
    }

    /// True after `handOff()` while the torn-out tab's cross-window gesture is still live.
    public var isHandedOffTearOut: Bool {
        handedOff && handedOffTearOut != nil
    }

    public var handedOffId: String? {
        handedOffTearOut?.id
    }

    public var handedOffOriginIndex: Int? {
        handedOffTearOut?.originIndex
    }

    public var draggingId: String? {
        switch phase {
        case .dragging(let id, _, _, _), .tornOut(let id, _, _): return id
        case .idle, .pressing: return nil
        }
    }

    /// The index of the tab being dragged, reordered or torn out (`TabDragState::dragging`).
    public var draggingIndex: Int? {
        switch phase {
        case .dragging(_, let from, _, _), .tornOut(_, let from, _): return from
        case .idle, .pressing: return handedOffTearOut?.originIndex
        }
    }

    public var activeId: String? {
        switch phase {
        case .pressing(let id, _, _, _), .dragging(let id, _, _, _), .tornOut(let id, _, _):
            return id
        case .idle:
            return handedOffTearOut?.id
        }
    }

    public mutating func setHovered(_ id: String?) {
        hoveredId = id
    }

    public mutating func leave() {
        hoveredId = nil
        if case .idle = phase {
            widthLock = nil
        }
    }

    public mutating func clearWidthLock() {
        widthLock = nil
    }

    public mutating func setIncoming(index: Int?) {
        incomingIndex = index
        if index != nil {
            incomingPoint = nil
            incomingSlotBox?.set(nil)
            incomingSlotBox = nil
            incomingGap = nil
        }
    }

    /// A tab dragged in from another strip/window hovers over this strip at `point` in this
    /// window's coordinates, or has left it (`nil`) (`TabDragState::set_incoming`).
    public mutating func setIncoming(point: Vec2?) {
        if let point {
            incomingIndex = nil
            if incomingSlotBox == nil {
                incomingSlotBox = IncomingSlotBox()
            }
            incomingPoint = point
        } else {
            incomingSlotBox?.set(nil)
            incomingSlotBox = nil
            incomingPoint = nil
            incomingGap = nil
            incomingIndex = nil
        }
    }

    /// Where an incoming tab lands as the strip last built (`TabDragState::incoming_slot`).
    public func incomingSlot() -> Int? {
        incomingSlotBox?.get() ?? incomingIndex
    }

    public func incomingSlot(count: Int) -> Int? {
        guard let idx = incomingSlot(), count >= 0 else { return nil }
        return idx.clamped(to: 0...count)
    }

    internal var activeIncomingPoint: Vec2? {
        guard case .idle = phase, case .idle = group, handedOffTearOut == nil else { return nil }
        return incomingPoint
    }

    internal var isGapOpen: Bool {
        incomingGap != nil || incomingIndex != nil
    }

    internal mutating func openGap(slot: Int, pitch: Float) {
        incomingSlotBox?.set(slot)
        incomingGap = (slot, pitch)
    }

    public mutating func reportRect(_ rect: MotionRect, for id: String) {
        tabRects[id] = rect
    }

    /// Records the torn-out tab's layout rect in window points (`TabDragState::report_rect`).
    public mutating func reportLiftedRect(_ rect: MotionRect) {
        if isTornOut || isHandedOffTearOut {
            // `isTornOut` covers a torn-out group too (`report_rect`).
            liftedRect = rect
        }
    }

    public func rect(for id: String) -> MotionRect? {
        tabRects[id]
    }

    public mutating func press(
        id: String,
        index: Int,
        at windowPoint: Vec2,
        tabWidth: Float? = nil,
        scrollOffset: Float = 0,
        grab: Vec2 = .zero
    ) {
        swallowNextClick = false
        pastSlop = false
        handedOff = false
        handedOffTearOut = nil
        liftedRect = nil
        tearOffset = .zero
        grabPoint = grab
        pressAnchor = windowPoint
        pressScrollOffset = scrollOffset
        draggedPitch = nil
        group = .idle
        if let tabWidth, tabWidth > 0 {
            widthLock = tabWidth
        }
        phase = .pressing(id: id, index: index, start: windowPoint, current: windowPoint)
    }

    /// Records pointer travel `delta` since the press, to know whether the runtime will suppress
    /// the release's `onClick` (`TabDragState::note_travel`).
    internal mutating func noteTravel(_ delta: Vec2) {
        guard abs(delta.x) > Self.slop || abs(delta.y) > Self.slop else { return }
        switch phase {
        case .pressing, .dragging, .tornOut:
            pastSlop = true
        case .idle:
            switch group {
            case .pressed, .dragging:
                pastSlop = true
            case .idle, .dropping:
                if handedOffTearOut != nil {
                    pastSlop = true
                }
            }
        }
    }

    /// Computes landing slot index from a pointer position along an ordered list of centers/extents.
    public static func landingSlot(
        pointerAlong: Float,
        itemExtents: [(start: Float, size: Float)],
        fromIndex: Int
    ) -> Int {
        guard !itemExtents.isEmpty else { return 0 }
        for (i, item) in itemExtents.enumerated() {
            let mid = item.start + item.size * 0.5
            if pointerAlong < mid {
                return i > fromIndex ? max(0, i - 1) : i
            }
        }
        return itemExtents.count - 1
    }

    /// Advances the pointer gesture, transitioning across slop -> `.dragging` -> `.tornOut`
    /// and reattaching back into `.dragging` when brought within `reattachDistance` over the strip.
    @discardableResult
    public mutating func follow(
        to windowPoint: Vec2,
        orientation: TabOrientation = .horizontal,
        tabCenters: [Float] = [],
        pitches: [Float]? = nil,
        tabSize: Float = 120.0,
        count: Int,
        tearOut: TearOutSpec? = nil,
        isPinned: Bool = false,
        scrollOffset: Float = 0,
        partition: Range<Int>? = nil
    ) -> DragOutcome {
        draggedPinned = isPinned
        let alongDelta: (Vec2, Vec2) -> Float = { a, b in
            orientation == .horizontal ? (b.x - a.x) : (b.y - a.y)
        }
        let crossDist: (Vec2, Vec2) -> Float = { a, b in
            orientation == .horizontal ? abs(b.y - a.y) : abs(b.x - a.x)
        }

        let scrolled = scrollOffset - pressScrollOffset
        switch phase {
        case .idle:
            guard let handed = handedOffTearOut else { return .none }
            return followTornOut(
                id: handed.id,
                originIndex: handed.originIndex,
                anchor: handed.anchor,
                windowPoint: windowPoint,
                orientation: orientation,
                tabCenters: tabCenters,
                pitches: pitches,
                tabSize: tabSize,
                count: count,
                scrolled: scrolled,
                tearOut: tearOut,
                partition: partition,
                wasHandedOff: true
            )

        case .pressing(let id, let idx, let start, _):
            let primary = alongDelta(start, windowPoint) + scrolled
            let cross = crossDist(start, windowPoint)
            if hypotf(primary, cross) < Self.slop {
                phase = .pressing(id: id, index: idx, start: start, current: windowPoint)
                return .none
            }
            if let tearOut, (count > 1 || tearOut.lone), (!isPinned || tearOut.allowPinned) {
                let outsideStrip: Bool
                if let bounds = tearOut.stripBounds {
                    let expanded = MotionRect(
                        left: bounds.left - tearOut.threshold,
                        top: bounds.top - tearOut.threshold,
                        right: bounds.right + tearOut.threshold,
                        bottom: bounds.bottom + tearOut.threshold
                    )
                    outsideStrip = !motionRectContains(expanded, windowPoint)
                } else {
                    outsideStrip = cross >= tearOut.threshold
                }
                if outsideStrip {
                    tearOffset = Vec2(windowPoint.x - start.x, windowPoint.y - start.y)
                    draggedPitch = max(1, tabSize)
                    phase = .tornOut(id: id, originIndex: idx, windowPoint: windowPoint)
                    return .tornOut(TabTearOut(id: id, index: idx, windowPoint: windowPoint, offset: tearOffset))
                }
            }
            phase = .dragging(id: id, fromIndex: idx, toIndex: idx, offset: primary)
            return followDragging(
                id: id,
                from: idx,
                currentTarget: idx,
                windowPoint: windowPoint,
                orientation: orientation,
                tabCenters: tabCenters,
                pitches: pitches,
                tabSize: tabSize,
                count: count,
                offset: primary,
                tearOut: tearOut,
                isPinned: isPinned,
                partition: partition
            )

        case .dragging(let id, let from, let currentTarget, _):
            let anchorCenter = tabCenters.indices.contains(from) ? tabCenters[from] : Float(from) * tabSize + tabSize * 0.5
            let ptrAlong = orientation == .horizontal ? windowPoint.x : windowPoint.y
            let offset = (tabCenters.isEmpty ? alongDelta(pressAnchor ?? .zero, windowPoint) : ptrAlong - anchorCenter) + scrolled
            return followDragging(
                id: id,
                from: from,
                currentTarget: currentTarget,
                windowPoint: windowPoint,
                orientation: orientation,
                tabCenters: tabCenters,
                pitches: pitches,
                tabSize: tabSize,
                count: count,
                offset: offset,
                tearOut: tearOut,
                isPinned: isPinned,
                partition: partition
            )

        case .tornOut(let id, let originIndex, _):
            return followTornOut(
                id: id,
                originIndex: originIndex,
                anchor: pressAnchor ?? windowPoint,
                windowPoint: windowPoint,
                orientation: orientation,
                tabCenters: tabCenters,
                pitches: pitches,
                tabSize: tabSize,
                count: count,
                scrolled: scrolled,
                tearOut: tearOut,
                partition: partition,
                wasHandedOff: false
            )
        }
    }

    private mutating func followTornOut(
        id: String,
        originIndex: Int,
        anchor: Vec2,
        windowPoint: Vec2,
        orientation: TabOrientation,
        tabCenters: [Float],
        pitches: [Float]?,
        tabSize: Float,
        count: Int,
        scrolled: Float,
        tearOut: TearOutSpec?,
        partition: Range<Int>?,
        wasHandedOff: Bool
    ) -> DragOutcome {
        let along = (orientation == .horizontal ? (windowPoint.x - anchor.x) : (windowPoint.y - anchor.y)) + scrolled
        let across = orientation == .horizontal ? abs(windowPoint.y - anchor.y) : abs(windowPoint.x - anchor.x)
        let pitch = max(1, tabSize)
        let range = partition ?? 0..<max(1, count)
        let minAlong = Float(range.lowerBound - originIndex - 1) * pitch
        let maxAlong = Float(range.upperBound - originIndex) * pitch
        let overAlong: Bool
        if let pitches {
            let travel = laneDeltaBounds(pitches, index: originIndex, lo: range.lowerBound, hi: range.upperBound)
            overAlong = isOverLane(along: along, minDelta: travel.min, maxDelta: travel.max, margin: pitch)
        } else {
            overAlong = along >= minAlong && along <= maxAlong
        }
        tearOffset = Vec2(windowPoint.x - anchor.x, windowPoint.y - anchor.y)
        draggedPitch = pitch

        let shouldReattach: Bool
        if let tearOut {
            if let bounds = tearOut.stripBounds {
                let reattachBox = MotionRect(
                    left: bounds.left - tearOut.reattachDistance,
                    top: bounds.top - tearOut.reattachDistance,
                    right: bounds.right + tearOut.reattachDistance,
                    bottom: bounds.bottom + tearOut.reattachDistance
                )
                shouldReattach = motionRectContains(reattachBox, windowPoint) && overAlong
            } else {
                shouldReattach = across <= tearOut.reattachDistance && overAlong
            }
        } else {
            shouldReattach = true
        }

        if shouldReattach && count > 0 && range.contains(originIndex) {
            handedOff = false
            handedOffTearOut = nil
            liftedRect = nil
            pressAnchor = anchor
            if let pitches {
                let slot = resolveReorderSlot(pitches, index: originIndex, lo: range.lowerBound,
                                              hi: range.upperBound, along: along)
                phase = .dragging(id: id, fromIndex: originIndex, toIndex: slot.to, offset: slot.delta)
                return .tearMoved(TabTearMove(id: id, index: originIndex, windowPoint: windowPoint, insideStrip: true, grab: grabPoint))
            }
            let minOffset = Float(range.lowerBound - originIndex) * pitch
            let maxOffset = Float(range.upperBound - 1 - originIndex) * pitch
            let delta = along.clamped(to: min(minOffset, 0)...max(maxOffset, 0))
            let target: Int
            if !tabCenters.isEmpty {
                let extents = tabCenters.map { (start: $0 - tabSize * 0.5, size: tabSize) }
                let ptr = orientation == .horizontal ? windowPoint.x : windowPoint.y
                target = Self.landingSlot(pointerAlong: ptr, itemExtents: extents, fromIndex: originIndex)
                    .clamped(to: range.lowerBound...(range.upperBound - 1))
            } else {
                target = max(0, originIndex + Int((delta / pitch).rounded()))
                    .clamped(to: range.lowerBound...(range.upperBound - 1))
            }
            phase = .dragging(id: id, fromIndex: originIndex, toIndex: target, offset: delta)
            return .tearMoved(TabTearMove(id: id, index: originIndex, windowPoint: windowPoint, insideStrip: true, grab: grabPoint))
        }

        if !wasHandedOff {
            phase = .tornOut(id: id, originIndex: originIndex, windowPoint: windowPoint)
        }
        return .tearMoved(TabTearMove(id: id, index: originIndex, windowPoint: windowPoint, insideStrip: false, grab: grabPoint))
    }

    private mutating func followDragging(
        id: String,
        from: Int,
        currentTarget: Int,
        windowPoint: Vec2,
        orientation: TabOrientation,
        tabCenters: [Float],
        pitches: [Float]?,
        tabSize: Float,
        count: Int,
        offset: Float,
        tearOut: TearOutSpec?,
        isPinned: Bool,
        partition: Range<Int>?
    ) -> DragOutcome {
        if let tearOut, (count > 1 || tearOut.lone), (!isPinned || tearOut.allowPinned) {
            let outsideStrip: Bool
            if let bounds = tearOut.stripBounds {
                let expanded = MotionRect(
                    left: bounds.left - tearOut.threshold,
                    top: bounds.top - tearOut.threshold,
                    right: bounds.right + tearOut.threshold,
                    bottom: bounds.bottom + tearOut.threshold
                )
                outsideStrip = !motionRectContains(expanded, windowPoint)
            } else if let anchor = pressAnchor {
                let cross = orientation == .horizontal ? abs(windowPoint.y - anchor.y) : abs(windowPoint.x - anchor.x)
                outsideStrip = cross >= tearOut.threshold
            } else {
                outsideStrip = false
            }
            if outsideStrip {
                let anchor = pressAnchor ?? windowPoint
                tearOffset = Vec2(windowPoint.x - anchor.x, windowPoint.y - anchor.y)
                draggedPitch = max(1, tabSize)
                phase = .tornOut(id: id, originIndex: from, windowPoint: windowPoint)
                return .tornOut(TabTearOut(id: id, index: from, windowPoint: windowPoint, offset: tearOffset))
            }
        }
        guard count > 0 else {
            phase = .dragging(id: id, fromIndex: from, toIndex: from, offset: offset)
            return .none
        }
        let range = partition ?? 0..<count
        guard range.contains(from) else { return .none }
        let step = max(1, tabSize)
        if let pitches {
            draggedPitch = step
            let slot = resolveReorderSlot(pitches, index: from, lo: range.lowerBound, hi: range.upperBound, along: offset)
            phase = .dragging(id: id, fromIndex: from, toIndex: slot.to, offset: slot.delta)
            return slot.to == currentTarget ? .none : .moved(TabReorder(id: id, from: currentTarget, to: slot.to))
        }
        let minOffset = Float(range.lowerBound - from) * step
        let maxOffset = Float(range.upperBound - 1 - from) * step
        let delta = offset.clamped(to: minOffset...maxOffset)
        draggedPitch = step
        let target: Int
        if !tabCenters.isEmpty {
            let extents = tabCenters.map { (start: $0 - tabSize * 0.5, size: tabSize) }
            let ptr = orientation == .horizontal ? windowPoint.x : windowPoint.y
            target = Self.landingSlot(pointerAlong: ptr, itemExtents: extents, fromIndex: currentTarget)
                .clamped(to: range.lowerBound...(range.upperBound - 1))
        } else {
            target = from + Int((delta / step).rounded())
        }
        phase = .dragging(id: id, fromIndex: from, toIndex: target, offset: delta)
        if target != currentTarget {
            return .moved(TabReorder(id: id, from: currentTarget, to: target))
        }
        return .none
    }

    /// How far a break before tab `before` sits from its place: with the tabs after a torn-out
    /// tab, which close the gap it left. A reorder moves no break, as it stays between two of them
    /// (`TabDragState::break_shift`).
    public func breakShift(before: Int, vertical: Bool, itemExtent: Float? = nil) -> Vec2 {
        if let groupShift = groupBreakShift(before: before, vertical: vertical) {
            return groupShift
        }
        let pitch: Float?
        switch phase {
        case .tornOut(_, let from, _) where before > from:
            pitch = draggedPitch ?? itemExtent
        case .idle:
            if let handed = handedOffTearOut, before > handed.originIndex {
                pitch = handed.pitch
            } else {
                pitch = nil
            }
        default:
            pitch = nil
        }
        guard let pitch else { return .zero }
        return vertical ? Vec2(0, -pitch) : Vec2(-pitch, 0)
    }

    /// Shift amount for non-dragged sibling at `index` during reorder or tear-out (closing the gap).
    public func shift(forIndex index: Int, itemExtent: Float) -> Float {
        switch phase {
        case .dragging(_, let from, let to, _) where from != to:
            if from < to && index > from && index <= to {
                return -itemExtent
            }
            if from > to && index >= to && index < from {
                return itemExtent
            }
            return 0
        case .tornOut(_, let from, _):
            return index > from ? -itemExtent : 0
        case .idle:
            if let handed = handedOffTearOut, index > handed.originIndex {
                return -itemExtent
            }
            return 0
        default:
            return 0
        }
    }

    public mutating func handOff() {
        // A torn-out group keeps its gesture and only stops drawing (`lifted.handed_off = true`).
        if tornOutGroup != nil {
            handedOff = true
            return
        }
        if case let .tornOut(id, originIndex, _) = phase {
            handedOffTearOut = HandedOffTearOut(
                id: id,
                originIndex: originIndex,
                anchor: pressAnchor ?? .zero,
                pitch: draggedPitch ?? 120.0,
                grab: grabPoint
            )
        }
        handedOff = true
        phase = .idle
        widthLock = nil
        pressAnchor = nil
        pressScrollOffset = 0
        draggedPitch = nil
        liftedRect = nil
        pastSlop = false
    }

    @discardableResult
    public mutating func release() -> TabReorder? {
        defer {
            phase = .idle
            handedOff = false
            handedOffTearOut = nil
            liftedRect = nil
            tearOffset = .zero
            grabPoint = .zero
            pressAnchor = nil
            pressScrollOffset = 0
            draggedPitch = nil
            pastSlop = false
        }
        switch phase {
        case .dragging(let id, let from, let to, _) where from != to:
            return TabReorder(id: id, from: from, to: to)
        default:
            return nil
        }
    }

    public mutating func cancel() {
        phase = .idle
        group = .idle
        handedOff = false
        handedOffTearOut = nil
        liftedRect = nil
        tearOffset = .zero
        grabPoint = .zero
        incomingIndex = nil
        incomingPoint = nil
        incomingSlotBox?.set(nil)
        incomingSlotBox = nil
        incomingGap = nil
        pressAnchor = nil
        pressScrollOffset = 0
        draggedPitch = nil
        swallowNextClick = false
        pastSlop = false
    }
}

/// Edge auto-scrolling helper while dragging tabs near strip boundaries
/// (`rune_kit::shell::tab_strip::auto_scroll`).
public enum TabAutoScroll {
    public static let acceleration: Float = 8.0
    public static let threshold: Float = 0.05
    public static let tolerance: Float = 10.0
    public static let kept: Int = 64

    public struct View: Sendable, Equatable {
        public var rect: MotionRect
        public var scrollOffset: Float
        public var maxScroll: Float

        public init(rect: MotionRect, scrollOffset: Float, maxScroll: Float) {
            self.rect = rect
            self.scrollOffset = scrollOffset
            self.maxScroll = max(0, maxScroll)
        }
    }

    /// Eight points per 60 Hz frame at the very edge, scaled by depth in the 5% band.
    public static func step(
        pointerAlong: Float,
        viewportStart: Float,
        viewportEnd: Float,
        scrollOffset: Float,
        maxScroll: Float,
        dt: Float
    ) -> Float {
        let limit = max(0, maxScroll)
        let offset = scrollOffset.clamped(to: 0...limit)
        guard dt > 0 else { return offset }
        let speed = stepSpeed(at: pointerAlong - viewportStart, length: viewportEnd - viewportStart,
                              offset: offset, limit: limit)
        guard speed != 0 else { return offset }
        return (offset + speed * (dt * 60)).clamped(to: 0...limit)
    }

    private static func stepSpeed(at position: Float, length: Float, offset: Float, limit: Float) -> Float {
        let band = length * threshold
        guard band > 0 else { return 0 }
        if position <= band && offset > 0 {
            return -acceleration * ((band - position) / band)
        }
        if position >= length - band && offset < limit {
            return acceleration * ((position - (length - band)) / band)
        }
        return 0
    }

    fileprivate final class Viewport {
        let rect = Live<MotionRect>(.zero)
        var position = ScrollPos()

        func offset(vertical: Bool) -> Float { vertical ? position.offset.y : position.offset.x }

        func step(at point: Vec2, vertical: Bool, key: String, tx: inout Tx) {
            let bounds = rect.get()
            let cross = vertical ? point.x : point.y
            let lower = vertical ? bounds.left : bounds.top
            let upper = vertical ? bounds.right : bounds.bottom
            guard cross >= lower - tolerance, cross <= upper + tolerance else { return }
            let current = offset(vertical: vertical)
            let limit = max(0, vertical ? position.max.y : position.max.x)
            let along = vertical ? point.y - bounds.top : point.x - bounds.left
            let length = vertical ? bounds.bottom - bounds.top : bounds.right - bounds.left
            let speed = TabAutoScroll.stepSpeed(at: along, length: length, offset: current, limit: limit)
            guard speed != 0 else { return }
            let next = (current + speed).clamped(to: 0...limit)
            if vertical { position.offset.y = next } else { position.offset.x = next }
            tx.scrollToInstant(key, x: vertical ? 0 : next, y: vertical ? next : 0)
            tx.dragRepeatAfter(.microseconds(16_667))
        }
    }

    fileprivate static func viewport(for strip: String) -> Viewport {
        OverflowViews.kept(strip, limit: kept, make: Viewport.init)
    }
}

/// Descriptor for a single tab in `TabStrip` (`rune_kit::shell::tab_strip::TabItem`).
public struct StripTabItem<State> {
    public static var cornerRadius: Float { 6.0 }
    public static var iconSlot: Float { 20.0 }
    public static var slotEndGap: Float { 4.0 }
    public static var dotSize: Float { 7.0 }
    public static var badgeDotSize: Float { 6.0 }
    public static var titleFade: Float { 16.0 }

    public var id: String
    public var title: String
    public var subtitle: String?
    public var iconSvg: SVGIcon?
    public var isPinned: Bool
    public var isClosable: Bool
    public var isDisabled: Bool
    public var isPulsing: Bool
    public var pulseSequence: UInt32 = 0
    /// Highlighted while its context menu is open; keeps it built past `BAND_PAST` (`TabItem::marked`).
    public var isMarked: Bool
    public var status: TabItemStatus
    public var badgeText: String?
    public var avatarEl: El<State>?
    public var editorEl: El<State>?
    /// Lets dragging this tab move the window and double-clicking it trigger the titlebar's
    /// double-click action (`TabItem::window_drag`).
    public var isWindowDrag: Bool
    /// Let the decorated element's OS drag source own the gesture.
    public var isDragOut = false
    public var helpText: String?
    public var helpDetailText: String?
    public var decorateFn: ((El<State>, TabDensity) -> El<State>)?

    public init(id: String, title: String) {
        self.id = id
        self.title = title
        self.subtitle = nil
        self.iconSvg = nil
        self.isPinned = false
        self.isClosable = true
        self.isDisabled = false
        self.isPulsing = false
        self.isMarked = false
        self.status = .none
        self.badgeText = nil
        self.avatarEl = nil
        self.editorEl = nil
        self.isWindowDrag = false
        self.decorateFn = nil
    }

    public func dragOut(_ enabled: Bool = true) -> Self { var c = self; c.isDragOut = enabled; return c }
    public func help(_ text: String) -> Self { var c = self; c.helpText = text; return c }
    public func helpDetail(_ text: String) -> Self { var c = self; c.helpDetailText = text; return c }
    public func subtitle(_ value: String?) -> Self { var c = self; c.subtitle = value; return c }
    public func icon(_ svg: SVGIcon?) -> Self { var c = self; c.iconSvg = svg; return c }
    public func avatar(_ element: El<State>?) -> Self { var c = self; c.avatarEl = element; return c }
    public func editor(_ element: El<State>?) -> Self { var c = self; c.editorEl = element; return c }
    /// Lets dragging this tab move the window and double-clicking it trigger the titlebar's
    /// double-click action while keeping its close button, middle-click close, hover, keyboard
    /// focus, and `decorate` context menus working (`TabItem::window_drag`). Default `false`.
    public func windowDrag(_ enabled: Bool = true) -> Self { var c = self; c.isWindowDrag = enabled; return c }
    public func decorate(_ wrap: @escaping (El<State>, TabDensity) -> El<State>) -> Self {
        var c = self
        c.decorateFn = wrap
        return c
    }
    public func pinned(_ on: Bool = true) -> Self { var c = self; c.isPinned = on; return c }
    public func closable(_ on: Bool = true) -> Self { var c = self; c.isClosable = on; return c }
    public func disabled(_ on: Bool = true) -> Self { var c = self; c.isDisabled = on; return c }
    public func pulse(_ on: Bool = true) -> Self { var c = self; c.isPulsing = on; return c }
    /// Highlights the tab while its context menu is open (`TabItem::marked`).
    public func pulse(_ sequence: UInt32) -> Self { var c = self; c.pulseSequence = sequence; return c }
    public func marked(_ on: Bool = true) -> Self { var c = self; c.isMarked = on; return c }
    public func status(_ value: TabItemStatus) -> Self { var c = self; c.status = value; return c }
    public func badge(_ value: String?) -> Self { var c = self; c.badgeText = value; return c }
}

/// Configurable desktop/mobile tab strip supporting pinned partitions, overflow shrink/scroll,
/// separator hover/active suppression, close buttons, middle-click close, pulse rings, and
/// `TabDragState` reordering / tear-out (`rune_kit::shell::TabStrip`).
public struct TabStrip<State> {
    private var keyId: String
    private var items: [StripTabItem<State>]
    private var lazySource: (slots: [TabSlot], build: (Int) -> StripTabItem<State>)? = nil
    private var breaksList: [TabBreak<State>] = []
    private var selectedId: String?
    private var orientation: TabOrientation = .horizontal
    private var density: TabDensity? = nil
    private var overflow: TabOverflow? = nil
    private var dragUpdate: ((inout State, (inout TabDragState) -> Void) -> Void)? = nil
    private var dragStateValue: TabDragState = TabDragState()
    private var tearOutSpec: TearOutSpec? = nil
    private var leadingEl: El<State>? = nil
    private var trailingEl: El<State>? = nil
    private var availableWidth: Float? = nil
    private var accessibleLabel: String? = nil
    private var gapOverride: Float? = nil
    private var selectOnDragStartOverride: Bool? = nil
    private var matchedPrefixValue: String? = nil
    private var reorderSpringValue: Spring = MotionTokens.SNAP
    private var trailingWidthValue: Float?
    private var rowHeightValue: Float?
    private var floorValue: Float? = TabOverflow.titleFloor
    private var showChevrons = true
    private var wheelScrollX = true
    private var minScrollWidth: Float?
    private var maxScrollWidth: Float?
    private var pinnedScrollWidth: Float?
    private var autoHelp = true
    private var fillColor: Color? = nil
    private var closeIconSvg: SVGIcon? = nil
    private var closeTabStopValue: Bool = false
    private var wordsValue: TabWords = .default
    private var hoverNoneValue: Bool = false
    private var busyIndicatorFn: ((Kit) -> El<State>)? = nil
    private var essentialBusyMotion = false
    private var onSelectFn: ((inout State, String, inout Tx) -> Void)? = nil
    private var onCloseFn: ((inout State, String, inout Tx) -> Void)? = nil
    private var onDoubleClickFn: ((inout State, String, inout Tx) -> Void)? = nil
    private var onHoverFn: ((inout State, String, Bool, inout Tx) -> Void)? = nil
    private var onReorderFn: ((inout State, TabReorder, inout Tx) -> Void)? = nil
    private var onTearOutFn: ((inout State, TabTearOut, inout Tx) -> Void)? = nil
    private var onTearMoveFn: ((inout State, TabTearMove, inout Tx) -> Void)? = nil
    private var groupsList: [TabGroup<State>] = []
    private var onGroupPressFn: ((inout State, String, inout Tx) -> Void)? = nil
    private var onGroupReorderFn: ((inout State, TabGroupReorder, inout Tx) -> Void)? = nil
    private var onGroupTearOutFn: ((inout State, TabGroupTearOut, inout Tx) -> Void)? = nil
    private var onGroupTearMoveFn: ((inout State, TabGroupTearMove, inout Tx) -> Void)? = nil

    public init(key: String = "tab-strip", tabs: [StripTabItem<State>], selected: String? = nil) {
        self.keyId = key
        self.items = tabs
        self.selectedId = selected
    }

    public init(key: String = "tab-strip", orientation: TabOrientation = .horizontal) {
        self.keyId = key
        self.items = []
        self.orientation = orientation
    }

    public func tabs(_ tabs: [StripTabItem<State>]) -> Self {
        var c = self
        c.items.append(contentsOf: tabs)
        return c
    }

    /// The tabs, of which the strip builds only those it shows (`build(index)`), when there are
    /// more than `BAND_PAST`: the rest stand as empty space their length, so a strip of hundreds
    /// of tabs costs a frame what a screenful does. In place of `tabs(_:)`
    /// (`TabStrip::lazy_tabs`, #1020).
    public func lazyTabs(_ slots: [TabSlot], build: @escaping (Int) -> StripTabItem<State>) -> Self {
        var c = self
        c.lazySource = (slots, build)
        return c
    }

    /// What stands between the tabs and is not one (`TabBreak`): each break before the tab it
    /// names, several before one tab in the order given. A drag stops at a break, and a horizontal
    /// tab right after a break has no separator before it (`TabStrip::breaks`).
    public func breaks(_ breaks: [TabBreak<State>]) -> Self {
        var c = self
        c.breaksList.append(contentsOf: breaks)
        return c
    }

    public func active(_ id: String?) -> Self { var c = self; c.selectedId = id; return c }
    public func label(_ value: String) -> Self { var c = self; c.accessibleLabel = value; return c }

    public func orientation(_ value: TabOrientation) -> Self { var c = self; c.orientation = value; return c }
    public func density(_ value: TabDensity) -> Self { var c = self; c.density = value; return c }
    public func overflow(_ value: TabOverflow) -> Self { var c = self; c.overflow = value; return c }
    public func gap(_ points: Float) -> Self { var c = self; c.gapOverride = max(0, points); return c }
    public func selectOnDragStart(_ on: Bool) -> Self { var c = self; c.selectOnDragStartOverride = on; return c }
    public func matchedPrefix(_ prefix: String?) -> Self { var c = self; c.matchedPrefixValue = prefix; return c }
    public func reorderSpring(_ spring: Spring) -> Self { var c = self; c.reorderSpringValue = spring; return c }
    /// Total strip width, including the six-point Swift shell insets on both
    /// sides. Counting them as tab space would show an overflow fade even when
    /// every tab fits. Use availableWidth for an already-inset lane width.
    public func viewportWidth(_ width: Float?) -> Self {
        var c = self
        c.availableWidth = width.map { $0 - Self.horizontalInset * 2 }
        return c
    }
    private static var horizontalInset: Float { 6 }
    public func rowHeight(_ points: Float) -> Self { var c = self; c.rowHeightValue = max(1, points); return c }
    public func titleFloor(_ points: Float?) -> Self { var c = self; c.floorValue = points; return c }
    public func overflowChevrons(_ on: Bool = true) -> Self { var c = self; c.showChevrons = on; return c }
    public func scrollXWheel(_ enabled: Bool = true) -> Self { var c = self; c.wheelScrollX = enabled; return c }
    public func tabMinWidth(_ points: Float) -> Self { var c = self; c.minScrollWidth = points; return c }
    public func tabMaxWidth(_ points: Float) -> Self { var c = self; c.maxScrollWidth = points; return c }
    public func pinnedTabWidth(_ points: Float) -> Self { var c = self; c.pinnedScrollWidth = points; return c }
    public func helpWhenTruncated(_ on: Bool = true) -> Self { var c = self; c.autoHelp = on; return c }
    public func trailingWidth(_ points: Float) -> Self { var c = self; c.trailingWidthValue = max(0, points); return c }
    public func fill(_ color: Color) -> Self { var c = self; c.fillColor = color; return c }
    public func closeIcon(_ svg: SVGIcon?) -> Self { var c = self; c.closeIconSvg = svg; return c }
    public func closeTabStop(_ on: Bool = true) -> Self { var c = self; c.closeTabStopValue = on; return c }
    /// Assistive-technology words for close buttons and tab status marks (`TabStrip::words`).
    public func words(_ words: TabWords) -> Self { var c = self; c.wordsValue = words; return c }
    /// Shows every closable non-icon-only tab's close button at rest for touch / hoverless screens (`TabStrip::hover_none`).
    public func hoverNone(_ on: Bool = true) -> Self { var c = self; c.hoverNoneValue = on; return c }
    /// Preserve activity motion for the default busy spinner under Reduce Motion.
    /// A custom busy indicator remains responsible for its own motion.
    public func busyEssential(_ on: Bool = true) -> Self { var c = self; c.essentialBusyMotion = on; return c }
    public func busyIndicator(_ f: @escaping (Kit) -> El<State>) -> Self { var c = self; c.busyIndicatorFn = f; return c }
    public func dragState(_ keyPath: WritableKeyPath<State, TabDragState>, current: TabDragState) -> Self {
        dragState(current: current) { state, mutate in
            mutate(&state[keyPath: keyPath])
        }
    }

    /// Closure-based `dragState` overload allowing dynamic routing into nested/indexed drag state
    /// (`TabStrip::drag_state` closure widening, #2376).
    public func dragState(
        current: TabDragState,
        update: @escaping (inout State, (inout TabDragState) -> Void) -> Void
    ) -> Self {
        var c = self
        c.dragUpdate = update
        c.dragStateValue = current
        return c
    }
    public func tearOut(_ spec: TearOutSpec?) -> Self { var c = self; c.tearOutSpec = spec; return c }
    public func leading(_ element: El<State>?) -> Self { var c = self; c.leadingEl = element; return c }
    public func trailingAction(_ element: El<State>) -> Self { trailing(element) }
    public func trailing(_ element: El<State>?) -> Self { var c = self; c.trailingEl = element; return c }
    public func availableWidth(_ w: Float) -> Self { var c = self; c.availableWidth = w; return c }
    public func onSelect(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self { var c = self; c.onSelectFn = f; return c }
    public func onClose(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self { var c = self; c.onCloseFn = f; return c }
    public func onDoubleClick(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self { var c = self; c.onDoubleClickFn = f; return c }
    public func onHover(_ f: @escaping (inout State, String, Bool, inout Tx) -> Void) -> Self { var c = self; c.onHoverFn = f; return c }
    public func onReorder(_ f: @escaping (inout State, TabReorder, inout Tx) -> Void) -> Self { var c = self; c.onReorderFn = f; return c }
    public func onTearOut(_ f: @escaping (inout State, TabTearOut, inout Tx) -> Void) -> Self { var c = self; c.onTearOutFn = f; return c }
    public func onTearMove(_ f: @escaping (inout State, TabTearMove, inout Tx) -> Void) -> Self { var c = self; c.onTearMoveFn = f; return c }
    /// Named groups of contiguous tabs (`TabGroup`): each group places a draggable header chip
    /// before its tabs. Dragging a group header reorders the entire group (header + member tabs,
    /// whether expanded or collapsed) across ungrouped tabs and other groups without splitting
    /// any group (`onGroupReorder`), and with `tearOut` dragging past the detach threshold tears
    /// out the whole group (`onGroupTearOut`, `onGroupTearMove`). Single-tab reorders stay
    /// confined within their group (or outside groups) (`TabStrip::groups`).
    public func groups(_ groups: [TabGroup<State>]) -> Self { var c = self; c.groupsList.append(contentsOf: groups); return c }
    /// A click (without dragging) on a `TabGroup`'s header chip — for example, to toggle
    /// `TabGroup.collapsed` (`TabStrip::on_group_press`).
    public func onGroupPress(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self { var c = self; c.onGroupPressFn = f; return c }
    /// A drop that moved a `TabGroup` to a new position in the strip (`TabStrip::on_group_reorder`).
    public func onGroupReorder(_ f: @escaping (inout State, TabGroupReorder, inout Tx) -> Void) -> Self { var c = self; c.onGroupReorderFn = f; return c }
    /// A `TabGroup` dragged past the tear-out threshold and released (`TabStrip::on_group_tear_out`).
    public func onGroupTearOut(_ f: @escaping (inout State, TabGroupTearOut, inout Tx) -> Void) -> Self { var c = self; c.onGroupTearOutFn = f; return c }
    /// Each move of a torn-out `TabGroup`, and its return to the strip, while the button is down
    /// (`TabStrip::on_group_tear_move`).
    public func onGroupTearMove(_ f: @escaping (inout State, TabGroupTearMove, inout Tx) -> Void) -> Self { var c = self; c.onGroupTearMoveFn = f; return c }

    public var effectiveDensity: TabDensity {
        density ?? TabDensity.default(for: orientation)
    }

    public var effectiveOverflow: TabOverflow {
        overflow ?? (orientation == .horizontal ? .horizontalDefault : .verticalDefault)
    }

    /// Reorders an ordered list respecting the pinned-before-unpinned boundary unless moving
    /// within the same partition.
    public static func applyReorder<T>(_ array: inout [T], from: Int, to: Int, isPinned: (T) -> Bool) -> Bool {
        guard array.indices.contains(from), array.indices.contains(to), from != to else { return false }
        let pinnedCount = array.prefix(while: isPinned).count
        let itemPinned = isPinned(array[from])
        let validRange = itemPinned ? (0..<max(1, pinnedCount)) : (pinnedCount..<array.count)
        guard validRange.contains(to) else { return false }
        let moved = array.remove(at: from)
        array.insert(moved, at: to)
        return true
    }

    public func build(_ state: State, kit k: Kit) -> El<State> {
        buildLayered(state, kit: k, elevateDragged: false)
    }

    /// An unpinned horizontal tab's width when the strip was given no `availableWidth`: the
    /// overflow's `max_width.max(min_width)` (`self.viewport.map_or(max_width.max(min_width), ..)`),
    /// `horizontalDefault`'s for `.scroll` or degenerate NaN bounds.
    static func defaultTabWidth(_ overflow: TabOverflow) -> Float {
        if let maxW = overflow.maxTabWidth, maxW.isFinite {
            return maxW
        }
        return TabOverflow.horizontalDefault.maxTabWidth ?? 224.0
    }
    /// The width of the line between two horizontal tabs.
    static var separatorWidth: Float { 1.0 }

    /// The slots in strip order (pinned first) and how to build the tab at each; tabs given
    /// whole become slots built from the items themselves.
    private func resolvedSlots() -> (slots: [TabSlot], build: (Int) -> StripTabItem<State>) {
        if let lazy = lazySource {
            let given = lazy.slots
            let order = given.indices.filter { given[$0].pinned } + given.indices.filter { !given[$0].pinned }
            let build = lazy.build
            return (order.map { given[$0] }, { build(order[$0]) })
        }
        let ordered = items.filter(\.isPinned) + items.filter { !$0.isPinned }
        let slots = ordered.map {
            TabSlot(id: $0.id, pinned: $0.isPinned, twoLine: $0.subtitle != nil, keep: $0.isMarked || $0.editorEl != nil)
        }
        return (slots, { ordered[$0] })
    }

    /// The strip, with a torn-out tab floating over the window in `layer` (`TabStrip::build_layered`).
    public func buildLayered(_ state: State, kit k: Kit, layer: inout [El<State>]) -> El<State> {
        var collected: [El<State>] = []
        let strip = assembleStrip(state, kit: k, elevateDragged: true, collectLayer: true, layerOut: &collected)
        layer.append(contentsOf: collected)
        return strip
    }

    public func buildLayered(_ state: State, kit k: Kit, elevateDragged: Bool = true) -> El<State> {
        var ignored: [El<State>] = []
        return assembleStrip(state, kit: k, elevateDragged: elevateDragged, collectLayer: false, layerOut: &ignored)
    }

    private static func incomingLandingSlot(
        pitches: [Float],
        room: [Float],
        pinned: Int,
        point: Vec2,
        viewport: TabAutoScroll.Viewport?,
        vertical: Bool
    ) -> Int {
        let origin: Float
        let scrolled: Float
        if let viewport {
            let r = viewport.rect.get()
            origin = vertical ? r.top : r.left
            scrolled = viewport.offset(vertical: vertical)
        } else {
            origin = 0
            scrolled = 0
        }
        let along = (vertical ? point.y : point.x) - origin + scrolled
        return landingSlotAlong(pitches, roomBefore: room, pinned: pinned, along: along)
    }

    private var intrinsicTabs: Bool {
        if case .scroll = effectiveOverflow { return orientation == .horizontal }
        return false
    }

    static func titleFont(_ k: Kit) -> TextStyle {
        var font = k.ty.uiCompact
        font.weight = k.ty.uiMedium.weight
        font.letterSpacing = 0
        return font
    }

    private static func leadChrome(_ k: Kit) -> Float { 18 + k.textSize(16) }

    private func hasStatus(_ item: StripTabItem<State>) -> Bool {
        item.status != .none || item.badgeText?.isEmpty == false
    }

    private func trailingRoom(_ item: StripTabItem<State>, kit k: Kit) -> Float {
        let status = hasStatus(item)
        let close = item.isClosable && onCloseFn != nil
        let slots: Float = hoverNoneValue && status && close ? 2 : (status || close ? 1 : 0)
        return 4 + k.iconSlot(.small, 20) * slots
    }

    private var scrollBounds: (lo: Float, hi: Float, pin: Float) {
        let minimum = minScrollWidth ?? 28
        let maximum = maxScrollWidth ?? 224
        let pinned = pinnedScrollWidth ?? 36
        return (minimum.isInfinite ? 28 : (minimum.isNaN ? .nan : max(0, minimum)),
                maximum.isNaN ? .nan : max(0, maximum),
                pinned.isFinite ? max(0, pinned) : 36)
    }

    private func measuredWidth(_ item: StripTabItem<State>, kit k: Kit) -> Float {
        let bounds = scrollBounds
        if item.isPinned { return bounds.pin }
        let label = TextMeasure.measure(item.title, style: Self.titleFont(k)).x
        let points = label.isFinite ? max(0, label).rounded(.up) : 0
        let raw = Self.leadChrome(k) + points + trailingRoom(item, kit: k)
        return clampTabWidth(raw, minWidth: bounds.lo, maxWidth: bounds.hi)
    }

    private func assembleStrip(
        _ state: State,
        kit k: Kit,
        elevateDragged: Bool,
        collectLayer: Bool,
        layerOut: inout [El<State>]
    ) -> El<State> {
        let vertical = orientation == .vertical
        let dens = effectiveDensity
        let tabH = rowHeightValue ?? k.textSize(dens.height)
        var overflowMode = overflow ?? effectiveOverflow.scaled(k)
        if !vertical, let floorValue {
            overflowMode = overflowMode.withTitleFloor(floorValue, scale: k.textScale())
        }
        let (slots, source) = resolvedSlots()
        let count = slots.count
        let contentWidth = intrinsicTabs
        let banded = contentWidth && lazySource != nil && count > BAND_PAST
        let buildTab: (Int) -> StripTabItem<State>
        let widths: [Float]?
        if banded {
            // Unmounted items keep their previous measured width, falling back
            // to a representative slot until the viewport reaches them.
            let bounds = scrollBounds
            let strip = keyId
            widths = slots.map { slot in
                if slot.pinned { return bounds.pin }
                let known = Rune.layoutWith("\(strip)-tab-\(slot.id)") { $0[2] }
                let width = known.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 120
                return clampTabWidth(width, minWidth: bounds.lo, maxWidth: bounds.hi)
            }
            buildTab = source
        } else if contentWidth {
            // Measure and render with the same item, including a lazy builder
            // whose callback returns fields, handlers or other stateful views.
            let built = slots.indices.map(source)
            widths = built.map { measuredWidth($0, kit: k) }
            buildTab = { built[$0] }
        } else {
            widths = nil
            buildTab = source
        }
        let pinnedCount = slots.filter(\.pinned).count
        var workingDrag = dragStateValue

        let effectiveGap = gapOverride ?? 2.0

        // The breaks in strip order, each clamped to `0...count` (preserving input order for ties).
        let sortedBreaks: [TabBreak<State>] = breaksList
            .enumerated()
            .map { idx, b -> (Int, TabBreak<State>) in
                var copy = b
                copy.before = min(max(0, b.before), count)
                return (idx, copy)
            }
            .sorted { lhs, rhs in
                if lhs.1.before != rhs.1.before {
                    return lhs.1.before < rhs.1.before
                }
                return lhs.0 < rhs.0
            }
            .map(\.1)
        var broken = [Bool](repeating: false, count: count + 1)
        var room = [Float](repeating: 0.0, count: count + 1)
        for b in sortedBreaks {
            broken[b.before] = true
            room[b.before] += b.length + effectiveGap
        }
        // Group headers take room before their first tab too, and collapsed members none
        // (`PreparedGroups::prepare`, e56a8096b).
        let prepared = PreparedTabGroups<State>.prepare(groupsList, slots: slots, pinned: pinnedCount, gap: effectiveGap)
        for i in 0...count {
            room[i] += prepared.headerRoom[i]
        }
        let totalBreakRoom = room.reduce(0, +)
        let visibleUnpinned = (pinnedCount..<count).filter { !prepared.hidden[$0] }.count

        let incomingReserve = (workingDrag.activeIncomingPoint != nil || workingDrag.incomingIndex != nil) ? 1 : 0
        let minTabWidth: Float? = {
            switch overflowMode {
            case .scroll: return nil
            case .shrink(let minW, _): return minW
            case .shrinkThenScroll(let minW, _, _, _): return minW
            }
        }()
        let computedUnpinnedWidth: Float? = {
            let base: Float?
            if let avail = availableWidth {
                let trailingReserve = trailingEl != nil ? ((trailingWidthValue ?? k.iconSlot(.large, 28)) + effectiveGap) : 0.0
                let taken = trailingReserve + totalBreakRoom
                base = overflowMode.tabWidth(
                    available: avail - taken,
                    unpinnedCount: visibleUnpinned + incomingReserve,
                    pinnedCount: pinnedCount,
                    gap: effectiveGap
                )
            } else {
                base = nil
            }
            if !contentWidth, let locked = workingDrag.widthLock, locked > 0 {
                return minTabWidth.map { Float.maximum(locked, $0) } ?? locked
            }
            return base
        }()

        // A separator stands after tab `i` unless it or the next is active, hovered or dragged,
        // a break or a group header stands before tab `i + 1`, or either is collapsed away.
        let quiet: (String) -> Bool = { id in
            id == selectedId || id == workingDrag.hoveredId || id == workingDrag.draggingId || id == workingDrag.handedOffId
        }
        let separatorAfter: (Int) -> Bool = { i in
            !vertical && i + 1 < count && !prepared.hidden[i] && !prepared.hidden[i + 1]
                && !quiet(slots[i].id) && !quiet(slots[i + 1].id) && !broken[i + 1] && !prepared.starts[i + 1]
        }
        // Each tab's length along the strip with the gap after it: its width across (and the
        // separator after it), its row down.
        let safeComputed = computedUnpinnedWidth.flatMap { $0.isFinite ? $0 : nil }
        let tabW = safeComputed ?? Self.defaultTabWidth(overflowMode)
        let representative: Float
        if let widths {
            let shownWidths = widths.indices.compactMap { i -> Float? in
                !slots[i].pinned && !prepared.hidden[i] && widths[i].isFinite ? widths[i] : nil
            }
            let mean = shownWidths.isEmpty ? 120 : shownWidths.reduce(0, +) / Float(shownWidths.count)
            representative = clampTabWidth(mean, minWidth: scrollBounds.lo, maxWidth: scrollBounds.hi)
        } else {
            representative = tabW
        }
        let pinnedW = contentWidth ? scrollBounds.pin : overflowMode.pinnedTabWidth
        let tabWidth: Float? = vertical ? safeComputed : tabW
        let pitch: (Bool, Bool) -> Float = { pin, twoLine in
            vertical
                ? (twoLine ? k.textSize(TabStripBand.twoLineHeight) : tabH) + effectiveGap
                : (pin ? pinnedW : tabW) + effectiveGap
        }
        // A divider between fitted tabs paints in the existing gap. Giving
        // it another flex slot would make a fitted strip scroll on selection.
        // Preserve the wider pitches of Swift's overflow and lazy bands.
        let fittedDividers: Bool
        if let availableWidth, !vertical, !contentWidth {
            let unpinned = visibleUnpinned + incomingReserve
            let tabs = Float(unpinned) * tabW + Float(pinnedCount) * pinnedW
            let gaps = Float(max(0, unpinned + pinnedCount - 1)) * effectiveGap
            let tail = trailingEl == nil ? 0 : (trailingWidthValue ?? k.iconSlot(.large, 28)) + effectiveGap
            fittedDividers = tabs + gaps + totalBreakRoom + tail <= availableWidth.nextUp
        } else {
            fittedDividers = false
        }
        let pitches: [Float] = slots.indices.map { i in
            if prepared.hidden[i] { return 0 }
            if let widths { return widths[i] + effectiveGap }
            return pitch(slots[i].pinned, slots[i].twoLine) + (!fittedDividers && separatorAfter(i) ? Self.separatorWidth + effectiveGap : 0)
        }
        let groupLayout = prepared.layout(pitches: pitches, pinned: pinnedCount, broken: broken, gap: effectiveGap, tear: tearOutSpec)
        let listKey = "\(keyId)-list"
        let scrollKey = "\(keyId)-scroll"
        let viewport = (dragUpdate != nil || workingDrag.activeIncomingPoint != nil) ? TabAutoScroll.viewport(for: keyId) : nil
        let landing: Int?
        if let incomingPt = workingDrag.activeIncomingPoint {
            // An incoming placeholder consumes width. Hit-test the resting
            // geometry so that introducing that slot cannot move the target.
            var hitPitches = pitches
            if !vertical, !contentWidth, workingDrag.widthLock == nil, let availableWidth {
                let trail = trailingEl != nil ? ((trailingWidthValue ?? k.iconSlot(.large, 28)) + effectiveGap) : 0
                if let resting = overflowMode.tabWidth(available: availableWidth - trail - totalBreakRoom,
                    unpinnedCount: visibleUnpinned, pinnedCount: pinnedCount, gap: effectiveGap) {
                    for i in pinnedCount..<count where !prepared.hidden[i] { hitPitches[i] += resting - tabW }
                }
            }
            let slot = Self.incomingLandingSlot(pitches: hitPitches, room: room, pinned: pinnedCount, point: incomingPt, viewport: viewport, vertical: vertical)
            workingDrag.openGap(slot: slot, pitch: contentWidth ? representative + effectiveGap : pitch(false, false))
            landing = slot
        } else {
            landing = workingDrag.incomingSlot(count: count)
        }

        // Which tabs are built: past `BAND_PAST`, those near what the strip shows, and the ones a
        // gesture, a key or a menu is on wherever they are.
        let shown: [Bool]? = count > BAND_PAST ? {
            let along = vertical
                ? (tabH + effectiveGap) * TabStripBand.verticalStepRows
                : (representative + effectiveGap) * TabStripBand.horizontalStepTabs
            let fallback = vertical ? TabStripBand.verticalFallback : (availableWidth ?? TabStripBand.horizontalFallback)
            let band = TabStripBand.band(
                listKey: listKey,
                scrollKey: scrollKey,
                vertical: vertical,
                step: max(along, TabStripBand.minStep),
                fallback: fallback
            )
            return TabStripBand.built(
                slots: slots,
                pitches: pitches,
                room: room,
                band: band,
                active: selectedId,
                dragging: workingDrag.draggingIndex,
                landing: landing,
                draggingGroup: workingDrag.draggingGroupRange
            )
        }() : nil

        var stripChildren: [El<State>] = []
        stripChildren.reserveCapacity(min(count, BAND_PAST * 2) * 2 + sortedBreaks.count)
        // Where each built tab's element is in `stripChildren`.
        var atChild = [Int?](repeating: nil, count: count)
        // A run of tabs not built: where it starts, and its length along the strip.
        var run: (from: Int, len: Float)? = nil
        func space() {
            guard let (from, len) = run else { return }
            run = nil
            let spacer: El<State> = el().key("\(listKey)-unbuilt-\(from)").a11yHidden()
            // The list's own gap stands after it, as after a tab.
            stripChildren.append(
                vertical
                    ? spacer.wFull().h(max(0, len - effectiveGap))
                    : spacer.w(max(0, len - effectiveGap)).h(tabH)
            )
        }
        var breakCursor = 0
        func placeBreaks(upto: Int) {
            while breakCursor < sortedBreaks.count && sortedBreaks[breakCursor].before <= upto {
                let b = sortedBreaks[breakCursor]
                breakCursor += 1
                let shift = workingDrag.breakShift(
                    before: b.before,
                    vertical: vertical,
                    itemExtent: tabWidth ?? (vertical ? tabH + effectiveGap : 120.0)
                )
                var wrap: El<State> = el()
                    .key("\(listKey)-break-\(b.key)")
                    .motion(MotionTokens.REFLOW)
                    .offset(shift.x, shift.y)
                    .child(b.element)
                if vertical {
                    wrap = wrap.wFull()
                }
                stripChildren.append(wrap)
            }
        }
        // The group headers, each before its first tab (`place_groups`).
        var groupCursor = 0
        var groupGhostHeader: El<State>? = nil
        var groupGhostMembers: [El<State>] = []
        func placeGroups(upto: Int) {
            while groupCursor < prepared.groups.count && prepared.groups[groupCursor].range.lowerBound <= upto {
                let gi = groupCursor
                groupCursor += 1
                let built = buildGroupHeader(
                    prepared.groups[gi],
                    lane: groupLayout.lanes[gi],
                    vertical: vertical,
                    tabH: tabH,
                    listKey: listKey,
                    viewport: viewport,
                    drag: workingDrag,
                    itemExtent: tabWidth ?? (vertical ? tabH + effectiveGap : 120.0),
                    layered: collectLayer,
                    kit: k
                )
                if let ghost = built.ghostHeader {
                    groupGhostHeader = ghost
                }
                stripChildren.append(built.header)
            }
        }
        let barriers = (0...count).map { broken[$0] || prepared.boundaries[$0] }
        for i in 0..<count {
            if broken[i] || prepared.starts[i] {
                space()
                placeBreaks(upto: i)
                placeGroups(upto: i)
            }
            if prepared.hidden[i] {
                continue
            }
            if let shown, !shown[i] {
                run = (run?.from ?? i, (run?.len ?? 0) + pitches[i])
                continue
            }
            space()
            let item = buildTab(i)
            let lane = partitionBounds(index: i, count: count, pinned: pinnedCount,
                                       isPinned: item.isPinned, barriers: barriers)
            let width: Float? = vertical ? nil : (banded ? measuredWidth(item, kit: k)
                : (widths?[i] ?? (item.isPinned ? pinnedW : tabW)))
            let rowDensity = width.map { TabOverflow.densityFor($0 / k.textScale()) } ?? dens
            let owningGroup = prepared.tabGroup[i]
            atChild[i] = stripChildren.count
            let built = buildSingleTab(
                item: item,
                index: i,
                tabBarCount: count,
                partition: lane,
                pitch: (contentWidth ? width.map { $0 + effectiveGap } : nil) ?? pitches[i],
                pitches: pitches,
                listKey: listKey,
                viewport: viewport,
                dens: item.isPinned ? .iconOnly : (density ?? rowDensity),
                tabH: tabH,
                computedUnpinnedWidth: width,
                dragStateValue: workingDrag,
                elevateDragged: elevateDragged,
                layered: collectLayer,
                unit: groupLayout.tabUnit[i],
                inGroup: owningGroup != nil,
                groupAccent: owningGroup.flatMap { prepared.groups[$0].accent },
                kit: k
            )
            if let ghost = built.ghost {
                if workingDrag.tornGroupOffset != nil {
                    groupGhostMembers.append(ghost)
                } else {
                    layerOut.append(ghost)
                }
            }
            stripChildren.append(built.tab)
            if !contentWidth && separatorAfter(i) {
                // A separator inside a dragged or passed unit moves with it.
                let sepShift = groupLayout.tabUnit[i].map { workingDrag.unitShift($0, vertical: vertical) } ?? .zero
                var sep: El<State> = el()
                    .key("\(keyId)-sep-\(i)")
                    .w(Self.separatorWidth)
                    .h(tabH * 0.55)
                    .bg(k.c.borderMuted)
                if fittedDividers {
                    sep = sep.mx(-(effectiveGap + Self.separatorWidth) / 2)
                }
                if sepShift != .zero {
                    sep = sep.offset(sepShift.x, sepShift.y).animateLayout(reorderSpringValue)
                }
                stripChildren.append(sep)
            }
        }
        space()
        placeBreaks(upto: count)
        placeGroups(upto: count)
        // One floating ghost for a torn-out group: its header and visible members (`build_ghost`).
        if collectLayer, let header = groupGhostHeader, let offset = workingDrag.tornGroupOffset {
            layerOut.append(buildGroupGhost(header: header, members: groupGhostMembers, offset: offset, vertical: vertical, gap: effectiveGap, tabH: tabH, listKey: listKey, drag: workingDrag, kit: k))
        }
        // The incoming tab's place: an empty slot its own length, which the tab takes when it's
        // let go.
        if let slot = landing {
            let incomingPitch = workingDrag.incomingGap?.pitch ?? pitch(false, false)
            let place: El<State> = el().key("\(listKey)-incoming").a11yHidden()
            let sized = vertical ? place.wFull().h(incomingPitch) : place.w(max(0, incomingPitch - effectiveGap)).h(tabH)
            let child = (slot < count ? atChild[slot] : nil) ?? stripChildren.count
            stripChildren.insert(sized, at: child)
        }

        let listLabel = accessibleLabel ?? "Tabs"
        var track: El<State>
        if orientation == .horizontal {
            let list = row()
                .key(listKey)
                .role(.tabList)
                .label(listLabel)
                .focusGroup(true)
                .gap(effectiveGap)
                .itemsCenter()
                .children(stripChildren)
            track = row()
                .key(scrollKey)
                .grow(1)
                .minW(0)
                .itemsCenter()
                .h(tabH)
                .scrollX()
                .scrollXWheel(wheelScrollX)
                .scrollFade(.strength(overflowMode.fadeWidth).linear().fullAt(0.1))
                .scrollMargin(overflowMode.fadeWidth)
                .child(list)
        } else {
            let list = col()
                .key(listKey)
                .role(.tabList)
                .label(listLabel)
                .focusGroup(true)
                .wFull()
                .gap(effectiveGap)
                .children(stripChildren)
            track = col()
                .key(scrollKey)
                .wFull()
                .grow(1)
                .minH(0)
                .scroll()
                .scrollFade(.feather(overflowMode.fadeWidth))
                .scrollMargin(overflowMode.fadeWidth)
                .child(list.pb(overflowMode.fadeWidth))
        }

        if let viewport {
            track = track.drawnRectInto(viewport.rect).chainScrollOffset { viewport.position = $0 }
        }

        if orientation == .horizontal {
            if showChevrons {
                track = ScrollOverflow(scrollKey, track).fill(fillColor ?? k.c.layer01).build(k)
                    .grow(1).shrink(1).minW(0).h(tabH)
            }
            var strip: El<State> = row()
                .key(keyId)
                .wFull()
                .h(tabH + 6)
                .px(Self.horizontalInset)
                .gap(4)
                .itemsCenter()
                .bg(fillColor ?? k.c.layer01)
                .borderSides(bottom: 1.0, color: k.c.borderMuted)
            if let dragUpdate {
                strip = strip.onHover { s, inside, tx in
                    var widthChanged = false
                    dragUpdate(&s) { d in
                        let previousWidth = d.widthLock
                        if !inside { d.leave() }
                        widthChanged = (d.widthLock != previousWidth)
                    }
                    if !widthChanged { tx.liveOnly() }
                }
            }
            if let leadingEl { strip = strip.child(leadingEl) }
            strip = strip.child(track)
            if let trailingEl { strip = strip.child(trailingEl) }
            return strip
        } else {
            // It grows into the height it's given, so its scroll shows what fits (`grow(1).min_h(0)`).
            var strip: El<State> = col()
                .key(keyId)
                .wFull()
                .grow(1)
                .minH(0)
                .p(6)
                .gap(4)
                .bg(fillColor ?? k.c.layer01)
            if let leadingEl { strip = strip.child(leadingEl) }
            strip = strip.child(track)
            if let trailingEl { strip = strip.child(trailingEl) }
            return strip
        }
    }

    @inline(never)
    private func buildSingleTab(
        item: StripTabItem<State>,
        index: Int,
        tabBarCount: Int,
        partition: Range<Int>,
        pitch: Float,
        pitches: [Float],
        listKey: String,
        viewport: TabAutoScroll.Viewport?,
        dens: TabDensity,
        tabH: Float,
        computedUnpinnedWidth: Float?,
        dragStateValue: TabDragState,
        elevateDragged: Bool,
        layered: Bool,
        unit: Int? = nil,
        inGroup: Bool = false,
        groupAccent: Color? = nil,
        kit k: Kit
    ) -> (tab: El<State>, ghost: El<State>?) {
        let isSelected = (item.id == selectedId)
        let isHovered = (dragStateValue.hoveredId == item.id)
        let isDragged = (dragStateValue.draggingId == item.id)
        let isTorn = isDragged && dragStateValue.isTornOut
        let isHandedOff = (dragStateValue.handedOffId == item.id && dragStateValue.isHandedOffTearOut)
        // A member of the group a group drag lifts goes with its header (`tab.rs:group_lifted`).
        let groupLifted = inGroup && unit != nil && dragStateValue.draggingGroupUnit == unit
        let groupTorn = groupLifted && dragStateValue.tornOutGroup != nil
        let isEditing = item.editorEl != nil

        var tab = buildTabShell(
            item: item,
            index: index,
            tabBarCount: tabBarCount,
            tabH: tabH,
            computedUnpinnedWidth: computedUnpinnedWidth,
            isSelected: isSelected || isDragged || groupLifted,
            isHovered: isHovered,
            isEditing: isEditing,
            kit: k
        )
        tab = appendTabContent(
            to: tab,
            item: item,
            dens: dens,
            tabH: tabH,
            computedUnpinnedWidth: computedUnpinnedWidth,
            isSelected: isSelected || isDragged,
            isEditing: isEditing,
            kit: k
        )
        tab = attachTabHelp(tab, item: item, density: dens, width: computedUnpinnedWidth, kit: k)
        if let groupAccent {
            // The owning group's tint along the tab: bottom edge across, leading edge down.
            let bar: El<State> = orientation == .vertical
                ? el().key("group-accent").pin(top: 4, right: nil, bottom: 4, left: 0).w(2).rounded(1).bg(groupAccent).a11yHidden()
                : el().key("group-accent").pin(top: nil, right: 4, bottom: 0, left: 4).h(2).rounded(1).bg(groupAccent).a11yHidden()
            tab = tab.child(bar)
        }
        let pillSnapshot: El<State>? = ((isTorn || groupTorn) && layered && !isHandedOff && !(groupTorn && dragStateValue.handedOff)) ? tab : nil
        if !item.isDisabled && !isEditing {
            tab = attachTabHandlers(
                to: tab,
                item: item,
                index: index,
                tabBarCount: tabBarCount,
                partition: partition,
                pitch: pitch,
                pitches: pitches,
                viewport: viewport,
                computedUnpinnedWidth: computedUnpinnedWidth,
                isSelected: isSelected,
                kit: k
            )
        }
        return applyTabDragAndDecoration(
            to: tab,
            pillSnapshot: pillSnapshot,
            item: item,
            index: index,
            listKey: listKey,
            tabH: tabH,
            dens: dens,
            computedUnpinnedWidth: computedUnpinnedWidth,
            dragStateValue: dragStateValue,
            isDragged: isDragged,
            isTorn: isTorn,
            isHandedOff: isHandedOff,
            elevateDragged: elevateDragged,
            layered: layered,
            unit: unit,
            groupLifted: groupLifted,
            groupTorn: groupTorn,
            kit: k
        )
    }

    private static func tabWord(_ word: String, default defaultWord: String, label: RuneLabel) -> String {
        word == defaultWord ? RuneLabels.shared.label(for: label) : word
    }

    private static func statusWords(_ words: TabWords, _ status: TabItemStatus) -> String {
        let defaults = TabWords.default
        switch status {
        case .none: return ""
        case .busy, .spinner: return tabWord(words.busy, default: defaults.busy, label: .working)
        case .attention, .dirty: return tabWord(words.attention, default: defaults.attention, label: .needsAttention)
        case .failed: return tabWord(words.failed, default: defaults.failed, label: .failed)
        case .unread, .dot: return tabWord(words.unread, default: defaults.unread, label: .unread)
        case .badge(_, let tone):
            switch tone {
            case .danger: return tabWord(words.failed, default: defaults.failed, label: .failed)
            case .warning: return tabWord(words.attention, default: defaults.attention, label: .needsAttention)
            case .info, .neutral, .success, .accent: return tabWord(words.unread, default: defaults.unread, label: .unread)
            }
        }
    }

    private func titleHides(
        _ item: StripTabItem<State>, density: TabDensity, width: Float?, kit k: Kit
    ) -> Bool {
        guard item.editorEl == nil else { return false }
        if item.isPinned || density == .iconOnly { return true }
        let hasSlot = (item.isClosable && onCloseFn != nil) || hasStatus(item)
        guard orientation == .horizontal, density == .compact, hasSlot else { return false }
        return !intrinsicTabs || width.map { $0 <= Self.leadChrome(k) + trailingRoom(item, kit: k) } == true
    }

    private func attachTabHelp(
        _ tab: El<State>, item: StripTabItem<State>, density: TabDensity, width: Float?, kit k: Kit
    ) -> El<State> {
        if let help = item.helpText { return help.isEmpty ? tab : tab.help(help) }
        let detail = item.helpDetailText.flatMap { $0.isEmpty ? nil : $0 }
        guard autoHelp, item.editorEl == nil, !item.title.isEmpty else {
            return detail.map { tab.help($0) } ?? tab
        }
        if titleHides(item, density: density, width: width, kit: k) {
            var shown = tab.help(item.title)
            if let detail { shown = shown.helpRow(detail) }
            return shown
        }
        var path = "\(keyId)-title-wrap-\(item.id)"
        if item.subtitle?.isEmpty == false { path = "\(keyId)-lines-\(item.id)/" + path }
        return tab.helpWhenDescendantTruncated(path, item.title, detail)
    }

    @inline(never)
    private func buildTabShell(
        item: StripTabItem<State>,
        index: Int,
        tabBarCount: Int,
        tabH: Float,
        computedUnpinnedWidth: Float?,
        isSelected: Bool,
        isHovered: Bool,
        isEditing: Bool,
        kit k: Kit
    ) -> El<State> {
        // A marked tab (its context menu open) keeps the hover wash (`item.marked => c.hover`).
        let bg: Color = (isSelected || isEditing) ? k.c.surfaceRaised : ((isHovered || item.isMarked) ? k.c.surfaceHover : .transparent)
        let statusDesc = Self.statusWords(wordsValue, item.status)
        let rowH = (orientation == .vertical && item.subtitle != nil) ? k.textSize(TabStripBand.twoLineHeight) : tabH
        var tab: El<State> = row()
            .key("\(keyId)-tab-\(item.id)")
            .role(.tab)
            .label(item.title)
            .hoverGroupFocus()
            .selected(isSelected ? "true" : "false")
            .itemSelected(isSelected)
            .disabled(item.isDisabled)
            .positionInSet(index + 1, size: tabBarCount)
            .h(rowH)
            .px(intrinsicTabs ? 6 : (item.isPinned ? 8 : 10))
            .gap(6)
            .itemsCenter()
            .rounded(StripTabItem<State>.cornerRadius)
            .bg(bg)
            .clip(true)
            // The keyboard ring goes on the pill, inside it: the strip scrolls and would clip a ring
            // drawn outside, and a vertical slot reaches into the gaps (`tabs.css`, opencode#64909).
            .focusRing(2.0, offset: -2.0, k.c.borderFocus)

        if !statusDesc.isEmpty {
            tab = tab.description(statusDesc)
        }

        if orientation == .horizontal {
            // Every horizontal tab has a fixed width (`width: Some(tab_w)`): the strip's share, else
            // the overflow's `max_width`, so the band's pitches are what it draws.
            if item.isPinned {
                tab = tab.w(computedUnpinnedWidth ?? effectiveOverflow.pinnedTabWidth).center()
            } else {
                tab = tab.w(computedUnpinnedWidth ?? Self.defaultTabWidth(effectiveOverflow))
            }
        } else {
            tab = tab.wFull()
            // The vertical row as drawn: what a hover card or overlay beside the tab anchors to
            // (`tab.rs:t-{id}-pill`, #1430).
            tab = tab.child(
                el()
                    .key("t-\(item.id)-pill")
                    .pin(top: 0, right: 0, bottom: nil, left: 0)
                    .h(rowH)
                    .a11yHidden()
            )
        }

        if item.pulseSequence > 0 && !isSelected {
            let beats = [Beat(at: 0, opacity: 0), Beat(at: 0.18, opacity: 1, easing: .easeOut),
                         Beat(at: 0.9, opacity: 0, easing: .easeOut)]
            tab = tab.child(el().key("pulse-\(item.pulseSequence)").pin(top: 0, right: 0, bottom: 0, left: 0)
                .rounded(6).border(1, k.c.borderStrong).sequence(MotionSequence(frames: beats))
                .motionIntent(.pulse).a11yHidden())
        }
        if item.isPulsing {
            tab = tab.border(1.5, k.c.borderFocus)
        } else if isSelected {
            tab = tab.border(1.0, k.c.borderMuted)
        }
        return tab
    }

    @inline(never)
    private func buildTabLeadingAccessory(
        item: StripTabItem<State>,
        tabH: Float,
        isSelected: Bool,
        kit k: Kit
    ) -> El<State>? {
        let side = k.textSize(16)
        if let avatar = item.avatarEl {
            return row().key("\(keyId)-avatar-\(item.id)")
                .size(side, side)
                .center()
                .a11yHidden()
                .child(avatar)
        }
        if let svg = item.iconSvg {
            return el().w(intrinsicTabs ? side : k.iconSlot(.small, 20)).h(tabH).center().a11yHidden()
                .child(Rune.icon(svg, size: k.textSize(14)).color(isSelected ? k.c.iconBase : k.c.iconMuted))
        }
        return intrinsicTabs ? el().size(side, side).a11yHidden() : nil
    }

    @inline(never)
    private func buildTabTitleOrEditor(
        item: StripTabItem<State>,
        dens: TabDensity,
        isSelected: Bool,
        iconOnly: Bool,
        width: Float?,
        fg: Color,
        kit k: Kit
    ) -> El<State>? {
        if let editor = item.editorEl {
            return row().key("\(keyId)-editor-\(item.id)")
                .grow(1)
                .minW(0)
                .child(editor)
        }
        guard !iconOnly else { return nil }
        // `text-[13px] font-medium` with zero tracking so long titles match OpenCode (`tab-nav.tsx`).
        let titleFont = Self.titleFont(k)

        let fade = k.textSize(StripTabItem<State>.titleFade)
        let emphasized = isSelected || item.isMarked || hasStatus(item)
        let compact = titleHides(item, density: dens, width: width, kit: k)
        // The strip owns the trailing edge. Isolate the title text so its
        // first strong character cannot move the fade over the leading icon.
        let titleBytes = 0..<item.title.utf8.count
        let label: El<State> = text(item.title)
            .isolate(titleBytes, .auto)
            .key("\(keyId)-title-\(item.id)")
            .font(titleFont)
            .color(fg)
            .grow(1)
            .shrink()
            .a11yHidden()

        let titleRow: El<State>
        if compact && emphasized {
            titleRow = row()
                .key("\(keyId)-title-wrap-\(item.id)")
                .grow(1)
                .shrink()
                .minW(0)
                .a11yHidden()
                .child(label.truncateFadeWidth(0.0).opacity(0.0))
        } else if intrinsicTabs {
            let rest = label.truncateFadeWidth(fade / max(1, titleFont.size))
            titleRow = row().key("\(keyId)-title-wrap-\(item.id)")
                .grow(1).shrink().minW(0)
                .mr(compact ? 4 : trailingRoom(item, kit: k))
                .a11yHidden().child(compact ? rest.groupOpacity(1, 0) : rest)
        } else if emphasized {
            titleRow = row()
                .key("\(keyId)-title-wrap-\(item.id)")
                .grow(1)
                .shrink()
                .minW(0)
                .a11yHidden()
                .clipFadeXLinear(0, fade)
                .child(label.truncateFadeWidth(0.0))
        } else {
            let restFade = fade / max(1.0, titleFont.size)
            let restLabel = label
                .truncateFadeWidth(restFade)
                .groupOpacity(1.0, 0.0)
            if compact {
                titleRow = row()
                    .key("\(keyId)-title-wrap-\(item.id)")
                    .grow(1)
                    .shrink()
                    .minW(0)
                    .a11yHidden()
                    .child(restLabel)
            } else {
                let rest: El<State> = row()
                    .key("\(keyId)-title-rest-\(item.id)")
                    .grow(1)
                    .shrink()
                    .minW(0)
                    .child(restLabel)
                let hoveredLabel: El<State> = text(item.title)
                    .isolate(titleBytes, .auto)
                    .key("\(keyId)-title-hovered-label-\(item.id)")
                    .font(titleFont)
                    .color(fg)
                    .grow(1)
                    .shrink()
                    .a11yHidden()
                    .truncateFadeWidth(0.0)
                let hovered: El<State> = row()
                    .key("\(keyId)-title-hovered-\(item.id)")
                    .pin(top: 0, right: 0, bottom: 0, left: 0)
                    .clipFadeXLinear(0, fade)
                    .groupOpacity(0.0, 1.0)
                    .child(hoveredLabel)
                titleRow = row()
                    .key("\(keyId)-title-wrap-\(item.id)")
                    .grow(1)
                    .shrink()
                    .minW(0)
                    .a11yHidden()
                    .child(rest)
                    .child(hovered)
            }
        }

        if let sub = item.subtitle, !sub.isEmpty {
            var subtitle: El<State> = text(sub).key("subtitle").font(k.ty.small)
                .isolate(0..<sub.utf8.count, .auto)
                .color(k.c.textFaint).truncateFadeWidth(fade / max(1, k.ty.small.size))
            if autoHelp && item.helpText == nil { subtitle = subtitle.helpWhenTruncated(sub) }
            return col().key("\(keyId)-lines-\(item.id)").grow(1).minW(0).a11yHidden()
                .child(titleRow).child(subtitle)
        }
        return titleRow
    }

    @inline(never)
    private func buildTabStatusMark(item: StripTabItem<State>, kit k: Kit) -> El<State>? {
        switch item.status {
        case .none:
            if let badgeText = item.badgeText, !badgeText.isEmpty {
                return k.badge(badgeText, tone: .neutral).key("\(keyId)-status-\(item.id)").a11yHidden()
            }
            return nil
        case .attention, .unread, .failed:
            let tint = item.status == .attention ? k.c.warning.fg
                : (item.status == .failed ? k.c.danger.fg : k.c.textAccent)
            return el().key("\(keyId)-status-\(item.id)").size(7, 7).rounded(3.5).bg(tint).a11yHidden()
        case .dirty:
            return el().key("\(keyId)-status-\(item.id)").w(StripTabItem<State>.dotSize).h(StripTabItem<State>.dotSize).rounded(3.5).bg(k.c.textAccent).a11yHidden()
        case .dot(let col):
            return el().key("\(keyId)-status-\(item.id)").w(StripTabItem<State>.dotSize).h(StripTabItem<State>.dotSize).rounded(3.5).bg(col).a11yHidden()
        case .badge(let label, let tone):
            return k.badge(label, tone: tone).key("\(keyId)-status-\(item.id)").a11yHidden()
        case .busy, .spinner:
            return (busyIndicatorFn?(k) ?? Spinner<State>().size(12)
                .essential(essentialBusyMotion).build(k, key: "\(keyId)-spin-\(item.id)")).a11yHidden()
        }
    }

    @inline(never)
    private func appendTabContent(
        to initialTab: El<State>,
        item: StripTabItem<State>,
        dens: TabDensity,
        tabH: Float,
        computedUnpinnedWidth: Float?,
        isSelected: Bool,
        isEditing: Bool,
        kit k: Kit
    ) -> El<State> {
        var tab = initialTab
        let fg: Color = item.isDisabled ? k.c.textFaint : (isSelected ? k.c.textBase : k.c.textMuted)
        let iconOnly = item.isPinned || (dens == .iconOnly)
        let closable = item.isClosable && !item.isPinned && (!iconOnly || isSelected) && !item.isDisabled && !isEditing && onCloseFn != nil
        let touch = hoverNoneValue && closable && !iconOnly

        if let leading = buildTabLeadingAccessory(item: item, tabH: tabH, isSelected: isSelected, kit: k) {
            tab = tab.child(leading)
        }
        if let mid = buildTabTitleOrEditor(item: item, dens: dens, isSelected: isSelected, iconOnly: iconOnly, width: computedUnpinnedWidth, fg: fg, kit: k) {
            tab = tab.child(mid)
        }
        let side = k.iconSlot(.small, 20)
        if let statusMark = buildTabStatusMark(item: item, kit: k) {
            if intrinsicTabs && !iconOnly {
                let status: El<State> = row().key("status").size(side, side).center()
                    .pin(top: (tabH - side) / 2, right: 4 + (touch ? side : 0))
                    .a11yHidden().child(statusMark)
                tab = tab.child(closable && !touch ? status.groupOpacity(1, 0) : status)
            } else {
                tab = tab.child(statusMark)
            }
        }
        if closable, let onCloseFn {
            if closeTabStopValue {
                // The Swift opt-in also exposes the close control to arrows.
                // Nested buttons are independent stops in a roving group.
                let origin = "\(keyId)-tab-\(item.id)"
                let target = "\(keyId)-close-\(item.id)"
                let vertical = orientation == .vertical
                tab = tab.chainOnKey { _, event, tx in
                    guard event.mods == .none else { return false }
                    let next: Key = vertical ? .arrowDown : (tx.keyDirection() == .rtl ? .arrowLeft : .arrowRight)
                    let previous: Key = vertical ? .arrowUp : (tx.keyDirection() == .rtl ? .arrowRight : .arrowLeft)
                    if tx.focused() == origin, event.key == next {
                        tx.focus(target, ring: true)
                        return true
                    }
                    if tx.focused() == target, event.key == previous {
                        tx.focus(origin, ring: true)
                        return true
                    }
                    return false
                }
            }
            let closeLock = (orientation == .horizontal && !intrinsicTabs) ? computedUnpinnedWidth : nil
            let close = buildTabCloseButton(item: item, touch: touch, closeLock: closeLock, onCloseFn: onCloseFn, kit: k)
            if iconOnly {
                tab = tab.child(el().pin(top: 0, right: 0, bottom: 0, left: 0).center().child(close))
            } else if intrinsicTabs {
                tab = tab.child(close.pin(top: (tabH - side) / 2, right: 4).size(side, side))
            } else {
                tab = tab.child(close)
            }
        }
        return tab
    }

    @inline(never)
    private func buildTabCloseButton(
        item: StripTabItem<State>,
        touch: Bool,
        closeLock: Float?,
        onCloseFn: @escaping (inout State, String, inout Tx) -> Void,
        kit k: Kit
    ) -> El<State> {
        let idCopy = item.id
        let closeLabel = Self.tabWord(wordsValue.close, default: TabWords.default.close, label: .closeTab)
        let dragUpdate = self.dragUpdate
        var closeBtn = k.iconButton(
            key: "\(keyId)-close-\(item.id)",
            svg: closeIconSvg ?? k.glyph.close,
            label: closeLabel,
            size: .sm,
            variant: .ghost
        ) { s, tx in
            if let dragUpdate, let closeLock, closeLock > 0 {
                dragUpdate(&s) { $0.lockWidthForClose(closeLock) }
            }
            onCloseFn(&s, idCopy, &tx)
        }
        if !closeTabStopValue {
            closeBtn = closeBtn.focusable(false).noFocusRing()
        }
        if !touch {
            closeBtn = closeBtn.groupOpacity(0.0, 1.0)
        }
        return closeBtn
    }

    @inline(never)
    private func attachTabHandlers(
        to initialTab: El<State>,
        item: StripTabItem<State>,
        index: Int,
        tabBarCount: Int,
        partition: Range<Int>,
        pitch: Float,
        pitches: [Float],
        viewport: TabAutoScroll.Viewport?,
        computedUnpinnedWidth: Float?,
        isSelected: Bool,
        kit k: Kit
    ) -> El<State> {
        var tab = initialTab
        let idCopy = item.id
        let selectEarly = selectOnDragStartOverride ?? true
        let dragUpdate = self.dragUpdate

        if !isSelected {
            tab = tab.hover(k.c.surfaceHover)
        }
        tab = tab.focusable()

        if item.isClosable && !item.isPinned, let onCloseFn {
            let closeLock = (orientation == .horizontal && !intrinsicTabs) ? computedUnpinnedWidth : nil
            tab = tab.onMiddlePress { s, tx in
                if let dragUpdate, let closeLock, closeLock > 0 {
                    dragUpdate(&s) { $0.lockWidthForClose(closeLock) }
                }
                onCloseFn(&s, idCopy, &tx)
            }
        }

        if dragUpdate != nil || onHoverFn != nil {
            let onHover = onHoverFn
            tab = tab.onHover { s, inside, tx in
                if let dragUpdate {
                    dragUpdate(&s) { d in
                        if inside {
                            d.setHovered(idCopy)
                        } else if d.hoveredId == idCopy {
                            d.setHovered(nil)
                        }
                    }
                }
                if let onHover {
                    onHover(&s, idCopy, inside, &tx)
                } else {
                    tx.liveOnly()
                }
            }
        }

        if item.isWindowDrag {
            return tab.windowDrag()
        }

        if let onSelectFn {
            let scroll = "\(keyId)-scroll"
            let key = "\(keyId)-tab-\(idCopy)"
            tab = tab.onClick { s, tx in
                var swallowed = false
                if let dragUpdate {
                    dragUpdate(&s) { d in
                        if d.swallowNextClick {
                            d.swallowNextClick = false
                            swallowed = true
                        }
                    }
                }
                if swallowed {
                    tx.liveOnly()
                    return
                }
                onSelectFn(&s, idCopy, &tx)
                tx.scrollIntoViewIn(scroll, key)
            }
        }
        if let onDoubleClickFn {
            tab = tab.onDoubleClick { s, tx in
                onDoubleClickFn(&s, idCopy, &tx)
            }
        }

        if item.isDragOut {
            return selectEarly && onSelectFn != nil ? tab.pressOnDown() : tab
        }
        if let dragUpdate {
            tab = tab.onPointerDown { s, press, tx in
                guard press.button == .primary else { return }
                dragUpdate(&s) { d in
                    d.press(
                        id: idCopy,
                        index: index,
                        at: press.window,
                        scrollOffset: viewport?.offset(vertical: orientation == .vertical) ?? 0,
                        grab: press.local
                    )
                }
                if selectEarly, let onSelectFn {
                    if isSelected {
                        tx.liveOnly()
                    } else {
                        onSelectFn(&s, idCopy, &tx)
                        tx.scrollIntoViewIn("\(keyId)-scroll", "\(keyId)-tab-\(idCopy)")
                    }
                }
            }
        }

        if let dragUpdate {
            let isPin = item.isPinned
            let vertical = orientation == .vertical
            let scrollKey = "\(keyId)-scroll"
            let tearSpec = tearOutSpec
            let onReorder = onReorderFn
            let onTear = onTearOutFn
            let onTearMove = onTearMoveFn
            tab = tab
                .onDrag { s, drag, tx in
                    switch drag.phase {
                    case .down:
                        tx.liveOnly()
                        return
                    case .up:
                        let cancelled = drag.isCancelled
                        var wasClick = false
                        var torn = false
                        var finalOffset: Vec2 = .zero
                        var reorder: TabReorder? = nil
                        dragUpdate(&s) { d in
                            d.noteTravel(drag.delta)
                            if cancelled {
                                d.cancel()
                                return
                            }
                            let inside = drag.local.x >= 0 && drag.local.x <= drag.size.x
                                && drag.local.y >= 0 && drag.local.y <= drag.size.y
                            if case .pressing = d.phase {
                                wasClick = true
                            }
                            let crossedSlop = d.pastSlop
                            torn = d.isTornOut || d.isHandedOffTearOut
                            finalOffset = d.tearOffset
                            reorder = d.release()
                            d.swallowNextClick = inside && !crossedSlop && (selectEarly || !wasClick)
                        }
                        if cancelled {
                            tx.animated()
                            return
                        }
                        if wasClick {
                            tx.liveOnly()
                        } else {
                            tx.animated()
                        }
                        if let reorder {
                            dragUpdate(&s) { $0.dropping = reorder }
                            onReorder?(&s, reorder, &tx)
                            dragUpdate(&s) { $0.dropping = nil }
                        }
                        if torn {
                            onTear?(&s, TabTearOut(
                                id: idCopy,
                                index: index,
                                windowPoint: drag.window,
                                offset: finalOffset,
                                screenPoint: drag.screen
                            ), &tx)
                        }
                        return
                    case .move:
                        dragUpdate(&s) { $0.noteTravel(drag.delta) }
                        guard onReorder != nil || tearSpec != nil else {
                            tx.liveOnly()
                            return
                        }
                    }
                    var isCurrentlyDragging = false
                    var wasTorn = false
                    var nowTorn = false
                    var outcome: TabDragState.DragOutcome = .none
                    var grab: Vec2 = .zero
                    dragUpdate(&s) { d in
                        isCurrentlyDragging = d.isDragging
                        wasTorn = d.isTornOut || d.isHandedOffTearOut
                    }
                    if isCurrentlyDragging {
                        viewport?.step(at: drag.window, vertical: vertical, key: scrollKey, tx: &tx)
                    }
                    dragUpdate(&s) { d in
                        outcome = d.follow(
                            to: drag.window,
                            orientation: orientation,
                            pitches: pitches,
                            tabSize: pitch,
                            count: tabBarCount,
                            tearOut: tearSpec,
                            isPinned: isPin,
                            scrollOffset: viewport?.offset(vertical: vertical) ?? 0,
                            partition: partition
                        )
                        isCurrentlyDragging = d.isDragging
                        nowTorn = d.isTornOut || d.isHandedOffTearOut
                        grab = d.grabPoint
                    }
                    if isCurrentlyDragging || nowTorn || wasTorn {
                        tx.animated()
                    }
                    switch outcome {
                    case .tornOut:
                        onTearMove?(&s, TabTearMove(
                            id: idCopy,
                            index: index,
                            windowPoint: drag.window,
                            insideStrip: false,
                            grab: grab,
                            screenPoint: drag.screen
                        ), &tx)
                    case .tearMoved(var move):
                        move.screenPoint = drag.screen
                        onTearMove?(&s, move, &tx)
                    case .moved, .none:
                        break
                    }
                }
        }
        return tab
    }

    @inline(never)
    private func applyTabDragAndDecoration(
        to initialTab: El<State>,
        pillSnapshot: El<State>?,
        item: StripTabItem<State>,
        index: Int,
        listKey: String,
        tabH: Float,
        dens: TabDensity,
        computedUnpinnedWidth: Float?,
        dragStateValue: TabDragState,
        isDragged: Bool,
        isTorn: Bool,
        isHandedOff: Bool,
        elevateDragged: Bool,
        layered: Bool,
        unit: Int? = nil,
        groupLifted: Bool = false,
        groupTorn: Bool = false,
        kit k: Kit
    ) -> (tab: El<State>, ghost: El<State>?) {
        var tab = initialTab
        var ghost: El<State>? = nil
        let vertical = orientation == .vertical

        // Lifted off the strip: a touch larger, floating (`tab.rs:lift`).
        func lift(_ e: El<State>) -> El<State> {
            k.elevate(
                e.rounded(StripTabItem<State>.cornerRadius)
                    .scale(1.03)
                    .scaleMotion(MotionTokens.MORPH)
                    .motionIntent(.overshoot),
                k.elevation.floating
            )
        }

        if groupLifted, let unit {
            // Lifted with its group: the header's travel, or the group's tear-out offset.
            let shift = dragStateValue.unitShift(unit, vertical: vertical)
            if groupTorn {
                let tabHeight: Float = (vertical && item.subtitle != nil) ? k.textSize(TabStripBand.twoLineHeight) : tabH
                if dragStateValue.handedOff {
                    tab = tab.opacity(0.0).opacityMotion(Anim<Float>.instant).motionIntent(.cut)
                } else if layered, let pill = pillSnapshot {
                    // Its copy rides in the group's one ghost (`gm-{id}`, `build_ghost`).
                    let w = computedUnpinnedWidth ?? dragStateValue.liftedRect?.width ?? 224.0
                    ghost = el().key("gm-\(item.id)").size(w, tabHeight).child(pill).a11yHidden()
                    tab = tab.opacity(0.0).opacityMotion(Anim<Float>.instant).offset(0, 0).motionIntent(.cut)
                } else {
                    tab = lift(tab.offset(shift.x, shift.y).raise().offsetMotion(.instant))
                }
            } else {
                tab = tab.offset(shift.x, shift.y).raise().offsetMotion(.instant)
                if elevateDragged {
                    tab = tab.z(20).shadows(k.shadowLayers(k.elevation.raised))
                }
            }
        } else if isTorn || isHandedOff {
            let tabHeight: Float = (vertical && item.subtitle != nil) ? k.textSize(TabStripBand.twoLineHeight) : tabH
            if isTorn && layered && !isHandedOff, let pill = pillSnapshot {
                let w = computedUnpinnedWidth ?? dragStateValue.liftedRect?.width ?? 224.0
                let floatEl: El<State> = el()
                    .key("\(listKey)-ghost")
                    .size(w, tabHeight)
                    .child(pill.key("\(listKey)-ghost-pill"))
                    .a11yHidden()
                    .anchored("\(listKey)-anchor", side: .bottom, align: .start, gap: -tabHeight)
                    .offset(dragStateValue.tearOffset.x, dragStateValue.tearOffset.y)
                    .offsetMotion(.instant)
                ghost = lift(floatEl)
            }
            if isTorn, let dragUpdate {
                let anchor: El<State> = el()
                    .key("\(listKey)-anchor")
                    .pin(top: 0, right: 0, bottom: nil, left: 0)
                    .h(tabHeight)
                    .a11yHidden()
                    .onLayoutTx { s, r, tx in
                        if r.count >= 4 {
                            dragUpdate(&s) { $0.reportLiftedRect(MotionRect.fromXYWH(r[0], r[1], r[2], r[3])) }
                        }
                        tx.liveOnly()
                    }
                tab = tab.child(anchor)
            }
            if isHandedOff {
                // Its own window shows it now under the pointer: strip hides it while keeping the gesture.
                tab = tab.opacity(0.0).opacityMotion(Anim<Float>.instant).motionIntent(.cut)
            } else if ghost != nil {
                // The floating ghost flies in `layer`; the tab itself waits unseen in place.
                tab = tab.opacity(0.0).opacityMotion(Anim<Float>.instant).offset(0, 0).motionIntent(.cut)
            } else {
                tab = lift(
                    tab.offset(dragStateValue.tearOffset.x, dragStateValue.tearOffset.y)
                        .raise()
                        .offsetMotion(.instant)
                )
            }
        } else if isDragged {
            if case .dragging(_, _, _, let offset) = dragStateValue.phase {
                tab = orientation == .horizontal
                    ? tab.offset(offset, 0)
                    : tab.offset(0, offset)
                tab = tab.raise().offsetMotion(.instant)
            }
            if elevateDragged {
                tab = tab.z(20).shadows(k.shadowLayers(k.elevation.raised))
            }
        } else if dragStateValue.isGroupDragging {
            // Passed units step aside as one; pinned tabs (no unit) stay.
            if let unit {
                let shift = dragStateValue.unitShift(unit, vertical: vertical)
                if shift != .zero {
                    tab = tab.offset(shift.x, shift.y).animateLayout(reorderSpringValue)
                }
            }
        } else if dragStateValue.isDragging || dragStateValue.isTornOut || dragStateValue.isHandedOffTearOut {
            let shift = dragStateValue.shift(forIndex: index, itemExtent: dragStateValue.draggedPitch ?? computedUnpinnedWidth ?? 120.0)
            if shift != 0 {
                tab = orientation == .horizontal
                    ? tab.offset(shift, 0).animateLayout(reorderSpringValue)
                    : tab.offset(0, shift).animateLayout(reorderSpringValue)
            }
        }

        if let matchedPrefixValue {
            tab = tab.matched("\(matchedPrefixValue)-\(item.id)", spring: reorderSpringValue)
        }
        if let wrap = item.decorateFn {
            tab = wrap(tab, dens)
        }
        return (tab.role(.tab), ghost)
    }
}

// MARK: - Tab-group headers and ghosts (`rune_kit::shell::tab_strip::group`, upstream e56a8096b)

extension TabStrip {
    /// Builds a group header wrapper (keyed `g-{id}`) and, while its group is torn out of a
    /// layered strip, a copy of the header for the floating ghost (`group::build_header`).
    fileprivate func buildGroupHeader(
        _ g: TabGroup<State>,
        lane: TabGroupLane,
        vertical: Bool,
        tabH: Float,
        listKey: String,
        viewport: TabAutoScroll.Viewport?,
        drag: TabDragState,
        itemExtent: Float,
        layered: Bool,
        kit k: Kit
    ) -> (header: El<State>, ghostHeader: El<State>?) {
        let unit = lane.unitIndex
        let lifted = drag.draggingGroupUnit == unit
        let torn = lifted && drag.tornOutGroup != nil
        let shift = drag.headerShift(groupUnit: unit, groupStart: g.range.lowerBound, vertical: vertical, itemExtent: drag.draggedPitch ?? itemExtent)
        let pressing: Bool = {
            if case .pressing = drag.phase { return true }
            return false
        }()
        let reordering = drag.isGapOpen || drag.groupReorderingOrPressed || drag.isDragging || pressing
        let ghostHeader: El<State>? = (torn && layered && !drag.handedOff) ? g.header : nil

        var wrap: El<State> = vertical
            ? el().key("g-\(g.id)").wFull()
            : row().key("g-\(g.id)").h(tabH).itemsCenter()
        wrap = wrap
            .motion(reordering ? reorderSpringValue : MotionTokens.REFLOW)
            .offset(shift.x, shift.y)
            .child(g.header)

        if torn, let dragUpdate {
            // The header's place: the floating ghost's anchor, and where it reports its rect.
            let place: El<State> = el()
                .key("\(listKey)-anchor")
                .pin(top: 0, right: 0, bottom: nil, left: 0)
                .h(vertical ? g.headerLength : tabH)
                .a11yHidden()
                .onLayoutTx { s, r, tx in
                    if r.count >= 4 {
                        dragUpdate(&s) { $0.reportLiftedRect(MotionRect.fromXYWH(r[0], r[1], r[2], r[3])) }
                    }
                    tx.liveOnly()
                }
            wrap = wrap.child(place)
        }
        if lifted {
            wrap = wrap.raise().offsetMotion(.instant)
        }
        if torn && drag.handedOff {
            wrap = wrap.opacity(0.0).opacityMotion(Anim<Float>.instant).motionIntent(.cut)
        } else if ghostHeader != nil {
            wrap = wrap.opacity(0.0).opacityMotion(Anim<Float>.instant).offset(0, 0).motionIntent(.cut)
        } else if torn {
            wrap = k.elevate(
                wrap.scale(1.03).scaleMotion(MotionTokens.MORPH).motionIntent(.overshoot),
                k.elevation.floating
            )
        }
        wrap = attachGroupHandlers(to: wrap, lane: lane, vertical: vertical, viewport: viewport)
        if let f = g.wrap {
            wrap = f(wrap)
        }
        return (wrap, ghostHeader)
    }

    /// The single floating ghost for a torn-out group in a layered strip: its header chip plus
    /// any visible member tab pills, anchored over the header's place and following the pointer
    /// (`group::build_ghost`).
    fileprivate func buildGroupGhost(
        header: El<State>,
        members: [El<State>],
        offset: Vec2,
        vertical: Bool,
        gap: Float,
        tabH: Float,
        listKey: String,
        drag: TabDragState,
        kit k: Kit
    ) -> El<State> {
        let body: El<State> = vertical
            ? col().gap(gap).child(header).children(members)
            : row().gap(gap).itemsCenter().child(header).children(members)
        let anchorH: Float = vertical ? (drag.liftedRect.map { $0.bottom - $0.top } ?? tabH) : tabH
        let float: El<State> = el()
            .key("\(listKey)-ghost")
            .child(body)
            .a11yHidden()
            .anchored("\(listKey)-anchor", side: .bottom, align: .start, gap: -anchorH)
            .offset(offset.x, offset.y)
            .offsetMotion(.instant)
        return k.elevate(
            float.scale(1.03).scaleMotion(MotionTokens.MORPH).motionIntent(.overshoot),
            k.elevation.floating
        )
    }

    /// A header's click (`onGroupPress`, suppressed after a drag) and its drag gesture: reorder
    /// across units, tear out, reattach, release (`TabHandlers::bind_group_header` with
    /// `group::{drag_down, drag_move, drag_up}`).
    fileprivate func attachGroupHandlers(
        to initial: El<State>,
        lane: TabGroupLane,
        vertical: Bool,
        viewport: TabAutoScroll.Viewport?
    ) -> El<State> {
        var header = initial
        let dragUpdate = self.dragUpdate
        if let press = onGroupPressFn {
            let id = lane.id
            header = header.onClick { s, tx in
                var swallowed = false
                if let dragUpdate {
                    dragUpdate(&s) { d in
                        if d.swallowNextClick {
                            d.swallowNextClick = false
                            swallowed = true
                        }
                    }
                }
                if swallowed {
                    tx.liveOnly()
                    return
                }
                press(&s, id, &tx)
            }
        }
        guard let dragUpdate else { return header }
        let reorder = onGroupReorderFn
        let tear = onGroupTearOutFn
        let tearMove = onGroupTearMoveFn
        let scrollKey = "\(keyId)-scroll"
        return header.onDrag { s, d, tx in
            switch d.phase {
            case .down:
                dragUpdate(&s) { $0.pressGroup(lane, grab: d.local, scrolled: viewport?.offset(vertical: vertical) ?? 0) }
                tx.liveOnly()
            case .move:
                var reordering = false
                dragUpdate(&s) { drag in
                    drag.noteTravel(d.delta)
                    reordering = drag.isGroupReordering
                }
                guard reorder != nil || lane.tear != nil else {
                    tx.liveOnly()
                    return
                }
                if reordering {
                    viewport?.step(at: d.window, vertical: vertical, key: scrollKey, tx: &tx)
                }
                var moved = false
                var move: TabGroupTearMove? = nil
                dragUpdate(&s) { drag in
                    let scrolled = drag.groupScrolledSince(viewport?.offset(vertical: vertical) ?? 0)
                    let along = (vertical ? d.delta.y : d.delta.x) + scrolled
                    let across = vertical ? d.delta.x : d.delta.y
                    let wasTorn = drag.tornOutGroup != nil
                    moved = drag.followGroup(lane, along: along, across: across, offset: d.delta)
                    let torn = drag.tornOutGroup != nil
                    if tearMove != nil && (torn || wasTorn) {
                        move = TabGroupTearMove(
                            id: lane.id,
                            range: lane.range,
                            tabIds: lane.tabIds,
                            torn: torn,
                            grab: drag.grabPoint,
                            windowPoint: d.window,
                            screenPoint: d.screen
                        )
                    }
                }
                if moved {
                    tx.animated()
                }
                if let move, let tearMove {
                    tearMove(&s, move, &tx)
                }
            case .up:
                var release: TabGroupRelease = .none
                dragUpdate(&s) { drag in
                    drag.noteTravel(d.delta)
                    let onHeader = d.local.x >= 0 && d.local.x <= d.size.x && d.local.y >= 0 && d.local.y <= d.size.y
                    release = drag.releaseGroup(cancelled: d.isCancelled, onTarget: onHeader)
                }
                if release == .click {
                    tx.liveOnly()
                } else {
                    tx.animated()
                }
                switch release {
                case .groupReorder(let r):
                    reorder?(&s, r, &tx)
                    dragUpdate(&s) { $0.groupDropped() }
                case .groupTearOut(let id, let range, let tabIds, let offset):
                    tear?(&s, TabGroupTearOut(id: id, range: range, tabIds: tabIds, offset: offset, windowPoint: d.window, screenPoint: d.screen), &tx)
                case .click, .none:
                    break
                }
            }
        }
    }
}
