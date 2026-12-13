import Foundation
import Rune
import RuneMotion

/// Window-space extents measured from the last settled layout. An offset
/// remains stored when the window shrinks and can be restored on enlargement.
struct KnobPanelBounds: Equatable, Sendable {
    static let margin: Float = 12
    static let headerHeight: Float = 36
    static let dragSlop: Float = 4

    var layer: Vec2
    var panel: Vec2

    static func sanitized(_ offset: Vec2) -> Vec2 {
        func clean(_ value: Float) -> Float { value.isFinite && value != 0 ? value : 0 }
        return Vec2(clean(offset.x), clean(offset.y))
    }

    static func clamped(_ offset: Vec2, to bounds: Self?) -> Vec2 {
        let safe = sanitized(offset)
        guard let bounds else { return safe }
        let layer = sanitized(bounds.layer), panel = sanitized(bounds.panel)
        guard layer.x > 0, layer.y > 0, panel.x > 0, panel.y > 0 else { return safe }
        let dockX = layer.x - margin - panel.x
        let x = layer.x >= panel.x + 2 * margin
            ? min(max(dockX + safe.x, margin), dockX)
            : max(0, layer.x - panel.x) * 0.5
        let y = layer.y >= panel.y + 2 * margin
            ? min(max(margin + safe.y, margin), layer.y - margin - panel.y)
            : min(max(0, layer.y - headerHeight), margin)
        return sanitized(Vec2(x - dockX, y - margin))
    }

    static func delta(_ current: Vec2, from pin: Vec2) -> Vec2 {
        let base = sanitized(pin)
        return sanitized(Vec2(current.x - base.x, current.y - base.y))
    }
}

enum KnobPanelDragEvent: Sendable {
    case down(clamped: Vec2, before: Vec2, bounds: KnobPanelBounds?, menuOpen: Bool)
    case move(delta: Vec2, pin: Vec2, bounds: KnobPanelBounds?)
    case up(delta: Vec2, bounds: KnobPanelBounds?, cancelled: Bool)
}

enum KnobPanelDragStep: Equatable, Sendable {
    case liveOnly(Vec2?)
    case promote(Vec2)
    case commit(Vec2)
}

enum KnobPanelDrag: Equatable, Sendable {
    /// A release may be followed by another press before the panel rebuilds.
    case idle(Vec2?)
    case pending(anchor: Vec2, before: Vec2, uncommitted: Bool)
    case dragging(anchor: Vec2, before: Vec2, current: Vec2)

    mutating func step(_ event: KnobPanelDragEvent) -> KnobPanelDragStep {
        typealias Bounds = KnobPanelBounds
        func moved(_ anchor: Vec2, _ delta: Vec2, _ bounds: Bounds?) -> Vec2 {
            Bounds.clamped(Vec2(anchor.x + delta.x, anchor.y + delta.y), to: bounds)
        }
        switch event {
        case let .down(clamped, previous, bounds, menuOpen):
            var promote = menuOpen
            switch self {
            case .idle(.some(let stored)):
                self = .pending(anchor: Bounds.clamped(stored, to: bounds),
                                before: Bounds.sanitized(stored), uncommitted: true)
            case .idle(nil):
                self = .pending(anchor: Bounds.sanitized(clamped),
                                before: Bounds.sanitized(previous), uncommitted: false)
            case .pending:
                break
            case let .dragging(_, before, _):
                promote = true
                self = .pending(anchor: Bounds.sanitized(clamped), before: before, uncommitted: false)
            }
            return promote ? .promote(.zero) : .liveOnly(.zero)
        case let .move(delta, pin, bounds):
            guard delta.x.isFinite, delta.y.isFinite else { return .liveOnly(nil) }
            switch self {
            case .idle:
                return .liveOnly(nil)
            case let .pending(anchor, before, _):
                guard hypotf(delta.x, delta.y) > Bounds.dragSlop else { return .liveOnly(nil) }
                let current = moved(anchor, delta, bounds)
                self = .dragging(anchor: anchor, before: before, current: current)
                return .promote(Bounds.delta(current, from: pin))
            case let .dragging(anchor, before, _):
                let current = moved(anchor, delta, bounds)
                self = .dragging(anchor: anchor, before: before, current: current)
                return .liveOnly(Bounds.delta(current, from: pin))
            }
        case let .up(delta, bounds, cancelled):
            switch self {
            case .idle:
                return .liveOnly(nil)
            case let .pending(_, before, uncommitted):
                self = .idle(uncommitted ? before : nil)
                return .liveOnly(.zero)
            case let .dragging(anchor, before, current):
                let valid = delta.x.isFinite && delta.y.isFinite
                let stored = cancelled ? before : (valid ? moved(anchor, delta, bounds) : current)
                self = .idle(stored)
                return .commit(stored)
            }
        }
    }
}

/// Mounted callbacks own the same published translation as the layer. Only
/// menu dismissal, promotion and release need to access the app's state.
final class KnobPanelDragController: @unchecked Sendable {
    let live: Live<Vec2>
    private let lock = NSLock()
    private var phase: KnobPanelDrag

    init(phase: KnobPanelDrag = .idle(nil), live: Vec2 = .zero) {
        self.phase = phase
        self.live = Live(live)
    }

    var state: KnobPanelDrag { lock.withLock { phase } }

    func clone() -> KnobPanelDragController {
        KnobPanelDragController(phase: state, live: live.get())
    }

    func reset() {
        lock.withLock { phase = .idle(nil) }
        live.snap(.zero)
    }

    func step(_ event: KnobPanelDragEvent) -> KnobPanelDragStep {
        let step = lock.withLock { phase.step(event) }
        switch step {
        case .liveOnly(let delta):
            if let delta { live.snap(KnobPanelBounds.sanitized(delta)) }
        case .promote(let delta):
            live.snap(KnobPanelBounds.sanitized(delta))
        case .commit:
            live.snap(.zero)
        }
        return step
    }

    func syncLayout(pin: Vec2, bounds: KnobPanelBounds?) {
        let delta: Vec2 = lock.withLock {
            switch phase {
            case .idle:
                phase = .idle(nil)
                return .zero
            case let .pending(_, before, uncommitted):
                phase = .pending(anchor: KnobPanelBounds.sanitized(pin), before: before, uncommitted: uncommitted)
                return .zero
            case let .dragging(anchor, before, current):
                let visible = KnobPanelBounds.clamped(current, to: bounds)
                phase = .dragging(anchor: anchor, before: before, current: visible)
                return KnobPanelBounds.delta(visible, from: pin)
            }
        }
        live.snap(delta)
    }
}

extension Knobs {
    /// Floating panel displacement in window points from the top-right dock.
    /// During a gesture this includes the current live translation.
    public var panelOffset: Vec2 {
        if case .dragging(_, _, let current) = panelDrag.state { return current }
        return storedPanelOffset
    }

    public var isDraggingPanel: Bool {
        if case .dragging = panelDrag.state { return true }
        return false
    }

    public mutating func resetPanelOffset() {
        storedPanelOffset = .zero
        panelDrag.reset()
    }

    /// A panel for a separately mounted window needs its own live translation.
    /// Ordinary view-state copies retain the mounted panel's live handle.
    public func clone() -> Knobs {
        var copy = self
        copy.panelDrag = panelDrag.clone()
        return copy
    }
}
