import Foundation
import RuneMotion

extension PixelSnap {
    /// Quantize once after summing the exact scroll and local pose. At large
    /// magnitudes a Float already has a spacing of at least 1/64 device pixel.
    @inline(__always)
    static func quantizeWide(_ value: Double) -> Float {
        abs(value) < 131_072 ? Float((value * 64).rounded() / 64) + 0 : Float(value)
    }
}

extension PixelSnap.Inherit {
    mutating func resetScrollPhase() {
        snapPhasePx = 0
        phaseError = 0
        exactPhase = 0
        phaseShift = 0
    }

    mutating func resetScrollOrigin() {
        resetScrollPhase()
        scrollRigidError = 0
        scrollError = 0
        inScroll = false
        exactAnchor = nil
    }

    mutating func scrollWide(by distance: Double) {
        let sum = Double(rigid.y) + scrollRigidError + distance
        rigid.y = Float(sum)
        scrollRigidError = sum - Double(rigid.y)
    }

    /// Keep the residual of the rounded phase separate from the unsnapped
    /// phase. Both use the same carry when crossing the centered pixel range.
    private mutating func setPhase(rigid raw: Double, exact: Double, shift: Int64) {
        guard raw.isFinite, exact.isFinite else { resetScrollPhase(); return }
        let (rounded, carry) = SnapPhase.quantized(raw)
        let residual = (raw - Double(carry)) - Double(rounded)
        let free = exact - Double(carry)
        snapPhasePx = rounded
        phaseShift = SnapPhase.add(shift, carry)
        phaseError = abs(residual) < 1e-11 ? 0 : residual
        exactPhase = abs(free) < 1e-11 ? 0 : free
    }

    mutating func shiftPhase(by delta: Double) {
        guard delta.isFinite, delta != 0 else { return }
        let remainder = SnapPhase.remainder(delta)
        let carry = SnapPhase.integer(delta - remainder)
        setPhase(rigid: Double(snapPhasePx) + phaseError + remainder, exact: exactPhase + remainder,
                 shift: SnapPhase.add(phaseShift, carry))
    }

    mutating func combinePhase(_ next: SnapPhase.Value) {
        let sum = Double(snapPhasePx) + phaseError + Double(next.rigid) + next.residual
        let remainder = SnapPhase.remainder(sum)
        let carry = SnapPhase.integer(sum - remainder)
        setPhase(rigid: remainder, exact: exactPhase + next.exact - Double(carry),
                 shift: SnapPhase.add(SnapPhase.add(phaseShift, next.shift), carry))
    }

    func sharesGrid(with parent: Self) -> Bool {
        rigid == parent.rigid && scrollRigidError == parent.scrollRigidError
            && snapPhasePx == parent.snapPhasePx && phaseError == parent.phaseError
            && exactPhase == parent.exactPhase && phaseShift == parent.phaseShift
    }
}

extension PixelSnap {
    /// Local, pre-scale edges and the transformed paint edges have to use the
    /// same phase. Retain the scene-to-paint translation for the resting pose.
    struct ScrollPoseY {
        var edges: SIMD4<Float>
        var unscaled: SIMD4<Float>
        var dy: Double
        var pivot: Float
    }
}

extension PixelSnap.Inherit {
    @inline(__always)
    private func freeEdges(
        top: Double, height: Double, size: Float, offset: Float, rigidPx: Float, scale: Float
    ) -> SIMD2<Float> {
        let free = top - (Double(rigid.y) + scrollRigidError)
        let scale64 = Double(scale)
        let u0 = PixelSnap.quantizeWide(free * scale64 + Double(offset) - exactPhase)
        var u1 = PixelSnap.quantizeWide((free + height) * scale64 + Double(offset) - exactPhase)
        let target = PixelSnap.quantizeWide(Double(size) * scale64)
        if abs((u1 - u0) - target) < 1.0 / 32 { u1 = u0 + target }
        return SIMD2(u0 + rigidPx, u1 + rigidPx)
    }

    /// The displayed scene rectangle may be gridded or already include paint-only
    /// growth, sticky and live offsets. Undo just the scene's quantization before
    /// summing those offsets and the scroll residual in Double.
    mutating func resolveScrollPose(
        scene: borrowing Scene, id: NodeId, shifted: MotionRect, localHeight: Float,
        edges: SIMD4<Float>, raw: SIMD4<Float>, rigidPx: Float, off: Float,
        origin: Float?, parentAnchor: SIMD2<Float>, parentScale: Float,
        ownScale: Bool, worldScale: Float, unscaled: Bool, disabled: Bool,
        layerRigid: Float?, scale: Float, stickyY: Float = 0
    ) -> PixelSnap.ScrollPoseY? {
        guard inScroll, scale > 0, scale.isFinite,
              let (exact, y, sceneAnchor) = scene.exactScrollPose(id) else { return nil }
        let base = disabled ? exact : snapRect(exact, pixelScale: scene.store.pixelScale)
        let dy = Double(shifted.top) - Double(base.top) + scrollError + Double(stickyY)
        let y0 = y + dy
        let epsilon = max(1e-5, max(abs(shifted.top), abs(shifted.bottom)) * Float.ulpOfOne * 4)
        let resized = abs(shifted.height - base.height) > epsilon
        let height = resized ? shifted.height : exact.height
        let size = abs(height - localHeight) * scale < 1.0 / 32 ? localHeight : height
        guard y0.isFinite, height.isFinite, size.isFinite else { return nil }

        let s = Double(scale)
        let scroll = Double(rigid.y) + scrollRigidError - Double(contain.y)
        let px = scroll * s + Double(snapPhasePx) + phaseError
        let rounded = Double(PixelSnap.quantizeWide(px))
        let scrollPx = abs(px - rounded) < 1e-3 ? rounded : px
        let raw0 = (y0 - scroll) * s - exactPhase + scrollPx
        let raw1 = (y0 + Double(height) - scroll) * s - exactPhase + scrollPx
        let offY = disabled ? 0 : off
        let local = disabled ? SIMD2(Float(raw0), Float(raw1))
            : freeEdges(top: y0, height: Double(height), size: size, offset: offY, rigidPx: rigidPx, scale: scale)
        var at = raw
        at.y = local.x
        at.w = local.y
        // Sticky translation is resolved against the transformed viewport.
        // Apply it once in screen space without scaling it around the local pivot.
        let screenY = Double(stickyY) * s
        let pivot = ((y0 - scroll) + Double(origin ?? sceneAnchor) * Double(height)) * s - exactPhase + scrollPx - screenY
        let previous = exactAnchor ?? SIMD2(Double(parentAnchor.x) * s, Double(parentAnchor.y) * s)
        let to = previous.y + (pivot - previous.x) * Double(parentScale)
        if ownScale { exactAnchor = SIMD2(pivot, to) }
        var paint = edges
        if unscaled {
            paint.y = local.x
            paint.w = local.y
        } else {
            let anchor = exactAnchor ?? previous
            let y0 = anchor.y + (raw0 - screenY - anchor.x) * Double(worldScale) + Double(offY) + screenY
            let y1 = anchor.y + (raw1 - screenY - anchor.x) * Double(worldScale) + Double(offY) + screenY
            if disabled {
                paint.y = Float(y0)
                paint.w = Float(y1)
            } else {
                let r = layerRigid.map { $0 + (rigidPx - $0) * worldScale } ?? rigidPx
                paint.y = PixelSnap.quantizeWide(y0 - Double(r)) + r
                paint.w = PixelSnap.quantizeWide(y1 - Double(r)) + r
            }
        }
        return PixelSnap.ScrollPoseY(edges: paint, unscaled: at, dy: dy, pivot: Float(to))
    }

    func exactRestEdges(
        rest: MotionRect, exact: MotionRect, exactY: Double,
        pose: PixelSnap.ScrollPoseY?, off: SIMD2<Float>, rigidPx: Float, scale: Float
    ) -> SIMD4<Float> {
        var edges = PixelSnap.offsetSnapRect(
            exactEdges: SIMD4(exact.left, exact.top, exact.right, exact.bottom),
            dRest: off, localSize: SIMD2(exact.width, exact.height), scale: scale
        )
        if let pose {
            let y = exactY + pose.dy
            let local = freeEdges(top: y, height: Double(exact.height), size: exact.height,
                                  offset: off.y, rigidPx: rigidPx, scale: scale)
            edges.y = local.x
            edges.w = local.y
            if off.x == 0 {
                edges.x = PixelSnap.quantizePx(rest.left * scale)
                edges.z = PixelSnap.quantizePx(rest.right * scale)
            }
        }
        return edges
    }
}

extension Runtime {
    /// The growing edge and the next row share a grid. Round the natural
    /// bottom and the rigid travel separately, just as for that row's top.
    func snappedGrowthBottom(
        _ node: borrowing FlatNode, phase: borrowing PixelSnap.Inherit,
        pose: PixelSnap.ScrollPoseY?, rest: MotionRect?, presentedTop: Float,
        exactBottom: Float, rigidY: Float, restOffset: Float, scale: Float
    ) -> Float? {
        guard !growthRows.isEmpty, scale > 0, scale.isFinite,
              let entry = growthRows[(node.el.foldGlideSpec == nil ? "growth:" : "fold:") + node.path] else { return nil }
        let height = entry.naturalHeight
        let delta = entry.track.h - height
        guard abs(delta) > 1e-4, delta.isFinite else { return nil }
        var edge = copy phase
        edge.grow(delta)
        let bottomRigid = edge.rigidPixels(scale: scale).y
        let travel = phase.rigidGliding.y ? bottomRigid + phase.rigidCorr.y : floor(bottomRigid + 0.5)
        let byY = rest.map { (presentedTop - $0.top) * scale } ?? 0
        let free: Float
        if phase.inScroll, let pose {
            let id = node.nodeId
            let origin = rest == nil ? scene.exactScrollPose(id)?.1 : scene.exactRestWithYF64(id)?.1
            guard let origin else { return nil }
            let dy = pose.dy - (Double(phase.rigid.y) + phase.scrollRigidError)
            free = PixelSnap.quantizeWide((origin + Double(height) + dy) * Double(scale)
                + Double(restOffset) - phase.exactPhase)
        } else {
            free = PixelSnap.quantizePx((exactBottom - byY - delta * scale) - rigidY)
        }
        return floor(free + 0.5) + travel + byY
    }
}
