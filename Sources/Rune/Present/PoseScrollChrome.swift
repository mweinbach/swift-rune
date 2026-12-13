import RuneMotion

/// Immutable paint metrics captured from the native vertical scroll indicator.
public struct VerticalNativeChromeSpec: Sendable, Equatable {
    public var viewportSize: SIMD2<Float>
    public var maxScroll: SIMD2<Float>
    public var stripWidth: Float
    public var thumbWidth: Float
    public var widestWidth: Float
    public var edgeGap: Float
    public var topOffset: Float
    public var endOffset: Float
    public var inset: Float
    public var minThumb: Float
    public var clearBorder: Float
    public var devicePixels: Float
    public var gutter: Bool
    public var centered: Bool
    public var thumbOnly: Bool
    public var rtl: Bool

    public init(viewportSize: SIMD2<Float>, maxScroll: SIMD2<Float>, stripWidth: Float, thumbWidth: Float,
                widestWidth: Float, edgeGap: Float = 0, topOffset: Float = 0, endOffset: Float = 0,
                inset: Float = 0, minThumb: Float = 0, clearBorder: Float = 0, devicePixels: Float = 0,
                gutter: Bool = false, centered: Bool = false, thumbOnly: Bool = false, rtl: Bool = false) {
        self.viewportSize = viewportSize
        self.maxScroll = maxScroll
        self.stripWidth = stripWidth
        self.thumbWidth = thumbWidth
        self.widestWidth = widestWidth
        self.edgeGap = edgeGap
        self.topOffset = topOffset
        self.endOffset = endOffset
        self.inset = inset
        self.minThumb = minThumb
        self.clearBorder = clearBorder
        self.devicePixels = devicePixels
        self.gutter = gutter
        self.centered = centered
        self.thumbOnly = thumbOnly
        self.rtl = rtl
    }
}

/// Scrollbar paint lanes can contain packed non-numeric bits.
private struct PoseInstance: Sendable, Equatable {
    var wrappedValue: RenderInstance?

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs.wrappedValue, rhs.wrappedValue) {
        case (nil, nil): true
        case let (.some(a), .some(b)): presentInstanceEqual(a, b)
        default: false
        }
    }
}

public struct ArmedScrollChrome: Sendable, Equatable {
    public var spec: VerticalNativeChromeSpec
    public var outerOrigin: SIMD2<Double>
    public var pinhDxy: SIMD2<Float>
    public var pinhRigid: SIMD2<Float>
    public var hitClipPt: SIMD4<Float>
    public var dpiScale: Float
    public var armLogicalScrollY: Float
    public var armBaseScrollY: Float
    public var overlay: Bool
    public var trackNode: NodeId
    public var slotNode: NodeId
    public var thumbNode: NodeId
    public var pressNode: NodeId
    public var baseThumbSlot: UInt32?
    private var thumb = PoseInstance()
    public var thumbTemplate: RenderInstance? {
        get { thumb.wrappedValue }
        set { thumb.wrappedValue = newValue }
    }

    public init(spec: VerticalNativeChromeSpec, outerOrigin: SIMD2<Double> = .zero,
                pinhDxy: SIMD2<Float> = .zero, pinhRigid: SIMD2<Float> = .zero, hitClipPt: SIMD4<Float>,
                dpiScale: Float = 1, armLogicalScrollY: Float = 0, armBaseScrollY: Float = 0,
                overlay: Bool = false, trackNode: NodeId = NodeId(0), slotNode: NodeId = NodeId(0),
                thumbNode: NodeId = NodeId(0), pressNode: NodeId = NodeId(0), baseThumbSlot: UInt32? = nil,
                thumbTemplate: RenderInstance? = nil) {
        self.spec = spec
        self.outerOrigin = outerOrigin
        self.pinhDxy = pinhDxy
        self.pinhRigid = pinhRigid
        self.hitClipPt = hitClipPt
        self.dpiScale = dpiScale
        self.armLogicalScrollY = armLogicalScrollY
        self.armBaseScrollY = armBaseScrollY
        self.overlay = overlay
        self.trackNode = trackNode
        self.slotNode = slotNode
        self.thumbNode = thumbNode
        self.pressNode = pressNode
        self.baseThumbSlot = baseThumbSlot
        self.thumbTemplate = thumbTemplate
    }
}

public struct EvaluatedScrollChrome: Sendable, Equatable {
    public var logicalScrollY: Float
    public var shows: Bool
    public var trackLocalRect: SIMD4<Float>
    public var slotLocalRect: SIMD4<Float>
    public var thumbLocalRect: SIMD4<Float>
    public var slotDrawnXywhPt: SIMD4<Float>
    public var thumbDrawnXywhPt: SIMD4<Float>
    public var pressDrawnXywhPt: SIMD4<Float>
    public var pressHitRectPt: SIMD4<Float>
    private var thumb = PoseInstance()
    public var thumbInstance: RenderInstance? {
        get { thumb.wrappedValue }
        set { thumb.wrappedValue = newValue }
    }

    public init(logicalScrollY: Float, shows: Bool, trackLocalRect: SIMD4<Float>, slotLocalRect: SIMD4<Float>,
                thumbLocalRect: SIMD4<Float>, slotDrawnXywhPt: SIMD4<Float>, thumbDrawnXywhPt: SIMD4<Float>,
                pressDrawnXywhPt: SIMD4<Float>, pressHitRectPt: SIMD4<Float>,
                thumbInstance: RenderInstance? = nil) {
        self.logicalScrollY = logicalScrollY
        self.shows = shows
        self.trackLocalRect = trackLocalRect
        self.slotLocalRect = slotLocalRect
        self.thumbLocalRect = thumbLocalRect
        self.slotDrawnXywhPt = slotDrawnXywhPt
        self.thumbDrawnXywhPt = thumbDrawnXywhPt
        self.pressDrawnXywhPt = pressDrawnXywhPt
        self.pressHitRectPt = pressHitRectPt
        self.thumbInstance = thumbInstance
    }
}

extension VerticalNativeChromeSpec {
    fileprivate func verticalThumb(maxY: Float, offset: Float, trackLength: Float) -> (top: Float, length: Float) {
        let shown = viewportSize.y
        let fraction = maxY > 0 ? min(1, max(0, offset / maxY)) : 0
        if devicePixels > 0 {
            let track = (trackLength * devicePixels).rounded()
            let size = (track * shown / max(1, shown + maxY)).rounded()
            let length = min(track, max((minThumb * devicePixels).rounded(), size))
            let position = (track - length) * fraction
            let top: Float = position > 0 && position < 1 ? 1 : position.rounded(.towardZero)
            return (top / devicePixels, length / devicePixels)
        }
        let length = min(trackLength, max(minThumb, trackLength * shown / max(1, shown + maxY)))
        return ((trackLength - length) * fraction, length)
    }
}

extension ArmedScrollChrome {
    public func logicalScrollYForSample(_ sampleScrollY: Float) -> Float {
        abs(sampleScrollY - armBaseScrollY) <= 1e-4 ? armLogicalScrollY : sampleScrollY
    }

    public func gpuThumbSlot(prefixEnd: UInt32, retainedLen: UInt32) -> UInt32? {
        guard let base = baseThumbSlot else { return nil }
        if base < prefixEnd { return base }
        let (value, overflow) = base.addingReportingOverflow(retainedLen)
        return overflow ? nil : value
    }

    /// Returns nil if the native thumb would appear, disappear or change paint
    /// class. In these cases we need fresh paint instead of an in-place update.
    public func evaluate(_ logicalScrollY: Float) -> EvaluatedScrollChrome? {
        guard logicalScrollY.isFinite, dpiScale.isFinite, dpiScale > 0,
              outerOrigin.x.isFinite, outerOrigin.y.isFinite else { return nil }
        let maxY = max(0, spec.maxScroll.y)
        guard logicalScrollY >= -0.01, logicalScrollY <= maxY + 0.01 else { return nil }
        let offset = min(maxY, max(0, logicalScrollY))
        let length = spec.viewportSize.y - spec.topOffset - 2 * spec.inset
        let shows = maxY > 0.5 && length >= spec.minThumb
        guard shows == (baseThumbSlot != nil), shows == (thumbTemplate != nil) else { return nil }
        let raw = spec.verticalThumb(maxY: maxY, offset: offset, trackLength: max(0, length))
        let top = raw.top + spec.clearBorder
        let height = shows ? max(0, raw.length - 2 * spec.clearBorder) : 0

        func flowed(x: Float, y: Float, w: Float, h: Float, within: Float) -> SIMD4<Float> {
            SIMD4(spec.rtl ? within - x - w : x, y, w, h)
        }
        let sw = spec.stripWidth, ww = spec.widestWidth, tw = spec.thumbWidth
        let start = spec.viewportSize.x - spec.endOffset - (spec.gutter ? 0 : sw)
        let track = flowed(x: start, y: spec.topOffset + spec.inset, w: sw,
                           h: shows ? length : 0, within: spec.viewportSize.x)
        let slotX = spec.centered ? (sw - ww) * 0.5 : sw - spec.edgeGap - ww
        let slot = flowed(x: spec.thumbOnly ? 0 : slotX, y: top,
                          w: spec.thumbOnly ? sw : ww, h: height, within: sw)
        let thumbX = spec.centered ? (ww - tw) * 0.5 : ww - tw
        let thumb = flowed(x: spec.thumbOnly ? sw - spec.edgeGap - tw : thumbX, y: 0,
                           w: tw, h: height, within: spec.thumbOnly ? sw : ww)

        func origin(_ o: SIMD2<Double>, _ r: SIMD4<Float>) -> SIMD2<Double> {
            o + SIMD2(Double(r.x), Double(r.y))
        }
        let trackOrigin = origin(outerOrigin, track)
        let slotOrigin = origin(trackOrigin, slot)
        let slotBox = snapBox(slotOrigin, slot)
        let thumbBox = snapBox(origin(slotOrigin, thumb), thumb)
        let press = spec.thumbOnly ? slotBox : snapBox(trackOrigin, track)
        let hit = SIMD4(max(press.rect.x, hitClipPt.x), max(press.rect.y, hitClipPt.y),
                        min(press.rect.z, hitClipPt.z), min(press.rect.w, hitClipPt.w))
        var instance = thumbTemplate
        if let template = thumbTemplate {
            guard template.primitiveKind == .rect, template.fade == .zero,
                  thumbBox.pixels.z > 0, thumbBox.pixels.w > 0 else { return nil }
            instance?.rect = thumbBox.pixels
        }
        return EvaluatedScrollChrome(
            logicalScrollY: offset, shows: shows, trackLocalRect: track, slotLocalRect: slot,
            thumbLocalRect: thumb, slotDrawnXywhPt: slotBox.drawn, thumbDrawnXywhPt: thumbBox.drawn,
            pressDrawnXywhPt: press.drawn, pressHitRectPt: hit, thumbInstance: instance
        )
    }

    public func buildPoseQuads(prefixEnd: UInt32, retainedLen: UInt32,
                               totalInstances: UInt32, sampleScrollY: Float) throws(PoseRejectReason)
        -> (quads: [PoseChromeQuad], count: UInt8, evaluated: EvaluatedScrollChrome) {
        guard let evaluated = evaluate(logicalScrollYForSample(sampleScrollY)) else { throw .unsupportedSubtree }
        guard let instance = evaluated.thumbInstance else { return ([], 0, evaluated) }
        guard let slot = gpuThumbSlot(prefixEnd: prefixEnd, retainedLen: retainedLen), slot < totalInstances,
              slot < prefixEnd || slot >= presentAdding(prefixEnd, retainedLen) else { throw .unsupportedSubtree }
        return ([PoseChromeQuad(slot: slot, instance: instance)], 1, evaluated)
    }

    public static func pressPresentRect(_ evaluated: EvaluatedScrollChrome) -> PresentRect? {
        let r = evaluated.pressHitRectPt
        guard r.z > r.x, r.w > r.y else { return nil }
        return .fromEdges(r.x, r.y, r.z, r.w)
    }

    /// Quantize both resting edges before applying the rounded rigid shift.
    /// The press region keeps subpixel geometry, as in the main paint walk.
    private func snapBox(_ origin: SIMD2<Double>, _ local: SIMD4<Float>)
        -> (pixels: SIMD4<Float>, drawn: SIMD4<Float>, rect: SIMD4<Float>) {
        let box = MotionRect.fromXYWH(Float(origin.x), Float(origin.y), max(0, local.z), max(0, local.w))
        let snapped = Snap.rect(box, scale: dpiScale)
        var rect = SIMD4(snapped.left, snapped.top, snapped.right, snapped.bottom)
        var exact = SIMD4<Float>.zero
        for i in 0..<4 {
            rect[i] += pinhDxy[i % 2]
            exact[i] = Snap.grid(rect[i], scale: dpiScale) * dpiScale
        }
        func grid(_ v: Float) -> Float { (v * 64).rounded() / 64 }
        func halfUp(_ v: Float) -> Float { (v + 0.5).rounded(.down) }

        var pixels = exact
        for axis in 0..<2 {
            let raw = pinhRigid[axis] * dpiScale
            let rigid = abs(raw) < 131_072 ? grid(raw) + 0 : raw
            let restA = grid(exact[axis] - rigid), restB = grid(exact[axis + 2] - rigid)
            if restB - restA >= 0.5 {
                let shift = halfUp(rigid)
                let lo = halfUp(restA), hi = max(lo + 1, halfUp(restB))
                pixels[axis] = lo + shift
                pixels[axis + 2] = hi + shift
            }
        }
        func xywh(_ r: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(r.x, r.y, max(0, r.z - r.x), max(0, r.w - r.y))
        }
        return (xywh(pixels), xywh(exact) / dpiScale, rect)
    }
}
