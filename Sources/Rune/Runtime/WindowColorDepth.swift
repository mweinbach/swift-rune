// crates/rune/src/{app,el/tx/appearance,runtime/paint/blend,window/spec}.rs
extension App {
    /// Prefer a drawable storage depth for native wide color. Rendering
    /// precision and the wide-color blend space are selected independently.
    public func wideColorDepth(_ depth: WideColorDepth) -> Self {
        var copy = self
        copy.wideColorDepthValue = depth
        return copy
    }
}

extension AppWindowSpec {
    public func wideColorDepth(_ depth: WideColorDepth) -> Self {
        var copy = self
        copy.wideColorDepth = depth
        return copy
    }
}

extension SharedWindowSpec {
    public func wideColorDepth(_ depth: WideColorDepth) -> Self {
        var copy = self
        copy.wideColorDepth = depth
        return copy
    }
}

extension OverlaySpec {
    public func wideColorDepth(_ depth: WideColorDepth) -> ConfiguredOverlay<State> {
        configured(options).wideColorDepth(depth)
    }
}

extension ConfiguredOverlay {
    public func wideColorDepth(_ depth: WideColorDepth) -> Self {
        var copy = self
        copy.options.wideColorDepth = depth
        return copy
    }
}

extension Tx {
    /// Change the requested drawable depth for the current window. Compact
    /// storage requires an opaque wide-color surface and a compatible device.
    public mutating func setWideColorDepth(_ depth: WideColorDepth) {
        runtimeActions["wideColorDepth"] = depth
    }

    internal var wideColorDepthRequest: WideColorDepth? {
        runtimeActions["wideColorDepth"] as? WideColorDepth
    }
}

extension Runtime {
    /// The requested depth, including when the platform must fall back to half-float.
    public func wideColorDepth() -> WideColorDepth { sharedWindowSettings.wideColorDepth }

    public func setWideColorDepth(_ depth: WideColorDepth, at now: Double? = nil) {
        guard depth != sharedWindowSettings.wideColorDepth else { return }
        sharedWindowSettings.wideColorDepth = depth
        dirtyCommit(at: now ?? currentTime)
    }
}
