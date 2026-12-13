import Foundation

/// A synchronous pointer positioning request was rejected by the desktop.
public enum PointerPositionError: Error, Equatable, LocalizedError, Sendable {
    case nonFinite
    case unsupported
    case outsideWindow
    case pointerNotOverWindow
    case nativeFailure

    public var errorDescription: String? {
        switch self {
        case .nonFinite: "pointer position must be finite"
        case .unsupported: "pointer positioning is unsupported on this display"
        case .outsideWindow: "pointer position is outside the window"
        case .pointerNotOverWindow: "pointer is not over this window"
        case .nativeFailure: "the desktop could not move the pointer"
        }
    }
}

extension WindowHandle {
    internal typealias PointerPositioner = @Sendable (Double, Double) throws -> Void

    /// Move the pointer in logical window points from the top-left of the
    /// content area, independent of backing scale. Calling from another
    /// thread waits for the owning event loop to finish the native request.
    ///
    /// On Wayland an unlocked request requires pointer focus and an in-bounds
    /// position. A locked request sets the position hint for the next unlock.
    /// The compositor has the final say about whether to honour either request.
    public func setPointerPosition(_ position: (Double, Double)) throws {
        guard position.0.isFinite, position.1.isFinite else { throw PointerPositionError.nonFinite }
        guard !isClosed, let move = WindowHandleExtensionStore.shared.pointerPositioner(for: self) else {
            throw WindowHandleError.closed
        }
        try move(position.0, position.1)
    }

    internal func bindPointerPositioner(_ move: @escaping PointerPositioner) {
        WindowHandleExtensionStore.shared.setPointerPositioner(move, for: self)
    }
}

#if os(macOS)
import AppKit
import CoreGraphics

extension WindowHandle {
    @MainActor
    internal func bindPointerPositioner(to window: NSWindow) {
        let apply: @MainActor @Sendable (Double, Double) throws -> Void = { [weak window] x, y in
            guard let window, let view = window.contentView, let primary = NSScreen.screens.first else {
                throw WindowHandleError.closed
            }
            let bounds = view.bounds
            let local = CGPoint(x: bounds.minX + x, y: view.isFlipped ? bounds.minY + y : bounds.maxY - y)
            let screen = window.convertPoint(toScreen: view.convert(local, to: nil))
            let point = CGPoint(x: screen.x, y: primary.frame.maxY - screen.y)
            guard point.x.isFinite, point.y.isFinite,
                  CGWarpMouseCursorPosition(point) == .success else { throw PointerPositionError.nativeFailure }
        }
        bindPointerPositioner { x, y in
            if Thread.isMainThread {
                try MainActor.assumeIsolated { try apply(x, y) }
            } else {
                try DispatchQueue.main.sync { try apply(x, y) }
            }
        }
    }
}
#endif
