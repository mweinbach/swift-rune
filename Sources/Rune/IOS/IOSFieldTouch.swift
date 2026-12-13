import Foundation

/// Native iOS handles sit above the Metal layer. Touch ownership stays in
/// this reducer so that a drag never also becomes a tap or a scroll.
struct IOSHandleOverlayPose: Equatable, Sendable {
    var start: TouchHandleAnchor?
    var end: TouchHandleAnchor?
    var loupe: Vec2?
}

struct IOSFieldTouch: Equatable, Sendable {
    static let hitRadius: Float = 22
    static let handleDiameter: Float = 10
    static let stemWidth: Float = 2

    enum Phase: Equatable, Sendable {
        case idle
        case dragging(id: UInt64, handle: TouchSelectionHandle, loupe: Vec2)
        case floating(begin: Vec2, origin: Vec2, current: Vec2)
    }

    enum Event: Equatable, Sendable {
        case began(UInt64, Vec2)
        case moved(UInt64, Vec2)
        case ended(UInt64, Vec2)
        case cancelled(UInt64)
        case beginFloating(Vec2, caret: SIMD4<Float>)
        case updateFloating(Vec2)
        case endFloating
        case sync(TouchSelectionSnapshot?)
        case cancelAll
    }

    enum Effect: Equatable, Sendable {
        case grab(TouchSelectionHandle, Vec2)
        case drag(Vec2)
        case release
        case moveFloating(Vec2)
        case hideMenu, requestMenu
        case update(IOSHandleOverlayPose)
    }

    private(set) var phase: Phase = .idle
    private(set) var snapshot: TouchSelectionSnapshot?
    private var touchActive = false
    private var hadRange = false
    private var lastRevision: UInt64 = 0

    func claims(_ id: UInt64) -> Bool {
        if case .dragging(let active, _, _) = phase { return active == id }
        return false
    }

    var isManipulating: Bool { phase != .idle }

    var pose: IOSHandleOverlayPose {
        var out = IOSHandleOverlayPose()
        if let s = snapshot, s.kind != .fieldCaret {
            if s.start.visible { out.start = s.start }
            if let end = s.end, end.visible { out.end = end }
        }
        switch phase {
        case .idle: break
        case .dragging(_, _, let point), .floating(_, _, let point): out.loupe = point
        }
        return out
    }

    /// Measure to each complete stem and knob. Equidistant touches claim
    /// the start, avoiding unstable drags when the range spans one glyph.
    static func hitTest(_ snapshot: TouchSelectionSnapshot, at p: Vec2) -> TouchSelectionHandle? {
        guard p.x.isFinite, p.y.isFinite, snapshot.kind != .fieldCaret else { return nil }
        func distance(_ a: TouchHandleAnchor, above: Bool) -> Float {
            guard a.visible else { return .infinity }
            let top = a.top - (above ? handleDiameter / 2 : 0)
            let bottom = a.bottom + (above ? 0 : handleDiameter / 2)
            let dx = p.x - a.x, dy = p.y - min(max(p.y, min(top, bottom)), max(top, bottom))
            return dx * dx + dy * dy
        }
        let first = distance(snapshot.start, above: true)
        let last = snapshot.end.map { distance($0, above: false) } ?? .infinity
        guard min(first, last) <= hitRadius * hitRadius else { return nil }
        return first <= last ? .start : .end
    }

    /// UIKit reports a caret rect as origin and size, unlike the LTRB
    /// bounds of a TouchSelectionSnapshot.
    static func caretRect(_ raw: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(raw.x.isFinite ? raw.x : 0, raw.y.isFinite ? raw.y : 0,
              raw.z.isFinite && raw.z > 0 ? raw.z : 2, raw.w.isFinite && raw.w > 0 ? raw.w : 18)
    }

    mutating func step(_ event: Event) -> Effects<Effect> {
        var out = Effects<Effect>()
        switch event {
        case let .began(id, p):
            guard phase == .idle else { break }
            if let s = snapshot, let handle = Self.hitTest(s, at: p) {
                phase = .dragging(id: id, handle: handle, loupe: p)
                out.push(.hideMenu)
                out.push(.grab(handle, p))
                out.push(.update(pose))
            } else {
                touchActive = true
            }
        case let .moved(id, p):
            guard case .dragging(let active, let handle, _) = phase, active == id,
                  p.x.isFinite, p.y.isFinite else { break }
            phase = .dragging(id: id, handle: handle, loupe: p)
            out.push(.drag(p))
            out.push(.update(pose))
        case let .ended(id, p):
            guard claims(id) else { touchActive = false; break }
            if p.x.isFinite && p.y.isFinite { out.push(.drag(p)) }
            phase = .idle
            out.push(.release)
            out.push(.update(pose))
            out.push(.requestMenu)
        case .cancelled(let id):
            guard claims(id) else { touchActive = false; break }
            phase = .idle
            out.push(.release)
            out.push(.update(pose))
        case let .beginFloating(p, caret):
            guard p.x.isFinite && p.y.isFinite else { break }
            if case .dragging = phase { out.push(.release) }
            let r = Self.caretRect(caret)
            let center = Vec2(r.x + r.z / 2, r.y + r.w / 2)
            phase = .floating(begin: p, origin: center, current: center)
            out.push(.hideMenu)
            out.push(.update(pose))
        case .updateFloating(let p):
            guard case .floating(let initial, let origin, _) = phase, p.x.isFinite && p.y.isFinite else { break }
            let target = Vec2(origin.x + (p.x - initial.x), origin.y + (p.y - initial.y))
            guard target.x.isFinite && target.y.isFinite else { break }
            phase = .floating(begin: initial, origin: origin, current: target)
            out.push(.moveFloating(target))
            out.push(.update(pose))
        case .endFloating:
            guard case .floating = phase else { break }
            phase = .idle
            out.push(.update(pose))
        case .sync(let next):
            let range = next.map { $0.kind != .fieldCaret } ?? false
            let revision = next?.revision ?? lastRevision
            let changed = revision != lastRevision
            snapshot = next
            lastRevision = revision
            if case .dragging = phase, !range {
                phase = .idle
                out.push(.release)
            }
            let newlySelected = phase == .idle && range && !hadRange && (touchActive || changed)
            if hadRange && !range { out.push(.hideMenu) }
            hadRange = range
            out.push(.update(pose))
            if newlySelected { out.push(.requestMenu) }
        case .cancelAll:
            touchActive = false
            if case .dragging = phase { out.push(.release) }
            phase = .idle
            out.push(.hideMenu)
            out.push(.update(IOSHandleOverlayPose()))
        }
        return out
    }
}
