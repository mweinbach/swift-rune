// SPDX-License-Identifier: MIT
import Foundation
import RuneMotion

extension OverlayPointerInput {
    public init(_ event: PointerInput) {
        switch event {
        case .move(let x, let y):
            self = .move(x: x, y: y)
        case .down(let x, let y, let button, let mods):
            self = .down(x: x, y: y, button: button, mods: mods)
        case .up(let x, let y, let button, let mods):
            self = .up(x: x, y: y, button: button, mods: mods)
        case .wheel(let x, let y, let delta, let mods, let phase):
            self = .phasedWheel(x: x, y: y, delta: delta, mods: mods, phase: phase)
        case .leave:
            self = .leave
        case .cancel:
            self = .cancel
        }
    }

    var injectedOwnership: OverlayOwnershipEvent {
        switch self {
        case .move: .move(.injected)
        case .down(_, _, let button, _): .down(source: .injected, button: button)
        case .up(_, _, let button, _): .up(source: .injected, button: button)
        case .wheel, .phasedWheel: .wheel(.injected)
        case .leave: .leave(.injected)
        case .cancel: .cancel(.injected)
        }
    }
}

extension OverlayOwnershipEvent {
    var isEdge: Bool {
        switch self {
        case .down, .up, .cancel: true
        default: false
        }
    }
}

extension OverlayHandle {
    /// Accepts a normalized platform event including the original wheel
    /// units and gesture phase. Keep the Swift overlay event shorthand too.
    @_disfavoredOverload
    @discardableResult
    public func sendPointer(_ event: PointerInput) -> Bool {
        sendPointer(OverlayPointerInput(event))
    }
}

extension Runtime {
    /// Injected samples are logical overlay coordinates. The native pointer
    /// map has already been applied by the controller supplying these.
    func injectOverlayPointer(_ event: OverlayPointerInput, bounds: Vec2, at now: Double) {
        func point(_ x: Float, _ y: Float) -> Vec2 { inputPoint(fromWindow: Vec2(x, y)) }
        func inside(_ x: Float, _ y: Float) -> Bool {
            pointerCaptured || (x >= 0 && x < bounds.x && y >= 0 && y < bounds.y)
        }
        func observe(_ x: Float, _ y: Float, _ mods: Mods) {
            if inside(x, y) {
                _ = observePointer(at: point(x, y), mods: mods, at: now)
            } else if pointerPosition.x > -9000 {
                pointerLeave(at: now)
            }
        }
        switch event {
        case .move(let x, let y, let mods):
            hostInput(.pointer) { observe(x, y, mods) }
        case .down(let x, let y, let button, let mods):
            hostInput(.pointer) {
                _ = dispatchMappedHostButton(at: point(x, y), button: button, pressed: true, mods: mods, at: now)
            }
        case .up(let x, let y, let button, let mods):
            hostInput(.pointer) {
                _ = dispatchMappedHostButton(at: point(x, y), button: button, pressed: false, mods: mods, at: now)
            }
        case .wheel(let x, let y, let dx, let dy, let mods):
            hostInput(.wheel) {
                if inside(x, y) { observe(x, y, mods) }
                wheelFromWindow(WheelEvent(dx: dx, dy: dy, mods: mods, x: x, y: y), at: point(x, y), now: now)
            }
        case .phasedWheel(let x, let y, let delta, let mods, let phase):
            hostInput(.wheel) {
                if inside(x, y) { observe(x, y, mods) }
                switch delta {
                case .lines(let dx, let dy):
                    linuxWheel(x: dx, y: dy, precise: false, at: point(x, y), mods: mods, now: now, phase: phase)
                case .points(let dx, let dy):
                    linuxWheel(x: dx, y: dy, precise: true, at: point(x, y), mods: mods, now: now, phase: phase)
                }
            }
        case .leave:
            hostInput(.pointer) { pointerLeave(at: now) }
        case .cancel:
            hostInput(.pointer) { cancelPointer(at: now) }
        }

        // The OS only accepts a native gesture as the origin of a system
        // move, resize or drag. Never hand off an injected gesture.
        _ = takeResizeAction()
        _ = takeTitlebarAction()
        armedDragOut = nil
        if takeDragOutStart() != nil { finishDragOut(.cancelled, at: now) }
    }
}

extension PointerInput {
    public static func moveTo(_ x: Float, _ y: Float) -> Self { .move(x: x, y: y) }

    public static func down(_ x: Float, _ y: Float, _ button: PointerButton) -> Self {
        .down(x: x, y: y, button: button, mods: .none)
    }

    public static func up(_ x: Float, _ y: Float, _ button: PointerButton) -> Self {
        .up(x: x, y: y, button: button, mods: .none)
    }

    public static func wheelLines(_ x: Float, _ y: Float, _ dx: Float, _ dy: Float) -> Self {
        .wheel(x: x, y: y, delta: .lines(dx: dx, dy: dy), mods: .none, phase: .changed)
    }

    public static func wheelPoints(_ x: Float, _ y: Float, _ dx: Float, _ dy: Float) -> Self {
        .wheel(x: x, y: y, delta: .points(dx: dx, dy: dy), mods: .none, phase: .changed)
    }

    public var isFinite: Bool { OverlayPointerInput(self).isFinite }
}
