// crates/rune/src/window/{placement,geometry}.rs

extension WindowPlacement {
    /// A saved Windows restore rectangle takes precedence over maximized bounds.
    /// AppKit takes points, Wayland chooses its own origin, and X11 takes pixels.
    func reopenBounds(macos: Bool, wayland: Bool) -> (position: RestoredWindowPosition?, size: RestoredWindowSize?) {
        let (origin, size) = !macos ? restore ?? (position, contentSize) : (position, contentSize)
        let validScale = scale.isFinite && scale > 0
        let point: RestoredWindowPosition? = if wayland {
            nil
        } else if macos && validScale {
            .logical(Double(origin.0) / scale, Double(origin.1) / scale)
        } else {
            .physical(origin.0, origin.1)
        }
        guard size.0 > 0, size.1 > 0 else { return (point, nil) }
        if (macos || wayland) && validScale {
            return (point, .logical(Float(Double(size.0) / scale), Float(Double(size.1) / scale)))
        }
        return (point, .physical(size.0, size.1))
    }
}

/// Coalesce native configure events before sampling window coordinates. In
/// particular, do not query the display server on every rendering turn.
final class WindowPlacementDelivery {
    private var placement = PlacementWatch()
    private var geometry = GeometryWatch()
    private var dirty = true
    private var previous: WindowPlacement?

    func markDirty() { dirty = true }

    /// A new drawable's first sample is delivered even if it is identical to
    /// the last sample before release. Keep placement and geometry independent.
    func announce<State>(
        app: App<State>, runtime: Runtime<State>,
        fallbackGeometry: () -> WindowGeometry? = { nil }, sample: () -> WindowPlacement?
    ) {
        geometry = GeometryWatch()
        dirty = true
        report(runtime: runtime, onPlacement: nil, onGeometry: app.onWindowGeometryHook,
               onGeometryUpdate: app.onWindowGeometryUpdateHook, fallbackGeometry: fallbackGeometry, sample: sample)
    }

    func resetGeometry() { geometry = GeometryWatch() }

    func flush<State>(
        app: App<State>, runtime: Runtime<State>,
        fallbackGeometry: () -> WindowGeometry? = { nil }, sample: () -> WindowPlacement?
    ) {
        guard dirty else { return }
        dirty = false
        report(runtime: runtime, onPlacement: app.onPlacementHook, onGeometry: app.onWindowGeometryHook,
               onGeometryUpdate: app.onWindowGeometryUpdateHook, fallbackGeometry: fallbackGeometry, sample: sample)
    }

    func report<State>(
        runtime: Runtime<State>,
        onPlacement: ((inout State, WindowPlacement, inout Tx) -> Bool)?,
        onGeometry: ((WindowGeometry) -> Void)?,
        onGeometryUpdate: ((inout State, WindowGeometry, inout Tx) -> Bool)? = nil,
        observeNativeEvents: Bool = false,
        fallbackGeometry: () -> WindowGeometry? = { nil },
        sample: () -> WindowPlacement?
    ) {
        let events = observeNativeEvents && runtime.onWindowEvent != nil
        let watchesGeometry = onGeometry != nil || onGeometryUpdate != nil
        guard events || onPlacement != nil || watchesGeometry else { return }
        // Wayland need not disclose a global window position. Content
        // geometry is still meaningful on a compositor without placement.
        let current = sample()
        if events, let current {
            let before = previous
            previous = current
            if let before {
                func observe(_ event: WindowEvent) {
                    let outcome = runtime.runWindowEvent(event)
                    if outcome.redraw || outcome.syncHost { runtime.waker.wake() }
                }
                if current.scale != before.scale { observe(.scaleFactorChanged(scaleFactor: current.scale)) }
                if current.position != before.position {
                    observe(.moved(x: current.position.0, y: current.position.1))
                }
                if current.contentSize != before.contentSize {
                    observe(.resized(width: current.contentSize.0, height: current.contentSize.1))
                }
            }
        }
        if watchesGeometry {
            let value = current.map {
                WindowGeometry(physicalSize: $0.contentSize, scaleFactor: $0.scale,
                               hasOutput: $0.display != nil, maximized: $0.maximized,
                               fullScreen: $0.fullScreen)
            } ?? fallbackGeometry()
            if let value, let observed = geometry.observe(value, initial: geometry.last == nil) {
                // The event transaction must see the same chrome state as its
                // geometry argument, even when the pixel dimensions did not change.
                runtime.setMaximized(observed.maximized)
                runtime.setFullScreen(observed.fullScreen)
                onGeometry?(observed)
                if let update = onGeometryUpdate {
                    _ = runtime.updateIf { state, tx in update(&state, observed, &tx) }
                }
            }
        }
        if let callback = onPlacement,
           let value = placement.pollIfWatched(watches: true, forceDirty: true, sample: { current }) {
            _ = runtime.updateIf { state, tx in callback(&state, value, &tx) }
        }
    }
}

extension AppWindowPlacementConfig {
    /// A later position or centering request supersedes the saved origin, but
    /// leaves the restored content size in effect until explicitly overridden.
    func macOSBounds(options: WindowOptions) -> (position: RestoredWindowPosition?, size: RestoredWindowSize?) {
        var config = self
        config.physicalPosition = options.position
        let saved = initialPlacement?.reopenBounds(macos: true, wayland: false)
        let size = options.physicalSize.map { RestoredWindowSize.physical($0.0, $0.1) } ?? saved?.size
        let origin: RestoredWindowPosition?
        switch config.creationPlacement {
        case .automatic, .centered: origin = nil
        case .physical(let x, let y): origin = .physical(x, y)
        case .logical(let x, let y): origin = x.isFinite && y.isFinite ? .logical(x, y) : nil
        case .restored: origin = saved?.position
        }
        return (origin, size)
    }
}
