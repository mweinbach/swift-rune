/// Uses the same four-component analytical spring as native windows. The
/// headless pool has no monitor bounds. Virtual-desktop windows additionally
/// clamp to a display, honor resize anchors, and preserve a content aspect.
struct HeadlessWindowFrameMotion {
    typealias Limits = ((Float, Float), (Float, Float)?)
    private(set) var animation: WindowFrameAnim?
    var moving: Bool { animation != nil }

    struct Desktop {
        var frame: [Float]
        var visible: [Float]
        var anchor: ResizeAnchor
        var aspectRatio: (Float, Float)?
    }

    mutating func take<State>(
        _ runtime: Runtime<State>, at start: Double, limits: inout Limits,
        scale: Float, desktop: Desktop? = nil
    ) {
        if let changes = runtime.takeWindowSizeLimits() {
            limits = (changes.min ?? (0, 0), changes.max)
        }
        guard let request = runtime.takeWindowFrameRequest(), request.hasFrameChange else { return }
        _ = runtime.takeFitWindowHeld()
        let viewport = runtime.windowViewport()
        let from = desktop?.frame ?? [runtime.windowOrigin.x, runtime.windowOrigin.y, viewport.x, viewport.y]
        let explicit = request.origin != nil && !request.center
        let target: [Float]
        var spring = request.spring
        if let desktop {
            let size = request.size.map {
                WindowFrame.clampSizeWithAspect($0, min: limits.0, max: limits.1, aspectRatio: desktop.aspectRatio)
            }
            let raw = WindowFrame.target(
                current: animation?.to ?? from, origin: request.origin, outer: size, minOuter: limits.0,
                center: request.center, visible: desktop.visible, anchor: desktop.anchor,
                aspect: desktop.aspectRatio.map { WindowAspectConstraint(ratio: $0, chrome: (0, 0)) }
            )
            target = explicit ? WindowFrame.snapEdges(raw, scale: scale)
                : WindowFrame.snapAnchored(raw, scale: scale, anchor: desktop.anchor)
            if request.size == nil && request.origin == nil && spring == nil { spring = animation?.spring }
        } else {
            if request.origin == nil, request.size == nil {
                if request.notifies { runtime.noteHeadlessFrameLanded() }
                return
            }
            let (x, y) = explicit ? request.origin ?? (from[0], from[1]) : (from[0], from[1])
            let size = request.size.map { WindowFrame.clampSize($0, min: limits.0, max: limits.1) }
            target = [x, y, size?.0 ?? viewport.x, size?.1 ?? viewport.y]
        }
        if let previous = animation, previous.notify, runtime.onFrameLanded != nil {
            let position = previous.sample(at: start).position
            let frame = desktop.map { previous.snapRect(position, scale: scale, anchor: $0.anchor) } ?? position
            runtime.pushFrameLanded(FrameLanded(frame: frame, superseded: true))
        }
        animation = WindowFrameAnim.retarget(previous: animation, spring: spring, now: start, from: from, to: target)
            .withMeta(notify: request.notifies, explicitOrigin: explicit)
    }

    @discardableResult
    mutating func step<State>(
        _ runtime: Runtime<State>, at time: Double, scale: Float, anchor: ResizeAnchor? = nil
    ) -> [Float]? {
        guard let animation else { return nil }
        let sampled = animation.sample(at: time).position
        var frame = animation.snapRect(sampled, scale: scale, anchor: anchor ?? .topLeft)
        frame[2] = max(1 / scale, frame[2])
        frame[3] = max(1 / scale, frame[3])
        let size = Vec2(frame[2], frame[3])
        if runtime.windowViewport() != size || runtime.windowScale() != scale {
            runtime.stepViewport(size, pixelScale: scale)
        }
        if animation.explicitOrigin || anchor != nil {
            _ = runtime.setWindowOrigin(Vec2(frame[0], frame[1]))
        }
        if animation.isDone(at: time) {
            self.animation = nil
            if animation.notify, runtime.onFrameLanded != nil {
                runtime.pushFrameLanded(FrameLanded(frame: frame, superseded: false))
            }
        }
        return frame
    }

    mutating func replace<State>(_ runtime: Runtime<State>) {
        if animation?.notify == true, runtime.onFrameLanded != nil {
            let size = runtime.windowViewport()
            let rect = [runtime.windowOrigin.x, runtime.windowOrigin.y, size.x, size.y]
            runtime.pushFrameLanded(FrameLanded(frame: rect, superseded: true))
        }
        animation = nil
        _ = runtime.takeWindowFrameRequest()
    }
}
