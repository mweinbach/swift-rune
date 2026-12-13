import RuneMotion

/// A typed drawn-rect destination makes it possible to reproject a read-only
/// value without invoking a user callback or scheduling another layout.
enum DrawnRectSink: Equatable {
    case rect(Live<MotionRect>)
    case vector(Live<SIMD4<Float>>)

    // Distinct destinations can hold identical coordinates during memo
    // verification, so compare the underlying source identities.
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.rect(a), .rect(b)): a.source === b.source
        case let (.vector(a), .vector(b)): a.source === b.source
        default: false
        }
    }

    var hasActiveSubscribers: Bool {
        switch self {
        case let .rect(target): target.hasActiveSubscribers()
        case let .vector(target): target.hasActiveSubscribers()
        }
    }

    func writeQuiet(_ base: MotionRect, dx: Float, dy: Float) {
        guard !hasActiveSubscribers else { return }
        switch self {
        case let .rect(target):
            target.storeQuiet(.fromXYWH(base.left + dx, base.top + dy, base.width, base.height))
        case let .vector(target):
            target.storeQuiet(SIMD4(base.left + dx, base.top + dy, base.width, base.height))
        }
    }
}

struct RetainedDrawnRectGroup {
    var layer: RetainedLayerId
    var baseScrollOffset: Vec2
    var entries: Range<Int>
}

extension Runtime {
    func captureRetainedDrawnRects(_ cap: OpenRetainedCapture, drawn: FrameGeometry<MotionRect>) {
        guard !layoutObservers.drawnRect.isEmpty, let paint = retainedPaint else { return }
        let root = cap.nodeIndex
        let skipRoot = cap.fixedViewportBox || !flatNodes[root].el.layout.scrollAxes.isEmpty
        let range = (root + (skipRoot ? 1 : 0))..<retainedSubtreeEnd(root)
        let start = paint.drawnRectEntries.count
        for index in layoutObservers.drawnRect where range.contains(index) {
            let node = flatNodes[index]
            guard !node.isHidden, !subtreeExiting(index),
                  let base = drawn[node.path], base != .zero, let sink = node.el.handlers.drawnRectSink,
                  !sink.hasActiveSubscribers else { continue }
            paint.drawnRectEntries.append((base, sink))
        }
        let end = paint.drawnRectEntries.count
        if end > start {
            paint.drawnRectGroups.append(.init(layer: cap.spec.id, baseScrollOffset: cap.bakedScrollOffset,
                                               entries: start..<end))
        }
    }

    var capturedDrawnRectsUnsubscribed: Bool {
        guard let paint = retainedPaint else { return true }
        return paint.drawnRectEntries.allSatisfy { !$0.1.hasActiveSubscribers }
    }

    func syncCapturedDrawnRectsLatest() {
        guard retainedPaint?.drawnRectGroups.isEmpty == false, let frame = presentBridge?.latestFrame else { return }
        syncCapturedDrawnRects(frame)
    }

    func syncCapturedDrawnRects(_ frame: PresentedFrame, plan: PosePlan? = nil) {
        guard let paint = retainedPaint, !paint.drawnRectGroups.isEmpty else { return }
        let scale = pixelScale > 0 && pixelScale.isFinite ? pixelScale : presentScale(frame.dpiScale)
        for group in paint.drawnRectGroups {
            guard let sample = frame.layer(group.layer) else { continue }
            let delta: Vec2
            if let plan, plan.layerId == group.layer {
                delta = Vec2(-plan.projection.x / scale, -plan.projection.y / scale)
            } else {
                let raw = Vec2(
                    sample.snappedTranslation.x - (sample.snappedScrollOffset.x - group.baseScrollOffset.x),
                    sample.snappedTranslation.y - (sample.snappedScrollOffset.y - group.baseScrollOffset.y)
                )
                delta = sample.hasActiveMotion ? raw : Vec2((raw.x * scale).rounded() / scale, (raw.y * scale).rounded() / scale)
            }
            for (base, sink) in paint.drawnRectEntries[group.entries] {
                sink.writeQuiet(base, dx: delta.x, dy: delta.y)
            }
        }
    }
}
