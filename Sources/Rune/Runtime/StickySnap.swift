// crates/rune/src/runtime/paint/build/cold.rs
import RuneMotion

/// Paint-local vertical grid for sticky headers and footers. A pinned header
/// uses its viewport's pre-scroll grid, including any enclosing scroll. Merely
/// subtracting its own scroll phase would round the document position and
/// the opposing sticky offset independently.
struct StickySnapState {
    private var bases: [Int: PixelSnap.Inherit] = [:]
    private var pins: [NodeId: Int] = [:]
    private(set) var tracking = false

    var interactionBytes: Int { InteractionHeap.table(bases) + InteractionHeap.table(pins) }

    mutating func begin(tracking: Bool) {
        self.tracking = tracking
        if !bases.isEmpty { bases.removeAll(keepingCapacity: tracking) }
        if !pins.isEmpty { pins.removeAll(keepingCapacity: tracking) }
    }

    mutating func recordViewport(_ index: Int, _ snap: PixelSnap.Inherit) {
        bases[index] = snap
    }

    mutating func note(_ node: NodeId, viewport: Int, edge: StickyEdge,
                       tail: Bool, rect: MotionRect, frame: StickyMath.FrameBounds, shift: Float) {
        let pinned: Bool
        switch edge {
        case .top(let inset):
            let line = frame.bandTop + inset - (tail ? rect.height : 0)
            pinned = line.isFinite && abs(rect.top + shift - line) <= 1e-3 &&
                (shift > 0 || frame.boxBottom >= rect.bottom - 1e-3)
        case .bottom(let inset):
            let line = frame.bandBottom - inset
            pinned = line.isFinite && abs(rect.bottom + shift - line) <= 1e-3 &&
                (shift < 0 || frame.boxTop <= rect.top + 1e-3)
        case .left, .right: return
        }
        pins[node] = pinned ? viewport : nil
    }

    func isPinned(_ id: NodeId) -> Bool { pins[id] != nil }

    func apply(to snap: inout PixelSnap.Inherit, id: NodeId, delta: Float) {
        snap.scroll(1, by: delta)
        guard let viewport = pins[id], let base = bases[viewport] else { return }
        snap.rigid.y = base.rigid.y
        snap.contain.y = base.contain.y
        snap.scrollRigidError = base.scrollRigidError
        snap.scrollError = base.scrollError
        snap.inScroll = base.inScroll
        snap.snapPhasePx = base.snapPhasePx
        snap.phaseError = base.phaseError
        snap.exactPhase = base.exactPhase
        snap.phaseShift = base.phaseShift
        snap.exactAnchor = base.exactAnchor
        snap.rigidGliding.y = base.rigidGliding.y
        snap.rigidCorr.y = base.rigidCorr.y
    }

    func headerBottom(_ bottom: Float, viewport: Int, fallback: PixelSnap.Inherit,
                      shift: Float, pushed: Bool, scale: Float) -> Float {
        var base = pushed ? fallback : bases[viewport] ?? fallback
        if pushed { base.scroll(1, by: shift) }
        let rigid = base.rigidPixels(scale: scale)
        return (bottom - rigid.y).rounded(.toNearestOrAwayFromZero) + base.shiftPixels(rigid).y
    }
}
