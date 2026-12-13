// crates/rune/src/runtime/paint/shift/contain.rs
import RuneMotion

/// Classify paint-containment roots separately from the regular shift flags.
/// Entering an explicit origin inside a self-origin pane cancels some of the
/// inherited motion, so the two cannot be translated as one rigid subtree.
public struct PaintContainShift: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let origin = Self(rawValue: 1)
    public static let selfOrigin = Self(rawValue: 2)
    public static let nestedMix = Self(rawValue: 4)
    public static let unshiftable = Self(rawValue: 8)

    public static func explicitOrigin(_ value: SIMD2<Float>, parentX: Float, outgoingRigidX: Float,
                                      scale: Float) -> Self {
        let limit: Float = PaintKeep.isPow2Scale(scale) ? 65_536 : 8_192
        func safe(_ x: Float) -> Bool {
            let q = x * scale * 64
            return Snap.grid(x, scale: scale) == x || abs(q - q.rounded()) < 0.49
        }
        let nested = parentX == 0 || (Snap.grid(value.x, scale: scale) == value.x &&
                                      Snap.grid(parentX, scale: scale) == parentX)
        guard scale.isFinite, scale > 0, value.x.isFinite, value.y.isFinite, abs(value.x) < limit,
              outgoingRigidX.isFinite, nested, safe(value.x), safe(outgoingRigidX) else {
            return [.origin, .unshiftable]
        }
        return .origin
    }

    public static func selfOrigin(_ snap: PixelSnap.Inherit, canSnap: Bool, gliding: Bool,
                                  lifted: Bool, nodeScale: Float, scale: Float) -> Self {
        let rest = snap.selfOrigin
        let pow2 = PaintKeep.isPow2Scale(scale)
        let px = rest.x * scale
        guard scale.isFinite, scale > 0, canSnap, !gliding, !lifted, abs(nodeScale - 1) <= 1e-5,
              snap.layer == 0, snap.selfDelta == .zero, rest.x.isFinite, rest.y.isFinite,
              abs(rest.x) < (pow2 ? 65_536 : 8_192), pow2 || px.rounded(.towardZero) == px,
              snap.contain.x.bitPattern == rest.x.bitPattern, snap.steady.x.bitPattern == rest.x.bitPattern
        else { return [.selfOrigin, .unshiftable] }
        return .selfOrigin
    }

    /// A half-quantum tied on opposite sides of zero can round in opposite
    /// directions, despite the unrounded translation being an exact pixel.
    static func preservesPhase(from: Float, to: Float, pixels: Float, scale: Float) -> Bool {
        let a = PixelSnap.quantizePx(from * scale), b = PixelSnap.quantizePx(to * scale)
        let sa = PixelSnap.roundHalfUp(a), sb = PixelSnap.roundHalfUp(b)
        return b - a == pixels && sb - sa == pixels && (sa - a).bitPattern == (sb - b).bitPattern
    }

    /// Nil rejects replay. A non-nil result says whether the entering
    /// containment itself moves, separately from self-origin descendants.
    func verify(sr: ShiftRec, old: ShiftInheritState, current: ShiftInheritState, scale: Float,
                delta: SIMD2<Float>, pixels: SIMD2<Float>, snapped: SIMD2<Float>) -> Bool? {
        let steadyMoved = old.snapSteady.x.bitPattern != current.snapSteady.x.bitPattern
        let containMoved = old.snapContain.x.bitPattern != current.snapContain.x.bitPattern
        let moved = steadyMoved || containMoved
        let hasLayer = old.snapLayer != 0 || current.snapLayer != 0
        let contained = old.snapSteady.x != 0 || current.snapSteady.x != 0 ||
                        old.snapContain.x != 0 || current.snapContain.x != 0
        let strict = !isEmpty || moved || hasLayer
        if !strict && (!contained || delta.x == 0) { return false }
        guard pixels.x.isFinite, pixels.x == pixels.x.rounded(.towardZero), pixels.x == snapped.x,
              Self.preservesPhase(from: sr.origin.z, to: current.rigid.x, pixels: pixels.x, scale: scale)
        else { return nil }
        if !strict { return false }

        let pow2 = PaintKeep.isPow2Scale(scale)
        func shifted(_ value: Float) -> Float {
            PaintKeep.shiftOffset(value, delta: delta.x, scale: scale, pow2: pow2)
        }
        let out = old.outgoingRigidX ?? sr.origin.z
        guard delta.y == 0, pixels.y == 0, snapped.y == 0,
              old.scrollRigidError == 0, old.scrollDyError == 0, old.snapPhaseError == 0,
              !old.rigidGlidingX, !current.rigidGlidingX, old.rigidCorrectionX == 0, current.rigidCorrectionX == 0,
              old.snapSteady.y.bitPattern == current.snapSteady.y.bitPattern,
              old.snapContain.y.bitPattern == current.snapContain.y.bitPattern,
              isDisjoint(with: [.nestedMix, .unshiftable]),
              Self.preservesPhase(from: out, to: shifted(out), pixels: pixels.x, scale: scale)
        else { return nil }
        if moved {
            let from = old.snapContain.x * scale, to = current.snapContain.x * scale
            guard steadyMoved, containMoved, !contains(.origin),
                  shifted(old.snapSteady.x).bitPattern == current.snapSteady.x.bitPattern,
                  shifted(old.snapContain.x).bitPattern == current.snapContain.x.bitPattern,
                  (PixelSnap.roundHalfUp(from) - from).bitPattern == (PixelSnap.roundHalfUp(to) - to).bitPattern,
                  Self.preservesPhase(from: old.snapSteady.x, to: current.snapSteady.x,
                                      pixels: pixels.x, scale: scale) else { return nil }
        }
        if hasLayer {
            guard old.snapLayer == current.snapLayer, !contains(.selfOrigin), !old.snapParentMoving,
                  let a = old.layerWitness, let b = current.layerWitness,
                  b.horizontalShiftOK(from: a, pixels: pixels.x) else { return nil }
        }
        return moved
    }
}

extension PixelSnap.LayerSnap {
    func horizontalShiftOK(from old: Self, pixels: Float) -> Bool {
        guard pixels.isFinite, pixels == pixels.rounded(.towardZero),
              to == 1, old.to == 1, w0 == 0, w1 == 0, old.w0 == 0, old.w1 == 0,
              near.bitPattern == old.near.bitPattern, shiftY.bitPattern == old.shiftY.bitPattern,
              rigid.y.bitPattern == old.rigid.y.bitPattern, shift.y.bitPattern == old.shift.y.bitPattern,
              abs(shift.x - PixelSnap.roundHalfUp(rigid.x)) <= PixelSnap.rigidEpsilon,
              abs(old.shift.x - PixelSnap.roundHalfUp(old.rigid.x)) <= PixelSnap.rigidEpsilon else { return false }
        return (rigid.x.bitPattern == old.rigid.x.bitPattern && shift.x.bitPattern == old.shift.x.bitPattern)
            || (rigid.x == old.rigid.x + pixels && shift.x == old.shift.x + pixels)
    }
}

extension PixelSnap.Glides {
    public func layerHorizontalShiftOK(_ layer: UInt32, pixels: Float) -> Bool {
        guard let slot = Int(exactly: layer), slot > 0, slot <= now.count, slot <= previousNow.count else { return false }
        return now[slot - 1].horizontalShiftOK(from: previousNow[slot - 1], pixels: pixels)
    }
}

extension ShiftInheritState {
    public mutating func captureSnap(_ snap: PixelSnap.Inherit, glides: PixelSnap.Glides) {
        snapSteady = snap.steady
        snapContain = snap.contain
        snapLayer = snap.layer
        rigidGlidingX = snap.rigidGliding.x
        rigidCorrectionX = snap.rigidCorr.x
        if let slot = Int(exactly: snap.layer), slot > 0, slot <= glides.now.count {
            layerWitness = glides.now[slot - 1]
        } else { layerWitness = nil }
    }
}

extension ShiftPlan {
    /// Self-origin descendants shift only until the end of their owning pane.
    public func patchContainment(_ state: inout ShiftInheritState, inSelfOrigin: Bool) {
        guard ddx != 0, containXShifted || (inSelfOrigin && containment.contains(.selfOrigin)) else { return }
        let pow2 = PaintKeep.isPow2Scale(pixelScale)
        state.snapSteady.x = PaintKeep.shiftOffset(state.snapSteady.x, delta: ddx, scale: pixelScale, pow2: pow2)
        state.snapContain.x = PaintKeep.shiftOffset(state.snapContain.x, delta: ddx, scale: pixelScale, pow2: pow2)
    }
}
