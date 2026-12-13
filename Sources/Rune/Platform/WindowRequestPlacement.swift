import RuneMotion
#if os(macOS)
import AppKit
#endif

extension WindowPlacementPolicy {
    /// Logical desktop coordinates use the window's current monitor scale.
    /// Convert only once, after resolving the placement and its scale.
    static func physicalPosition(_ point: (Double, Double), scale: Double) -> (Int32, Int32)? {
        guard point.0.isFinite, point.1.isFinite else { return nil }
        let scale = WindowFrame.sanitizeScale(scale)
        func coordinate(_ value: Double) -> Int32 {
            Int32(max(Double(Int32.min), min(Double(Int32.max), (value * scale).rounded())))
        }
        return (coordinate(point.0), coordinate(point.1))
    }
}

extension AppDrainedRequests {
    func physicalPosition(scale: Double) -> (Int32, Int32)? {
        if let point = place?.position ?? position {
            return WindowPlacementPolicy.physicalPosition((Double(point.x), Double(point.y)), scale: 1)
        }
        guard let logicalPosition else { return nil }
        return WindowPlacementPolicy.physicalPosition(logicalPosition, scale: scale)
    }

    /// The typed host also supports raw window specifications. Forward
    /// through the handle while keeping logical coordinates unscaled.
    func applyPlacement(to handle: WindowHandle) {
        if let request = place, request.display != nil, request.placement != nil {
            // Keep a Swift content-size override attached to its sampled
            // placement. A native resize event may arrive on a later turn.
            handle.place(request)
            return
        }
        if let size = place?.size { handle.resizeInstant((size.x, size.y)) }
        if let logicalPosition {
            handle.setLogicalPosition(logicalPosition)
        } else if let point = physicalPosition(scale: 1) {
            handle.setPosition(point)
        }
    }

    #if os(macOS)
    /// Apply these before ordering the window so it first appears on the
    /// requested display, including for an initially windowless app.
    @MainActor func applyAppKitRequests(to window: NSWindow?) {
        if let colorScheme { MacOSAppearanceBridge.applyApp(colorScheme) }
        if let dockIcon { MacOSDockIconApplier.apply(dockIcon) }
        if let dockIconVisible, NSApp.activationPolicy() != .prohibited {
            if dockIconVisible { RuneDefaultMacMenus.promote() }
            NSApp.setActivationPolicy(dockIconVisible ? .regular : .accessory)
        }
        guard let window else { return }
        if let size = place?.size, size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0 {
            window.setContentSize(NSSize(width: CGFloat(size.x), height: CGFloat(size.y)))
        }
        if let (x, y) = logicalPosition {
            RuneMacWindowConfig.applyExtendedRequest(.setLogicalPosition(x: x, y: y), to: window)
        } else if let point = place?.position ?? position {
            MacOSWindowOrigin.setPosition(of: window, x: CGFloat(point.x), y: CGFloat(point.y))
        }
        if let display = place?.nativeTarget, let placement = place?.placement {
            RuneMacWindowConfig.applyExtendedRequest(.placeDisplay(display, placement), to: window)
        }
    }
    #endif
}
