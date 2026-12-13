import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// Paint-time whole-pixel snapping (`El::pixel_snap`), ported from
/// `crates/rune/src/runtime/paint/pixel_snap.rs`.
///
/// Layout and hit testing stay fractional; only where fills, borders, clips, and text
/// land on the device pixel grid snaps so adjacent boxes meet without seams and 1.1 pt
/// gaps stay crisp at fractional scales.
public enum PixelSnap {
    /// Frames a glide outlives its node's last paint (cached subtrees, removed nodes).
    static let keepFrames: UInt32 = 120

    /// Seconds a still scaled layer's correction to the grid takes to ease in.
    static let settleDuration: Double = 0.1

    private static let identityMap = SIMD4<Float>(1, 0, 1, 0)

    public struct Motion: Sendable, Equatable {
        public var by: SIMD4<Float>
        public var rest: SIMD4<Float>
        /// Scale at which `by` is drawn (`1` for unscaled rect, layer scale for drawn rect).
        public var k: Float

        public init(by: SIMD4<Float>, rest: SIMD4<Float>, k: Float = 1.0) {
            self.by = by
            self.rest = rest
            self.k = k
        }
    }

    public struct Rest: Sendable, Equatable {
        public var exact: SIMD4<Float>
        public var at: SIMD4<Float>

        public static let zero = Rest(exact: .zero, at: .zero)
    }

    public struct Parent: Sendable, Equatable {
        public var rest: Rest
        public var now: Rest
        public var left: SIMD4<Float>
    }

    struct RigidAxes: Sendable, Equatable {
        var x: Bool
        var y: Bool

        init(_ x: Bool = false, _ y: Bool = false) { self.x = x; self.y = y }
        subscript(_ i: Int) -> Bool {
            get { i == 0 ? x : y }
            set { if i == 0 { x = newValue } else { y = newValue } }
        }
        var any: Bool { x || y }
    }

    @inline(__always)
    static func rigidShiftPx(_ rigid: SIMD2<Float>, correction: SIMD2<Float>, gliding: RigidAxes) -> SIMD2<Float> {
        SIMD2(gliding.x ? rigid.x + correction.x : roundHalfUp(rigid.x),
              gliding.y ? rigid.y + correction.y : roundHalfUp(rigid.y))
    }

    public struct Inherit: Sendable, Equatable {
        /// `El.pixelSnap(false)` above, or a turn: this subtree draws at exact edges.
        public var off: Bool = false
        /// Translation in points from scrolls, sticky shifts, and growth rows above, which snaps as a whole.
        public var rigid: SIMD2<Float> = .zero
        var rigidCorr: SIMD2<Float> = .zero
        var rigidGliding = RigidAxes()
        @inline(__always)
        func shiftPixels(_ rigidPx: SIMD2<Float>) -> SIMD2<Float> {
            PixelSnap.rigidShiftPx(rigidPx, correction: rigidCorr, gliding: rigidGliding)
        }
        /// Vertical device-pixel phase in `[-0.5, 0.5)` absorbed from synchronous reflow and virtual-window
        /// shifts above stationary rows (`af40644a8`). Added to `rigid.y * scale` without mutating `rigid.y`.
        public var snapPhasePx: Float = 0
        // The rounded translation and exact local edges share one integer carry.
        // Do not reconstruct either one from the other at a half-pixel boundary.
        internal var phaseError: Double = 0
        internal var exactPhase: Double = 0
        internal var phaseShift: Int64 = 0
        internal var scrollRigidError: Double = 0
        internal var scrollError: Double = 0
        internal var inScroll = false
        internal var exactAnchor: SIMD2<Double>? = nil
        /// Translation for exact text layout from paint containments. Scrolling, sticky
        /// shifts and growth windows carry the laid-out text with its snapped box.
        public var steady: SIMD2<Float> = .zero
        /// Origin in points of the paint containment above (`El.paintContained`), which is part of `rigid`.
        public var contain: SIMD2<Float> = .zero
        /// `El.motionSnaps` here or above: a moving box snaps where it is each frame.
        public var steps: Bool = false
        /// An `El.offset` here or above comes to rest away from zero: a translation, as a CSS
        /// transform is, which moves a text with its box rather than laying it out again from its
        /// exact place (`TextBoxGeometry.leafExactOff` is zero under it, `Inherit::shifted`, #963).
        public var shifted: Bool = false
        /// Nearest scaled layer above or here (1-based index into current frame's layers, `0` = none).
        public var layer: UInt32 = 0
        /// Parent's edges for centring. `nil` when parent paints nothing or doesn't share rigid translation / plain grid.
        public var parent: Parent? = nil
        /// Accumulated paint-only whole-pixel snap delta (device px) for unscaled `El.offset` /
        /// `El.liveOffset` targets above (`InhCold::snap_offset`, `798ef62cd`). Layout, hit testing and
        /// `Runtime.elements` stay fractional.
        public var offsetSnap: SIMD2<Float> = .zero
        /// The live paint-only offset snap delta (device px) while an offset spring above is
        /// animating (`PaintState::offset_snap_now`). `nil` when it equals `offsetSnap`.
        public var offsetSnapNow: SIMD2<Float>? = nil
        /// `El.paintContainedSelf` above: `(rest origin, live - rest)` in points
        /// (`PaintState::self_origin_delta`, `98a4aa3a1`). Zero outside such a subtree.
        public var selfOrigin: SIMD2<Float> = .zero
        public var selfDelta: SIMD2<Float> = .zero

        public init() {}

        /// Device-pixel rigid translation (`rigid * scale + SIMD2(0, snapPhasePx)`).
        @inline(__always)
        public func rigidPixels(scale: Float) -> SIMD2<Float> {
            if !inScroll && snapPhasePx == 0 && phaseError == 0 && scrollRigidError == 0 {
                let x = rigid.x * scale
                // Containment and replay must resolve the same half-quantum
                // boundary, including a horizontal scroll crossing zero.
                let quantized = rigidGliding.x || contain.x != 0
                return SIMD2<Float>(quantized ? PixelSnap.quantizePx(x) : x, rigid.y * scale + snapPhasePx)
            }
            let y = snapPhasePx == 0 && phaseError == 0 && scrollRigidError == 0
                ? PixelSnap.quantizePx(rigid.y * scale + snapPhasePx)
                : PixelSnap.quantizeWide((Double(rigid.y) + scrollRigidError) * Double(scale) + Double(snapPhasePx) + phaseError)
            return SIMD2(PixelSnap.quantizePx(rigid.x * scale), y)
        }

        /// A paint-only offset snap or `El.paintContainedSelf` origin reaches this subtree.
        public var carriesRigidSnap: Bool {
            offsetSnap != .zero || offsetSnapNow != nil || selfOrigin != .zero || selfDelta != .zero
        }

        mutating func scroll(_ axis: Int, by distance: Float) {
            guard distance != 0 else { return }
            let old = rigid[axis]
            rigid[axis] += distance
            if axis == 1 && inScroll {
                scrollRigidError += (Double(old) + Double(distance)) - Double(rigid.y)
            }
        }

        mutating func grow(_ dy: Float) {
            scroll(1, by: dy)
        }

        mutating func containAt(_ origin: SIMD2<Float>) {
            let old = rigid.y
            rigid = rigid - contain + origin
            if inScroll {
                scrollRigidError += (Double(old) - Double(contain.y) + Double(origin.y)) - Double(rigid.y)
            }
            steady = steady - contain + origin
            contain = origin
        }

        /// `El.paintContainedSelf` at this element's window-point origin `o` (`InhCold::contain_self`):
        /// a fresh containment root for the element and its subtree, so a nested `El.paintContained`
        /// cleanly replaces `o` without double-counting it.
        public mutating func containSelf(_ o: SIMD2<Float>) {
            rigid = o
            steady = o
            contain = o
            offsetSnap = .zero
            offsetSnapNow = nil
            resetScrollOrigin()
            parent = nil
        }

        /// An anchored overlay starts a fresh rigid unit. With `origin` (its gridded anchor
        /// position `(ax, ay)` in points, `1820cbf81`), the overlay's box, icons, shapes and text
        /// baselines move by one shared `round([ax, ay] * s)` shift across scroll, resize, zoom
        /// settle and re-commits.
        mutating func placeAtAnchor(origin: SIMD2<Float>? = nil) {
            rigid = .zero
            resetScrollOrigin()
            steady = .zero
            contain = .zero
            offsetSnap = .zero
            offsetSnapNow = nil
            selfOrigin = .zero
            selfDelta = .zero
            layer = 0
            parent = nil
            if let origin, origin.x.isFinite, origin.y.isFinite {
                rigid = origin
            }
        }
    }

    struct Glide: Sendable, Equatable {
        var rest: SIMD4<Float>
        var k: Float
        /// Resting edges in device px, less the rigid translation.
        var restPx: SIMD4<Float>
        var from: SIMD4<Float>
        var to: SIMD4<Float>
        var span: SIMD4<Float>
        var seen: UInt32
        /// The `paint_contained_self` resting origin (device px) this glide was computed against,
        /// or zero outside a `paintContainedSelf` subtree (`98a4aa3a1`).
        var selfOrigin: SIMD2<Float> = .zero
        /// Paint-only whole-pixel offset snap delta (device px) this glide was computed against (`798ef62cd`).
        var offD: SIMD2<Float> = .zero
        var follow: SIMD4<Float>
        var parent: SIMD4<Float>

        func at(edge k: Int, to: Float, m: Float, follow: Float) -> Float {
            to + (from[k] - to) * left(edge: k, m: m, follow: follow)
        }

        func left(edge k: Int, m: Float, follow: Float) -> Float {
            if abs(span[k]) > 1.0 / 64.0 {
                return (m / span[k]).clamped(to: -1.0...1.0)
            }
            return follow
        }
    }

    enum LayerPhase: Sendable, Equatable {
        case moving(last: Double)
        case rest(since: Double)
    }

    struct Layer: Sendable, Equatable {
        var rect: SIMD4<Float>
        var scale: Float
        var seen: UInt32
        var phase: LayerPhase
        var out0: (rect: SIMD4<Float>, weight: Float, scale: Float)
        var out1: (rect: SIMD4<Float>, weight: Float, scale: Float)

        static func == (lhs: Layer, rhs: Layer) -> Bool {
            lhs.rect == rhs.rect && lhs.seen == rhs.seen && lhs.phase == rhs.phase && lhs.scale == rhs.scale
                && lhs.out0.scale == rhs.out0.scale && lhs.out1.scale == rhs.out1.scale
                && lhs.out0.rect == rhs.out0.rect && lhs.out0.weight == rhs.out0.weight
                && lhs.out1.rect == rhs.out1.rect && lhs.out1.weight == rhs.out1.weight
        }
    }

    struct LayerSnap: Sendable, Equatable {
        var to: Float
        var near: Float
        var map0: SIMD4<Float>
        var w0: Float
        var map1: SIMD4<Float>
        var w1: Float
        var rigid: SIMD2<Float>
        var shift: SIMD2<Float> = .zero
        var shiftY: Float = 0

        static let none = LayerSnap(
            to: 0,
            near: 0,
            map0: PixelSnap.identityMap,
            w0: 0,
            map1: PixelSnap.identityMap,
            w1: 0,
            rigid: .zero
        )
    }

    public struct Glides: Sendable {
        var glides: [NodeId: Glide] = [:]
        var layers: [NodeId: Layer] = [:]
        var rigidTracks: [NodeId: RigidTrack] = [:]
        var settled = false
        var reducedMotion = false
        var cpuIntegerRigid = false
        var snappedY = false
        var retrying = false
        var now: [LayerSnap] = []
        var previousNow: [LayerSnap] = []
        var frame: UInt32 = 0
        var t: Double = 0
        var size: SIMD2<Float> = .zero
        var easing: Bool = false

        public init() {}

        public var isEasing: Bool { easing }

        public mutating func remove(id: NodeId) {
            glides.removeValue(forKey: id)
            layers.removeValue(forKey: id)
            rigidTracks.removeValue(forKey: id)
        }

        /// A repeated paint consumes the same wheel impulse. Preserve its
        /// snapped origins as well as the tracks observed on the first pass.
        mutating func resetPass() {
            now.removeAll(keepingCapacity: true)
            easing = false
        }

        public mutating func beginFrame(t: Double, size: SIMD2<Float>) {
            if retrying && self.t == t && self.size == size {
                resetPass()
                return
            }
            frame = frame &+ 1
            snappedY = false
            self.t = t
            self.size = size
            swap(&now, &previousNow)
            now.removeAll(keepingCapacity: true)
            easing = false
            let curFrame = frame
            settled = false
            if rigidTracks.count > 64 {
                rigidTracks = rigidTracks.filter { (curFrame &- $0.value.seen) < PixelSnap.keepFrames }
            }
            if !glides.isEmpty {
                glides = glides.filter { (curFrame &- $0.value.seen) < PixelSnap.keepFrames }
            }
            if !layers.isEmpty {
                layers = layers.filter { (curFrame &- $0.value.seen) < PixelSnap.keepFrames }
            }
        }

        func layerRigidY(_ layer: UInt32) -> Float? {
            layer > 0 && Int(layer) <= now.count ? now[Int(layer) - 1].rigid.y : nil
        }

        public mutating func layer(
            id: NodeId,
            r: SIMD4<Float>,
            unscaled: SIMD4<Float>,
            rigid: SIMD2<Float>,
            cached: Bool,
            scale: Float = 1,
            shiftIntY: Int64 = 0,
            shift: SIMD2<Float>? = nil
        ) -> UInt32 {
            let cur = SIMD4<Float>(
                r.x - rigid.x, Float(Double(r.y) - Double(rigid.y) - Double(shiftIntY)),
                r.z - rigid.x, Float(Double(r.w) - Double(rigid.y) - Double(shiftIntY))
            )
            let tNow = self.t
            let curFrame = self.frame
            var l = layers[id] ?? Layer(
                rect: cur, scale: scale,
                seen: curFrame,
                phase: .rest(since: -.infinity),
                out0: (cur, 0, scale),
                out1: (cur, 0, scale)
            )
            func eased(_ since: Double) -> Float {
                let x: Float = cached ? 1.0 : Float(((tNow - since) / PixelSnap.settleDuration).clamped(to: 0.0...1.0))
                return x * x * (3.0 - 2.0 * x)
            }
            let to: Float
            if settled {
                l.rect = cur
                l.scale = scale
                l.phase = .rest(since: -.infinity)
                l.out0 = (cur, 0, scale)
                l.out1 = (cur, 0, scale)
                to = 1
            } else if reach(affine(from: l.rect, to: cur, fromScale: l.scale, toScale: scale), size: size) > 1.0 / 256.0
                || (l.scale <= 1e-6) != (scale <= 1e-6) {
                if case .rest(let since) = l.phase {
                    let f = eased(since)
                    let a = (l.out0.rect, l.out0.weight * (1.0 - f), l.out0.scale)
                    let b = (l.out1.rect, l.out1.weight * (1.0 - f), l.out1.scale)
                    var outs = [(l.rect, f, l.scale), a, b]
                    outs.sort { $0.1 > $1.1 }
                    l.out0 = outs[0]
                    l.out1 = outs[1]
                }
                l.rect = cur
                l.scale = scale
                l.phase = .moving(last: tNow)
                to = 0.0
            } else {
                let since: Double
                switch l.phase {
                case .moving(let last): since = last
                case .rest(let s): since = s
                }
                l.phase = .rest(since: since)
                to = eased(since)
                if to == 1.0 {
                    l.out0 = (cur, 0, scale)
                    l.out1 = (cur, 0, scale)
                }
            }
            l.seen = curFrame
            layers[id] = l
            func outgoing(_ old: (rect: SIMD4<Float>, weight: Float, scale: Float)) -> (SIMD4<Float>, Float) {
                guard old.weight > 0, scale > 1e-6 else { return (PixelSnap.identityMap, 0) }
                return (affine(from: cur, to: old.rect, fromScale: scale, toScale: old.scale), old.weight * (1 - to))
            }
            let (m0, w0) = outgoing(l.out0)
            let (m1, w1) = outgoing(l.out1)
            let moved = max(far(r, unscaled), reach(scaleMap(from: unscaled, to: r, scale: scale), size: size))
            let near: Float = size.x <= 0 && size.y <= 0 && abs(scale - 1) > 1e-5 ? 0
                : ((1.0 - moved) / (1.0 - 1.0 / 16.0)).clamped(to: 0.0...1.0)
            now.append(LayerSnap(to: to, near: near, map0: m0, w0: w0, map1: m1, w1: w1,
                                 rigid: rigid, shift: shift ?? PixelSnap.roundedRigid(rigid),
                                 shiftY: Float(shiftIntY)))
            return UInt32(now.count)
        }

        public mutating func atRest(
            id: NodeId,
            r: SIMD4<Float>,
            rigid: SIMD2<Float>,
            parent: Parent?,
            capThin: Bool = false,
            shift: SIMD2<Float>? = nil
        ) -> (SIMD4<Float>, Parent?) {
            let effective = shift ?? PixelSnap.roundedRigid(rigid)
            if let p = parent,
               p.left != .zero,
               (0..<2).contains(where: { a in
                   resting(p.rest, axis: a, range: (r[a] - rigid[a], r[a + 2] - rigid[a])) != nil
               }) {
                let (out, newParent) = glide(id: id, motion: Motion(by: .zero, rest: r, k: 1.0), r: r, snap: .rigidOnly(rigid, capThin: capThin, shift: effective), parent: p)
                return (out, newParent)
            }
            if !glides.isEmpty {
                glides.removeValue(forKey: id)
            }
            let (out, rest) = PixelSnap.snapWithShiftCap(r, motion: .zero, rigid: rigid, shift: effective, parent: parent?.rest, capThin: capThin) { _, c in c }
            return (out, Parent(rest: rest, now: rest, left: .zero))
        }

        public mutating func snapped(
            id: NodeId,
            motion: Motion?,
            r: SIMD4<Float>,
            unscaled: SIMD4<Float>,
            rigid: SIMD2<Float>,
            layer: UInt32,
            scale sc: Float,
            parent: Parent?
        ) -> (SIMD4<Float>, Parent?) {
            snapped(id: id, motion: motion, r: r, unscaled: unscaled, snap: .rigidOnly(rigid), layer: layer, scale: sc, parent: parent)
        }

        /// `Glides::snapped` with the full rigid snap context (`RigidSnap`, `98a4aa3a1`/`798ef62cd`).
        public mutating func snapped(
            id: NodeId,
            motion: Motion?,
            r: SIMD4<Float>,
            unscaled: SIMD4<Float>,
            snap snapCtx: RigidSnap,
            layer: UInt32,
            scale sc: Float,
            parent: Parent?
        ) -> (SIMD4<Float>, Parent?) {
            let rigid = snapCtx.rigid
            let l = (layer > 0 && Int(layer - 1) < now.count) ? now[Int(layer - 1)] : LayerSnap.none
            let weight: Float = layer == 0
                ? ((1.0 - far(r, unscaled)) / (1.0 - 1.0 / 16.0)).clamped(to: 0.0...1.0)
                : l.near
            var out = r
            let plainParent = weight > 0 ? parent : nil
            var rest: Parent? = nil
            if weight > 0 {
                let snappedRect: SIMD4<Float>
                let atParent: Parent?
                switch motion {
                case nil:
                    (snappedRect, atParent) = atRest(id: id, r: unscaled, rigid: rigid, parent: plainParent, capThin: snapCtx.capThin, shift: snapCtx.shift)
                case .some(let m) where l.to == 0.0 || weight >= 1:
                    let (gOut, gAt) = glide(id: id, motion: m, r: unscaled, snap: snapCtx, parent: plainParent)
                    (snappedRect, atParent) = (gOut, gAt)
                case .some(let m):
                    (snappedRect, _) = PixelSnap.snapWithShiftCap(unscaled, motion: m.by, rigid: rigid, shift: snapCtx.shift, parent: nil, capThin: snapCtx.capThin) { _, c in c }
                    atParent = nil
                }
                rest = atParent
                for k in 0..<4 {
                    out[k] += (snappedRect[k] - r[k]) * weight
                }
            }
            if layer == 0 || weight >= 1 {
                return (out, rest)
            }

            let lr = l.rigid
            let layerRigid = SIMD2<Float>(
                lr[0] + (rigid[0] - lr[0]) * sc,
                lr[1] + (rigid[1] - lr[1]) * sc
            )
            var layerShift = PixelSnap.roundedRigid(layerRigid)
            for axis in 0..<2 {
                if abs(l.shift[axis] - PixelSnap.roundHalfUp(lr[axis])) > PixelSnap.rigidEpsilon ||
                    abs(snapCtx.shift[axis] - PixelSnap.roundHalfUp(rigid[axis])) > PixelSnap.rigidEpsilon {
                    layerShift[axis] = l.shift[axis] + (snapCtx.shift[axis] - l.shift[axis]) * sc
                }
            }
            var leftAmt: Float = 0
            for (map, w) in [(l.map0, l.w0), (l.map1, l.w1)] {
                if w <= 0 || weight >= 1.0 { continue }
                var m = SIMD4<Float>.zero
                for k in 0..<4 {
                    let a = k % 2
                    let base = lr[a] + (a == 1 ? l.shiftY : 0)
                    m[k] = (r[k] - base) * map[a * 2] + map[a * 2 + 1] + base
                }
                let localW = w * (1.0 - weight) * (1.0 - far(r, m)).clamped(to: 0.0...1.0)
                let (at, _) = PixelSnap.snapWithShiftCap(m, motion: .zero, rigid: layerRigid, shift: layerShift, parent: nil, capThin: snapCtx.capThin) { _, c in c }
                for k in 0..<4 {
                    let c = (at[k] - m[k]) * localW
                    out[k] += c
                    leftAmt = max(leftAmt, abs(c))
                }
            }

            let at: SIMD4<Float>
            switch motion {
            case .some(let m) where l.to > 0:
                let scaledMotion = Motion(by: m.by * sc, rest: m.rest, k: sc)
                at = glide(id: id, motion: scaledMotion, r: r, snap: .rigidOnly(layerRigid, capThin: snapCtx.capThin, shift: layerShift), parent: nil).0
            case nil where l.to > 0:
                at = atRest(id: id, r: r, rigid: layerRigid, parent: nil, capThin: snapCtx.capThin, shift: layerShift).0
            default:
                at = PixelSnap.snapWithShiftCap(r, motion: .zero, rigid: layerRigid, shift: layerShift, parent: nil, capThin: snapCtx.capThin) { _, c in c }.0
            }
            if l.to == 1.0 && weight == 0 {
                return (at, nil)
            }
            for k in 0..<4 {
                out[k] += (at[k] - r[k]) * (l.to * (1 - weight))
                leftAmt = max(leftAmt, abs(at[k] - r[k]) * (1.0 - l.to) * (1 - weight))
            }
            easing = easing || (leftAmt > 1.0 / 128.0)
            return (out, rest)
        }

        private mutating func glide(
            id: NodeId,
            motion m: Motion,
            r: SIMD4<Float>,
            snap snapCtx: RigidSnap,
            parent: Parent?
        ) -> (SIMD4<Float>, Parent) {
            let rigid = snapCtx.rigid
            let selfOrigin = snapCtx.selfOrigin
            let offDRest = snapCtx.offDRest
            let free = SIMD4<Float>(r[0] - rigid[0], r[1] - rigid[1], r[2] - rigid[0], r[3] - rigid[1])
            let follow = parent?.left ?? .zero
            let parentRest = parent?.rest.exact ?? .zero
            var g: Glide
            if let existing = glides[id], existing.rest == m.rest, existing.k == m.k,
               existing.selfOrigin == selfOrigin, existing.offD == offDRest {
                g = existing
                if g.parent != parentRest {
                    for k in 0..<4 where abs(g.span[k]) <= 1.0 / 64.0 {
                        g.from[k] = g.at(edge: k, to: g.to[k], m: 0, follow: g.follow[k])
                    }
                }
            } else {
                let prev = glides[id]
                // Only rebase across a `paintContainedSelf` origin change (`selfOrigin` or
                // `selfDelta` non-zero); ordinary scroll/growth glides keep `rPrev == rigid`.
                let rPrev: SIMD2<Float>
                if let prev, prev.selfOrigin != selfOrigin {
                    rPrev = rigid + (prev.selfOrigin - selfOrigin)
                } else if prev == nil, snapCtx.selfDelta != .zero {
                    rPrev = rigid + snapCtx.selfDelta
                } else {
                    rPrev = rigid
                }
                let shift: SIMD2<Float> = rPrev == rigid ? .zero : SIMD2<Float>(
                    (PixelSnap.roundHalfUp(rPrev[0]) - rPrev[0]) - (PixelSnap.roundHalfUp(rigid[0]) - rigid[0]),
                    (PixelSnap.roundHalfUp(rPrev[1]) - rPrev[1]) - (PixelSnap.roundHalfUp(rigid[1]) - rigid[1])
                )
                var from = SIMD4<Float>.zero
                if let prev {
                    let offShift = SIMD2<Float>(
                        PixelSnap.quantizePx(prev.offD[0] - offDRest[0]),
                        PixelSnap.quantizePx(prev.offD[1] - offDRest[1])
                    )
                    for k in 0..<4 {
                        let a = k % 2
                        from[k] = prev.at(edge: k, to: prev.to[k], m: (r[k] + offShift[a] - rPrev[a]) - prev.restPx[k], follow: prev.follow[k])
                            + shift[a] + offShift[a]
                    }
                } else {
                    let offShift = SIMD2<Float>(
                        PixelSnap.quantizePx(snapCtx.offDNow[0] - offDRest[0]),
                        PixelSnap.quantizePx(snapCtx.offDNow[1] - offDRest[1])
                    )
                    let pOffShift = SIMD2<Float>(
                        PixelSnap.quantizePx(snapCtx.parentOffShift[0]),
                        PixelSnap.quantizePx(snapCtx.parentOffShift[1])
                    )
                    let originShift = offShift - SIMD2(PixelSnap.quantizePx(snapCtx.offTravel.x),
                                                       PixelSnap.quantizePx(snapCtx.offTravel.y))
                    let parentTravel = SIMD2(PixelSnap.quantizePx(snapCtx.parentOffTravel.x),
                                             PixelSnap.quantizePx(snapCtx.parentOffTravel.y))
                    let rStart = originShift == .zero ? r : r + SIMD4(originShift.x, originShift.y, originShift.x, originShift.y)
                    let pNow: Rest? = parent.map { p in
                        if rPrev == rigid && pOffShift == .zero && parentTravel == .zero { return p.now }
                        var shifted = p.now
                        for k in 0..<4 {
                            let a = k % 2
                            shifted.exact[k] = p.now.exact[k] + (rigid[a] - rPrev[a]) + pOffShift[a] - parentTravel[a]
                            shifted.at[k] = p.now.at[k] + (PixelSnap.roundHalfUp(rigid[a]) - PixelSnap.roundHalfUp(rPrev[a])) - parentTravel[a]
                        }
                        return shifted
                    }
                    let c = PixelSnap.start(r: rStart, rigid: rPrev, parent: pNow, capThin: snapCtx.capThin)
                    for k in 0..<4 {
                        from[k] = c[k] + shift[k % 2] + offShift[k % 2]
                    }
                }
                let restPx = free - m.by
                g = Glide(
                    rest: m.rest,
                    k: m.k,
                    restPx: restPx,
                    from: from,
                    to: from,
                    span: m.by,
                    seen: 0,
                    selfOrigin: selfOrigin,
                    offD: offDRest,
                    follow: follow,
                    parent: parentRest
                )
            }

            let (out, rest) = PixelSnap.snapWithShiftCap(r, motion: m.by, rigid: rigid, shift: snapCtx.shift, parent: parent?.rest, capThin: snapCtx.capThin) { k, c in
                g.to[k] = c
                return g.at(edge: k, to: c, m: m.by[k], follow: follow[k])
            }
            g.seen = frame
            g.follow = follow
            g.parent = parentRest
            glides[id] = g
            let shiftX = snapCtx.shift.x
            let shiftY = snapCtx.shift.y
            let now = Rest(
                exact: free,
                at: SIMD4<Float>(out[0] - shiftX, out[1] - shiftY, out[2] - shiftX, out[3] - shiftY)
            )
            let leftVec = SIMD4<Float>(
                g.left(edge: 0, m: m.by[0], follow: follow[0]),
                g.left(edge: 1, m: m.by[1], follow: follow[1]),
                g.left(edge: 2, m: m.by[2], follow: follow[2]),
                g.left(edge: 3, m: m.by[3], follow: follow[3])
            )
            return (out, Parent(rest: rest, now: now, left: leftVec))
        }
    }

    // MARK: - Core Snapping Helpers

    /// Converts a point coordinate to the 1/64 device-pixel grid (`snap_px` in `build.rs`).
    @inline(__always)
    public static func snapPx(_ pt: Float, scale: Float) -> Float {
        (pt * scale * 64.0).rounded(.toNearestOrAwayFromZero) / 64.0
    }

    @inline(__always)
    public static func edgesPx(_ rect: MotionRect, scale: Float) -> SIMD4<Float> {
        SIMD4<Float>(
            snapPx(rect.left, scale: scale),
            snapPx(rect.top, scale: scale),
            snapPx(rect.right, scale: scale),
            snapPx(rect.bottom, scale: scale)
        )
    }

    /// Exact unquantized device-pixel edges for subtrees opting out of pixel snapping (`d9adc6b68`).
    @inline(__always)
    public static func unquantizedEdgesPx(_ rect: MotionRect, scale: Float) -> SIMD4<Float> {
        SIMD4<Float>(
            rect.left * scale,
            rect.top * scale,
            rect.right * scale,
            rect.bottom * scale
        )
    }

    /// Quantizes device px value onto 1/64 px grid (`(v * 64).round() / 64`).
    @inline(__always)
    public static func grid64(_ v: Float) -> Float {
        (v * 64.0).rounded(.toNearestOrAwayFromZero) / 64.0
    }

    /// Rounds half up on the device grid (`(v + 0.5).floor()`).
    @inline(__always)
    public static func roundHalfUp(_ v: Float) -> Float {
        (v + 0.5).rounded(.down)
    }

    /// `v` (device px) on the device grid inside a paint containment at `c` (`on_grid` in `content.rs`).
    @inline(__always)
    public static func onGrid(_ v: Float, contain c: Float) -> Float {
        roundHalfUp(v - c) + roundHalfUp(c)
    }

    /// How far a gliding box's top/left (device px) sits from its nearest whole pixel.
    @inline(__always)
    public static func textGlide(_ top: Float) -> Float {
        let g = top - top.rounded(.toNearestOrAwayFromZero)
        return abs(g) < 1.0 / 64.0 ? 0.0 : g
    }

    /// Snap the unscaled edge first, then halve the rule around the true midpoint.
    /// The distance field overestimates coverage of a subpixel box, so at 1× paint
    /// one whole pixel at half opacity. The original layout and hit box stay intact.
    public static func hairline(_ edges: SIMD4<Float>, exact: SIMD4<Float>) -> (SIMD4<Float>, Float) {
        let width = max(0, exact.z - exact.x)
        let height = max(0, exact.w - exact.y)
        let axis = height <= width ? 1 : 0
        let extent = quantizePx(min(width, height))
        let half = 0.5 * max(1, roundHalfUp(extent))
        var rule = edges
        if half < 1 {
            rule[axis + 2] = rule[axis] + 1
            return (rule, half)
        }
        rule[axis] += quantizePx(0.25 * extent)
        rule[axis + 2] = rule[axis] + half
        return (rule, 1)
    }

    /// Chromium CSS border/outline snapping (`pixel_snap::line_width`):
    /// under 1 px -> 1 px; above 1 px -> `(abs(w) + 1/64).floor().max(1)`, preserving sign and 0.
    @inline(__always)
    public static func lineWidth(_ w: Float) -> Float {
        if w == 0.0 || !w.isFinite {
            return w
        }
        return copysign(max(1.0, (abs(w) + 1.0 / 64.0).rounded(.down)), w)
    }

    /// Motion toward `rest` (`pixel_snap::motion`).
    public static func motion(
        rect: MotionRect,
        rest: MotionRect?,
        scale s: Float,
        anchored: Bool,
        growthRow: Bool
    ) -> Motion? {
        guard !anchored, let rest else { return nil }
        let a = SIMD4<Float>(rect.left, rect.top, rect.right, rect.bottom)
        let b = SIMD4<Float>(rest.left, rest.top, rest.right, rest.bottom)
        var by = (a - b) * s
        if growthRow {
            by[3] = by[1]
        }
        return Motion(by: by, rest: b, k: 1.0)
    }

    /// Like ``motion(rect:rest:scale:anchored:growthRow:)``, built from pre-snapped current and
    /// resting device-pixel edges so `rNow - by == rRest` bit-for-bit without ±1/64 px
    /// quantization drift when paint-only offset snapping shifts the exact rect before 1/64 px
    /// quantization (`pixel_snap::motion_from_px`, `e598e8f9b`).
    public static func motionFromPx(
        now rNow: SIMD4<Float>,
        rest rRest: SIMD4<Float>,
        restKey: MotionRect,
        growthRow: Bool
    ) -> Motion {
        var by = rNow - rRest
        if growthRow {
            by[3] = by[1]
        }
        return Motion(by: by, rest: SIMD4<Float>(restKey.left, restKey.top, restKey.right, restKey.bottom), k: 1.0)
    }

    // MARK: - Rigid snap context (`98a4aa3a1`, `798ef62cd`, `e598e8f9b`)

    /// Rigid pixel-snap context (device px) passed to ``Glides/snapped(id:motion:r:unscaled:snap:layer:scale:parent:)``
    /// (`pixel_snap::RigidSnap`).
    @inline(__always)
    static func roundedRigid(_ value: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(roundHalfUp(value.x), roundHalfUp(value.y))
    }

    public struct RigidSnap: Sendable, Equatable {
        public var shift: SIMD2<Float>
        public var offTravel: SIMD2<Float>
        public var parentOffTravel: SIMD2<Float>
        public var rigid: SIMD2<Float>
        /// `El.paintContainedSelf` resting origin (device px), zero outside such a subtree.
        public var selfOrigin: SIMD2<Float>
        /// `El.paintContainedSelf` live-minus-rest origin (device px).
        public var selfDelta: SIMD2<Float>
        /// Paint-only offset snap delta toward the offset's target (device px).
        public var offDRest: SIMD2<Float>
        /// Paint-only offset snap delta of the offset drawn now (device px).
        public var offDNow: SIMD2<Float>
        /// What an animating offset above shifts this node's paint by (device px).
        public var parentOffShift: SIMD2<Float>
        /// Only out-of-flow bars may cap a 0.5…1.5 pixel extent. In-flow
        /// siblings need identical rounded edges to meet without a seam.
        public var capThin: Bool

        public init(
            rigid: SIMD2<Float>,
            selfOrigin: SIMD2<Float> = .zero,
            selfDelta: SIMD2<Float> = .zero,
            offDRest: SIMD2<Float> = .zero,
            offDNow: SIMD2<Float> = .zero,
            parentOffShift: SIMD2<Float> = .zero,
            capThin: Bool = false,
            shift: SIMD2<Float>? = nil,
            offTravel: SIMD2<Float> = .zero,
            parentOffTravel: SIMD2<Float> = .zero
        ) {
            self.shift = shift ?? PixelSnap.roundedRigid(rigid)
            self.offTravel = offTravel
            self.parentOffTravel = parentOffTravel
            self.capThin = capThin
            self.rigid = rigid
            self.selfOrigin = selfOrigin
            self.selfDelta = selfDelta
            self.offDRest = offDRest
            self.offDNow = offDNow
            self.parentOffShift = parentOffShift
        }

        /// `RigidSnap::rigid_only`.
        public static func rigidOnly(_ rigid: SIMD2<Float>, capThin: Bool = false, shift: SIMD2<Float>? = nil) -> RigidSnap {
            RigidSnap(rigid: rigid, capThin: capThin, shift: shift)
        }
    }

    // `quantizePx` (`pixel_snap::quantize_px`) lives with the render helpers in RenderElAndRuntime.swift.

    /// Paint-only whole-pixel snap delta (device px) for one `El.offset` / `El.liveOffset` axis
    /// `v` (points) at `scale`: `round(v * scale) - v * scale`, or `0` for zero/non-finite
    /// (`pixel_snap::offset_delta_px`, `798ef62cd`).
    @inline(__always)
    public static func offsetDeltaPx(_ v: Float, scale: Float) -> Float {
        if v == 0 || !v.isFinite || scale <= 0 || !scale.isFinite { return 0 }
        return roundHalfUp(v * scale) - v * scale
    }

    /// Applies a paint-only offset snap delta `dRest` (device px) to exact unquantized edges
    /// `exactEdges` (points) before 1/64 px quantization, keeping `(base + off) * s + dRest` free of
    /// the ±0.5/64 quantization wobble of snapping `base + off` first (`pixel_snap::offset_snap_rect`).
    public static func offsetSnapRect(
        exactEdges: SIMD4<Float>,
        dRest: SIMD2<Float>,
        localSize: SIMD2<Float>,
        scale: Float
    ) -> SIMD4<Float> {
        var px = SIMD4<Float>(
            quantizePx(exactEdges[0] * scale + dRest[0]),
            quantizePx(exactEdges[1] * scale + dRest[1]),
            quantizePx(exactEdges[2] * scale + dRest[0]),
            quantizePx(exactEdges[3] * scale + dRest[1])
        )
        for axis in 0..<2 {
            let targetPx = quantizePx(localSize[axis] * scale)
            if abs((px[axis + 2] - px[axis]) - targetPx) < 1.0 / 32.0 {
                px[axis + 2] = px[axis] + targetPx
            }
        }
        return px
    }

    /// Anchored overlays snap as one rigid unit at their gridded anchor position
    /// (`anchor.rs::anchored_inh_at`, `1820cbf81`): returns `(grid(ax, s), grid(ay, s))`, or the
    /// raw position when it or the scale isn't finite and positive.
    @inline(__always)
    public static func anchorRigidOrigin(_ ax: Float, _ ay: Float, scale s: Float) -> SIMD2<Float> {
        guard ax.isFinite, ay.isFinite, s > 0, s.isFinite else { return SIMD2(ax, ay) }
        return SIMD2(Snap.grid(ax, scale: s), Snap.grid(ay, scale: s))
    }

    /// What a node's paint knows to resolve its rigid snap context (`build.rs`, the
    /// `paint_contained_self` and paint-only offset snap blocks of `98a4aa3a1` / `798ef62cd`).
    public struct NodeRigidInput: Sendable {
        /// Pixel snapping on here and above, and no turn.
        public var canSnap: Bool
        /// `El.pixelSnap(false)` here or above.
        public var snapDisabled: Bool = false
        /// Disable independent rounding for a local offset.
        public var snapOffset: Bool = true
        /// A flight (shared-element transition) paints this node.
        public var isFlight: Bool = false
        /// The node is anchored above another (`El.anchored`).
        public var anchored: Bool = false
        /// Its own scale is 1 and its anchors match (`unscaled` in `build.rs`).
        public var unscaled: Bool = true
        /// The inherited scale is 1 and inherited anchors match.
        public var inheritedUnitScale: Bool = true
        /// `El.paintContainedSelf` on this node.
        public var containSelf: Bool = false
        /// The node loops (`El.looping`), whose offsets are paint keyframes, not snapped targets.
        public var looping: Bool = false
        /// The node or an ancestor animates.
        public var animating: Bool = false
        /// `El.motionSnaps` here or above.
        public var steps: Bool = false
        /// Its resting window origin in points (`Scene::rest(id)` plus inherited `dx, dy`), when moving.
        public var restOrigin: SIMD2<Float>? = nil
        /// Its drawn window origin in points (`raw_edges[0..1]`).
        public var rawOrigin: SIMD2<Float> = .zero
        /// An animating `El.pressOffset`'s residual (points).
        public var pressBy: SIMD2<Float> = .zero
        /// Its `prop::OFFSET` now (points), `nil` without one.
        public var offsetNow: SIMD2<Float>? = nil
        /// Its `prop::OFFSET` target (points) while animating.
        public var offsetTarget: SIMD2<Float>? = nil
        public var offsetAnimating: Bool = false

        public init(canSnap: Bool) {
            self.canSnap = canSnap
        }
    }

    /// A node's resolved rigid snap state (`build.rs`).
    public struct NodeRigid: Sendable, Equatable {
        /// `(rest origin, live - rest)` in points, which its children inherit.
        public var selfOrigin: SIMD2<Float> = .zero
        public var selfDelta: SIMD2<Float> = .zero
        public var offDRest: SIMD2<Float> = .zero
        public var offDNow: SIMD2<Float> = .zero
        public var parentOffShift: SIMD2<Float> = .zero
        public var offTravel: SIMD2<Float> = .zero
        public var parentOffTravel: SIMD2<Float> = .zero
        /// Its own offset (or containment) already sits on whole device pixels, so its text keeps
        /// `exact_off` rather than moving with the box (`own_offset_snapped`).
        public var ownOffsetSnapped: Bool = false
        /// Preserve the authored offset but still use ordinary text snapping
        /// for descendants on an untransformed grid.
        public var preservesOffset: Bool = false
        /// `El.paintContainedSelf` established the containment here.
        public var selfContained: Bool = false

        public init() {}

        /// The rigid context for ``Glides/snapped(id:motion:r:unscaled:snap:layer:scale:parent:)``
        /// with `rigid` the device-px rigid translation (`Inherit.rigidPixels`).
        public func context(rigid: SIMD2<Float>, scale s: Float, capThin: Bool = false, shift: SIMD2<Float>? = nil) -> RigidSnap {
            RigidSnap(
                rigid: rigid,
                selfOrigin: selfOrigin * s,
                selfDelta: selfDelta * s,
                offDRest: offDRest,
                offDNow: offDNow,
                parentOffShift: parentOffShift,
                capThin: capThin,
                shift: shift,
                offTravel: offTravel,
                parentOffTravel: parentOffTravel
            )
        }

        /// The exact device-px edges this node paints from (`r_paint_exact`): `rExact` shifted by
        /// the paint-only offset snap delta. `exactEdges` (points, with inherited `dx, dy` and a
        /// growth row's height applied) keeps the shift free of 1/64 px drift when known.
        public func paintExact(
            _ rExact: SIMD4<Float>,
            exactEdges: SIMD4<Float>?,
            localSize: SIMD2<Float>,
            scale s: Float,
            snapDisabled: Bool
        ) -> SIMD4<Float> {
            if offDRest == .zero || snapDisabled { return rExact }
            if let exactEdges {
                return PixelSnap.offsetSnapRect(exactEdges: exactEdges, dRest: offDRest, localSize: localSize, scale: s)
            }
            return SIMD4<Float>(rExact[0] + offDRest[0], rExact[1] + offDRest[1], rExact[2] + offDRest[0], rExact[3] + offDRest[1])
        }

        /// An `El.offset` here that does not snap (press offset, or in a scaled/rotated/opted-out
        /// subtree): its text moves with its box (`un_snapped_offset`).
        public func unSnappedOffset(hasOffset: Bool) -> Bool {
            hasOffset && !ownOffsetSnapped && !preservesOffset
        }

        /// What this node hands its children (`next_cold.snap_offset`, `offset_snap_now[i]`,
        /// `self_origin_delta[i]`). `cover` is true when it opens a flight cover.
        public func handDown(to child: inout Inherit, cover: Bool) {
            child.offsetSnap = cover ? .zero : offDRest
            child.offsetSnapNow = (!cover && offDNow != offDRest) ? offDNow : nil
            if cover {
                child.selfOrigin = .zero
                child.selfDelta = .zero
            } else {
                child.selfOrigin = selfOrigin
                child.selfDelta = selfDelta
            }
        }
    }

    /// Resolves node `input`'s rigid snap state against its inherited `snap`, applying
    /// `El.paintContainedSelf`'s fresh containment to `snap` (`build.rs`, `98a4aa3a1` / `798ef62cd`).
    public static func resolveNodeRigid(_ input: NodeRigidInput, snap: inout Inherit, scale s: Float) -> NodeRigid {
        var out = NodeRigid()
        if !input.anchored && !input.isFlight {
            out.selfOrigin = snap.selfOrigin
            out.selfDelta = snap.selfDelta
        }
        let offGuard = input.snapDisabled || !input.canSnap || input.isFlight || input.anchored
        out.offDRest = offGuard ? .zero : snap.offsetSnap
        out.offDNow = offGuard ? .zero : (snap.offsetSnapNow ?? out.offDRest)
        out.parentOffShift = out.offDNow - out.offDRest
        let plainGrid = input.canSnap && !input.snapDisabled && !input.isFlight && snap.layer == 0 && input.inheritedUnitScale
        if plainGrid && !input.anchored && input.containSelf {
            let pressBy = input.steps ? SIMD2<Float>.zero : input.pressBy
            let restOrigin = (input.animating && !input.steps) ? input.restOrigin : nil
            let o = (restOrigin ?? input.rawOrigin) - pressBy
            if o.x.isFinite && o.y.isFinite {
                let restO = SIMD2<Float>(Snap.grid(o.x, scale: s), Snap.grid(o.y, scale: s))
                let liveO = SIMD2<Float>(Snap.grid(input.rawOrigin.x, scale: s), Snap.grid(input.rawOrigin.y, scale: s))
                snap.containSelf(restO)
                out.selfOrigin = restO
                out.selfDelta = liveO - restO
                out.offDRest = .zero
                out.offDNow = .zero
                out.parentOffShift = .zero
                out.ownOffsetSnapped = true
                out.selfContained = true
            }
        }
        out.preservesOffset = !input.snapOffset && plainGrid && input.unscaled
        if !out.selfContained && input.snapOffset && plainGrid && input.unscaled && !input.looping, let offNow = input.offsetNow {
            let offTarget = input.offsetAnimating ? (input.offsetTarget ?? offNow) : offNow
            let dNow = SIMD2<Float>(offsetDeltaPx(offNow.x, scale: s), offsetDeltaPx(offNow.y, scale: s))
            let dRest = (input.anchored && input.offsetAnimating)
                ? dNow
                : SIMD2<Float>(offsetDeltaPx(offTarget.x, scale: s), offsetDeltaPx(offTarget.y, scale: s))
            out.offDRest += dRest
            out.offDNow += dNow
            out.ownOffsetSnapped = true
        }
        return out
    }

    /// Whether a box paints a visible fill/border/gradient that its children's gaps show against.
    public static func frames<State>(
        _ el: borrowing El<State>,
        effectiveFill: Color? = nil,
        effectiveBorder: Color? = nil
    ) -> Bool {
        let fillAlpha = (effectiveFill ?? el.background).a
        let borderColorAlpha = (effectiveBorder ?? el.borderColor).a
        let hasBorder = (el.borderWidth > 0 || el.borderSides != nil) && borderColorAlpha > 0
        return fillAlpha > 0
            || (el.hoverBg?.a ?? 0) > 0
            || (el.pressBg?.a ?? 0) > 0
            || el.gradient != nil
            || hasBorder
    }

    /// Edge-based pixel snapping (`pixel_snap::snap`).
    public static func snap(
        _ r: SIMD4<Float>,
        motion: SIMD4<Float>,
        rigid: SIMD2<Float>,
        parent: Rest?,
        capThin: Bool = false,
        ease: (Int, Float) -> Float
    ) -> (SIMD4<Float>, Rest) {
        snapWithShiftCap(r, motion: motion, rigid: rigid, shift: SIMD2(roundHalfUp(rigid.x), roundHalfUp(rigid.y)),
                         parent: parent, capThin: capThin, ease: ease)
    }

    /// Snap local geometry once, then apply the common translation of the moving subtree.
    public static func snapWithShift(
        _ r: SIMD4<Float>, motion: SIMD4<Float>, rigid: SIMD2<Float>, shift: SIMD2<Float>,
        parent: Rest?, ease: (Int, Float) -> Float
    ) -> (SIMD4<Float>, Rest) {
        snapWithShiftCap(r, motion: motion, rigid: rigid, shift: shift, parent: parent, capThin: false, ease: ease)
    }

    static func snapWithShiftCap(
        _ r: SIMD4<Float>, motion: SIMD4<Float>, rigid: SIMD2<Float>, shift: SIMD2<Float>,
        parent: Rest?, capThin: Bool, ease: (Int, Float) -> Float
    ) -> (SIMD4<Float>, Rest) {
        var out = r
        var rest = Rest.zero
        for axis in 0..<2 {
            let a = axis
            let b = axis + 2
            let restA = grid64(r[a] - motion[a] - rigid[axis])
            let restB = grid64(r[b] - motion[b] - rigid[axis])
            rest.exact[a] = restA
            rest.exact[b] = restB
            rest.at[a] = restA
            rest.at[b] = restB
            if restB - restA < 0.5 {
                continue
            }
            let translated = shift[axis]
            let lo: Float
            let hi: Float
            if let parent, let centred = resting(parent, axis: axis, range: (restA, restB)) {
                (lo, hi) = centred
            } else {
                lo = roundHalfUp(restA)
                hi = capThin && restB - restA <= 1.5 ? lo + 1 : max(roundHalfUp(restB), lo + 1)
            }
            rest.at[a] = lo
            rest.at[b] = hi
            for (k, rEdge, atEdge) in [(a, restA, lo), (b, restB, hi)] {
                let c = atEdge - rEdge
                let eased = ease(k, c)
                out[k] = (eased == c ? atEdge : rEdge + eased) + translated + motion[k]
            }
        }
        return (out, rest)
    }

    private static func start(r: SIMD4<Float>, rigid: SIMD2<Float>, parent: Rest?, capThin: Bool) -> SIMD4<Float> {
        var now = SIMD4<Float>.zero
        _ = snap(r, motion: .zero, rigid: rigid, parent: nil, capThin: capThin) { k, c in
            now[k] = c
            return c
        }
        guard let p = parent else { return now }
        for axis in 0..<2 {
            let a = axis
            let b = axis + 2
            let ra = r[a] - rigid[axis]
            let rb = r[b] - rigid[axis]
            if rb - ra < 0.5 { continue }
            if let (lo, hi) = centred(p, edges: (a, b), range: (ra, rb), slack: 1.0) {
                let w = 1.0 - abs((ra - p.exact[a]) - (p.exact[b] - rb))
                now[a] += (lo - ra - now[a]) * w
                now[b] += (hi - rb - now[b]) * w
            }
        }
        return now
    }

    private static func resting(_ parent: Rest, axis: Int, range: (Float, Float)) -> (Float, Float)? {
        let a = axis
        let b = axis + 2
        if parent.at[a].truncatingRemainder(dividingBy: 1.0) != 0.0
            || parent.at[b].truncatingRemainder(dividingBy: 1.0) != 0.0 {
            return nil
        }
        return centred(parent, edges: (a, b), range: range, slack: 1.0 / 16.0)
    }

    private static func centred(
        _ parent: Rest,
        edges: (Int, Int),
        range: (Float, Float),
        slack: Float
    ) -> (Float, Float)? {
        let (a, b) = edges
        let (ra, rb) = range
        let (pa, pb) = (parent.exact[a], parent.exact[b])
        let (qa, qb) = (parent.at[a], parent.at[b])
        if abs((ra - pa) - (pb - rb)) >= slack {
            return nil
        }
        let gap = roundHalfUp((qb - qa - (rb - ra)) / 2.0)
        return (qb - qa - 2.0 * gap >= 1.0) ? (qa + gap, qb - gap) : nil
    }

    private static func far(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        max(
            max(abs(a[0] - b[0]), abs(a[1] - b[1])),
            max(abs(a[2] - b[2]), abs(a[3] - b[3]))
        )
    }

    private static func scaleMap(from: SIMD4<Float>, to: SIMD4<Float>, scale: Float) -> SIMD4<Float> {
        guard scale.isFinite else { return identityMap }
        func mid(_ e: SIMD4<Float>, _ a: Int) -> Double { 0.5 * (Double(e[a]) + Double(e[a + 2])) }
        return SIMD4(scale, Float(mid(to, 0) - mid(from, 0) * Double(scale)),
                     scale, Float(mid(to, 1) - mid(from, 1) * Double(scale)))
    }

    private static func affine(from: SIMD4<Float>, to: SIMD4<Float>, fromScale: Float, toScale: Float) -> SIMD4<Float> {
        var map = identityMap
        for a in 0..<2 {
            let w = from[a + 2] - from[a]
            let toW = to[a + 2] - to[a]
            let k: Float = abs(w) > 1e-3 ? toW / w : (fromScale > 1e-6 && toScale.isFinite ? toScale / fromScale : 1)
            map[a * 2] = k
            map[a * 2 + 1] = Float(Double(to[a]) - Double(from[a]) * Double(k))
        }
        return map
    }

    private static func reach(_ map: SIMD4<Float>, size: SIMD2<Float>) -> Float {
        let m0 = max(abs(map[1]), abs((map[0] - 1.0) * size[0] + map[1]))
        let m1 = max(abs(map[3]), abs((map[2] - 1.0) * size[1] + map[3]))
        return max(m0, m1)
    }
}
