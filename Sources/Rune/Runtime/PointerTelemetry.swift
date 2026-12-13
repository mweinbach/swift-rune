import RuneMotion

internal struct PointerTelemetryState {
    var active: PointerTelemetry?
    var lastMetrics: PointerMetrics?
    /// A contact may have been removed already when delivering its release.
    var touchEventId: UInt64?
    var touchEventTime: Double?
}

extension Runtime {
    /// A lifted contact has already left the finger table while its
    /// callbacks and release feedback are still being dispatched.
    internal var isTouchInput: Bool { pointerTelemetry.touchEventId != nil || isTouching }

    internal var currentPointerTelemetry: PointerTelemetry {
        if let sample = pointerTelemetry.active { return sample }
        if let id = pointerTelemetry.touchEventId ?? slice2State.touchFinger?.id { return .touch(id) }
        return .mouse
    }

    internal var pointerMetricsChanged: Bool {
        guard let metrics = pointerTelemetry.active?.metrics else { return false }
        return pointerTelemetry.lastMetrics != metrics
    }

    /// Only samples from the initiating device can change a captured drag.
    /// This also retains the last measurement when Escape or focus loss ends it.
    internal func dragTelemetry(_ previous: PointerTelemetry) -> PointerTelemetry {
        guard let active = pointerTelemetry.active,
              active.kind == previous.kind,
              previous.id == 0 || active.id == 0 || active.id == previous.id else { return previous }
        return active
    }

    @discardableResult
    internal func replacePointerTelemetry(_ next: PointerTelemetry?) -> PointerTelemetry? {
        let previous = pointerTelemetry.active
        pointerTelemetry.active = next
        return previous
    }

    internal func withPointerTelemetry<R>(_ sample: PointerTelemetry, _ body: () throws -> R) rethrows -> R {
        let previous = replacePointerTelemetry(sample)
        defer { pointerTelemetry.active = previous }
        return try body()
    }

    /// Delivers a mouse, touch or pen sample to pointer-move and held-drag handlers.
    /// Use `touchWithMetrics` for finger scrolling and multi-touch gestures.
    public func pointerMoveWith(
        to pos: Vec2, kind: PointerKind, pointerId: UInt64, metrics: PointerMetrics? = nil,
        mods: Mods = .none, at now: Double = 0
    ) {
        withPointerTelemetry(.init(kind: kind, id: pointerId, metrics: metrics)) {
            pointerMove(to: pos, mods: mods, at: now)
        }
    }

    public func pointerDownWith(
        at pos: Vec2, kind: PointerKind, pointerId: UInt64, metrics: PointerMetrics? = nil,
        button: PointerButton = .primary, mods: Mods = .none, at now: Double = 0
    ) {
        withPointerTelemetry(.init(kind: kind, id: pointerId, metrics: metrics)) {
            pointerDown(at: pos, button: button, mods: mods, at: now)
        }
    }

    public func pointerUpWith(
        at pos: Vec2, kind: PointerKind, pointerId: UInt64, metrics: PointerMetrics? = nil,
        button: PointerButton = .primary, mods: Mods = .none, at now: Double = 0
    ) {
        withPointerTelemetry(.init(kind: kind, id: pointerId, metrics: metrics)) {
            pointerUp(at: pos, button: button, mods: mods, at: now)
        }
    }

    /// Delivers a finger contact through the touch pipeline, including scroll,
    /// long-press and multi-touch recognition.
    public func touchWithMetrics(
        id: UInt64, phase: TouchPhase, at pos: Vec2, time: Double, metrics: PointerMetrics?
    ) {
        withPointerTelemetry(.touch(id, metrics)) {
            touch(id: id, phase: phase, at: pos, time: time)
        }
    }

    /// A stylus is a hovering pointer even on a touch-first device. Passing it
    /// through the finger pipeline would let a scroll viewport steal a stroke.
    internal func dispatchPlatformPointer(
        id: UInt64, phase: TouchPhase, at pos: Vec2, time: Double,
        telemetry: PointerTelemetry, holdClock: Double? = nil
    ) {
        withPointerTelemetry(telemetry) {
            if telemetry.kind == .touch {
                setPrimaryPointer(.touch)
                touch(id: id, phase: phase, at: pos, time: time, holdClock: holdClock)
            } else {
                switch phase {
                case .started:
                    setPrimaryPointer(.hover)
                    pointerDown(at: pos, at: time)
                case .moved:
                    setPrimaryPointer(.hover)
                    pointerMove(to: pos, at: time)
                case .ended:
                    setPrimaryPointer(.hover)
                    pointerUp(at: pos, at: time)
                case .cancelled:
                    cancelPointer(at: time)
                }
            }
        }
    }

    @discardableResult
    internal func dispatchPlatformHover(at pos: Vec2, time: Double, telemetry: PointerTelemetry) -> Bool {
        withPointerTelemetry(telemetry) {
            let switched = setPrimaryPointer(.hover)
            return observePointer(at: pos, at: time) || switched
        }
    }

    @discardableResult
    internal func dispatchMappedPlatformPointer(
        id: UInt64, phase: TouchPhase, at point: Vec2?, time: Double,
        telemetry: PointerTelemetry, holdClock: Double? = nil
    ) -> Bool {
        if telemetry.kind != .touch {
            return dispatchMappedPhasedPointer(phase: phase, mapped: point, time: time, telemetry: telemetry)
        }
        return withPointerTelemetry(telemetry) {
            if point != nil { setPrimaryPointer(.touch) }
            return dispatchMappedTouch(id: id, phase: phase, at: point, time: time, holdClock: holdClock)
        }
    }

    @discardableResult
    internal func dispatchMappedHover(at point: Vec2?, time: Double, telemetry: PointerTelemetry) -> Bool {
        guard let point else {
            return withPointerTelemetry(telemetry) { observePointerLeave(at: time) }
        }
        return dispatchPlatformHover(at: point, time: time, telemetry: telemetry)
    }

    @discardableResult
    internal func dispatchMappedPhasedPointer(
        phase: TouchPhase, mapped: Vec2?, time: Double, telemetry: PointerTelemetry
    ) -> Bool {
        if let pos = mapped {
            dispatchPlatformPointer(id: telemetry.id, phase: phase, at: pos, time: time, telemetry: telemetry)
            return true
        }
        // A projection can leave the canvas during a stroke. Leave hover on
        // motion, but never turn a release outside the plane into a click.
        return withPointerTelemetry(telemetry) {
            switch phase {
            case .started, .moved:
                return observePointerLeave(at: time)
            case .ended:
                return releaseOffPlane(.primary, mods: inputMachines.currentMods, at: time)
            case .cancelled:
                let active = pointerCaptured || pressing() || hoveredPath != nil
                if active { cancelPointer(at: time) }
                return active
            }
        }
    }
}
