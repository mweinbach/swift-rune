import RuneMotion

/// State scoped to one pointer capture, shared by repeat ticks, edge claims
/// and copies of the active drag session. Ended events hold only value data.
internal final class DragSampleHistory {
    private var velocity: DragVelocity
    private var scalar: Float = 0
    private var point = Vec2.zero
    private var rect = SIMD4<Float>.zero

    let downTime: Double
    private let pressMods: Mods

    init(time: Double, now: Double, touch: Bool, pressMods: Mods = .none) {
        self.downTime = time.isFinite ? time : 0
        self.pressMods = pressMods
        velocity = DragVelocity(at: time, runtimeAt: now, externalClock: touch)
    }

    func observe(delta: Vec2, eventTime: Double?, now: Double) {
        velocity.record(eventTime: eventTime, now: now, delta: delta)
    }

    func prepare(_ event: inout Drag, eventTime: Double?, now: Double) {
        velocity.update(&event, eventTime: eventTime, now: now)
        event.pressModifiers = pressMods
        event.data = scalar
        event.dataXY = point
        event.dataRect = rect
    }

    func store(_ event: Drag) {
        scalar = event.data
        point = event.dataXY
        rect = event.dataRect
    }
}

/// Device timestamps can have a different epoch from the frame clock.
/// Repeated stationary drags use elapsed frame time since the last device
/// sample, without injecting spurious stationary points into the regression.
internal struct DragVelocity: Sendable {
    private var x: TrackpadMomentum.VelocityTrack
    private var y: TrackpadMomentum.VelocityTrack
    private var last = Vec2.zero
    private var eventSync: Double
    private var runtimeSync: Double
    private var external: Bool

    init(at: Double, runtimeAt: Double, externalClock: Bool) {
        eventSync = at.isFinite ? at : 0
        runtimeSync = runtimeAt.isFinite ? runtimeAt : 0
        x = .init(at: eventSync, pos: 0)
        y = .init(at: eventSync, pos: 0)
        external = externalClock
    }

    func clock(eventTime: Double?, now: Double) -> Double {
        if external {
            if let eventTime, eventTime.isFinite { return eventTime }
            return now.isFinite ? eventSync + max(0, now - runtimeSync) : eventSync
        }
        return now.isFinite ? now : eventSync
    }

    mutating func record(eventTime: Double?, now: Double, delta: Vec2) {
        guard delta.x.isFinite, delta.y.isFinite, last != delta else { return }
        let time = clock(eventTime: eventTime, now: now)
        guard time.isFinite else { return }
        x.record(at: time, delta: delta.x - last.x, pos: delta.x)
        y.record(at: time, delta: delta.y - last.y, pos: delta.y)
        last = delta
        if time >= eventSync {
            eventSync = time
            if now.isFinite { runtimeSync = now }
        }
    }

    func velocity(eventTime: Double?, now: Double) -> Vec2 {
        let time = clock(eventTime: eventTime, now: now)
        guard time.isFinite else { return .zero }
        return Vec2(x.releaseVelocity(now: time), y.releaseVelocity(now: time))
    }

    mutating func update(_ drag: inout Drag, eventTime: Double?, now: Double) {
        if !drag.isCancelled { record(eventTime: eventTime, now: now, delta: drag.delta) }
        drag.time = clock(eventTime: eventTime, now: now)
        drag.velocity = drag.isCancelled ? .zero : velocity(eventTime: eventTime, now: now)
    }
}
