import Foundation
import RuneMotion

/// Unscaled Android MotionEvent axes and ViewConfiguration scroll factors.
public struct RawAndroidScroll: Equatable, Sendable {
    public var xPx, yPx, hScroll, vScroll, hFactorPx, vFactorPx: Float
    public var metaState: Int32

    public init(xPx: Float, yPx: Float, hScroll: Float = 0, vScroll: Float = 0,
                hFactorPx: Float = 0, vFactorPx: Float = 0, metaState: Int32 = 0) {
        self.xPx = xPx
        self.yPx = yPx
        self.hScroll = hScroll
        self.vScroll = vScroll
        self.hFactorPx = hFactorPx
        self.vFactorPx = vFactorPx
        self.metaState = metaState
    }
}

public struct RawAndroidMouseButton: Equatable, Sendable {
    public var pressed: Bool
    public var pointerId, buttonBit: Int32
    public var xPx, yPx: Float

    public init(pressed: Bool, pointerId: Int32, buttonBit: Int32, xPx: Float, yPx: Float) {
        self.pressed = pressed
        self.pointerId = pointerId
        self.buttonBit = buttonBit
        self.xPx = xPx
        self.yPx = yPx
    }
}

/// Wheel distances use logical Window points. The platform axis signs are
/// resolved before computing the user's optional per-line distance.
public struct AndroidWheel: Equatable, Sendable {
    public let x, y, dx, dy, rawHTicks, rawVTicks: Float
    public let unroutedDy: Float?
    public let mods: Mods
    public let notch: Bool

    public static func decode(_ raw: RawAndroidScroll, scale: Float, mods: Mods? = nil) -> Self? {
        guard let point = AndroidTouch.pxToDpPoint(xPx: raw.xPx, yPx: raw.yPx, scale: scale),
              raw.hScroll.isFinite, raw.vScroll.isFinite, raw.hScroll != 0 || raw.vScroll != 0 else { return nil }
        let scale = AndroidMachine.sanitizeScale(scale)
        let vStep = raw.vFactorPx.isFinite && raw.vFactorPx > 0 ? raw.vFactorPx / scale : 64
        let hStep = raw.hFactorPx.isFinite && raw.hFactorPx > 0 ? raw.hFactorPx / scale : vStep
        let hTicks = raw.hScroll == 0 ? 0 : -raw.hScroll
        let vTicks = raw.vScroll == 0 ? 0 : raw.vScroll
        let x = hTicks * hStep
        let y = vTicks * vStep
        guard x.isFinite, y.isFinite else { return nil }
        let mods = mods ?? AndroidKeyTranslator.modifiers(from: raw.metaState)
        let turn = mods.shift && !mods.ctrl && x == 0 && y != 0
        return Self(x: point.x, y: point.y, dx: turn ? y : x, dy: turn ? 0 : y,
                    rawHTicks: hTicks, rawVTicks: vTicks, unroutedDy: turn ? y : nil,
                    mods: mods, notch: hTicks.rounded() == hTicks && vTicks.rounded() == vTicks)
    }

    func apply<State>(to runtime: Runtime<State>, at now: Double, mapped: Vec2? = nil) {
        let touching = runtime.touching()
        guard let point = (touching ? runtime.pointer() : nil) ?? mapped ?? runtime.mapWindowPoint(x, y) else { return }
        if !touching && runtime.pointer() != point {
            runtime.withPointerTelemetry(.init()) { runtime.pointerMove(to: point, mods: mods, at: now) }
        }
        var dx = dx, dy = dy, original = unroutedDy
        if let line = runtime.wheelLine {
            dx = rawHTicks * line
            dy = rawVTicks * line
            guard dx.isFinite && dy.isFinite else { return }
            original = nil
            if mods.shift && !mods.ctrl && dx == 0 && dy != 0 {
                original = dy
                dx = dy
                dy = 0
            }
        }
        if mods.ctrl && !mods.alt && runtime.pinchWheel(dy: dy, ticks: rawVTicks, at: point, now: now) { return }
        let zoom = AndroidMachine.sanitizeScale(runtime.zoom())
        runtime.wheelEvent(WheelEvent(dx: dx / zoom, dy: dy / zoom, precise: false, notch: notch,
                                      phase: .changed, mods: mods, x: point.x, y: point.y, ticks: rawVTicks,
                                      unroutedDy: original.map { $0 / zoom }), now: now)
    }
}

enum AndroidMouseButtons {
    static let order: [(Int32, PointerButton)] = [
        (1, .primary), (2, .secondary), (4, .middle), (8, .back), (16, .forward)
    ]

    // MotionEvent.ACTION_DOWN/UP and ACTION_BUTTON_PRESS/RELEASE can each
    // report the same edge. Feed both through one held mask per receiving page.
    static func update(_ mask: inout Int32, pressed: Bool, value: Int32, single: Bool) -> [PointerButton] {
        let candidates: Int32
        if single {
            guard order.contains(where: { $0.0 == value }) else { return [] }
            candidates = value
        } else {
            candidates = pressed ? value : ~value
        }
        let changed = candidates & (pressed ? ~mask : mask) & 31
        guard changed != 0 else { return [] }
        mask ^= changed
        return order.compactMap { changed & $0.0 == 0 ? nil : $0.1 }
    }
}

extension AndroidTouch {
    public static func pointerIcon(for cursor: Cursor) -> Int32 {
        switch cursor {
        case .hidden: 0
        case .default, .image: 1000
        case .pointer: 1002
        case .help: 1003
        case .progress, .wait: 1004
        case .cell: 1006
        case .crosshair: 1007
        case .text: 1008
        case .alias: 1010
        case .copy: 1011
        case .notAllowed: 1012
        case .move, .allScroll: 1013
        case .resizeColumn, .resizeEw, .resizeE, .resizeW: 1014
        case .resizeRow, .resizeNs, .resizeN, .resizeS: 1015
        case .resizeNesw: 1016
        case .resizeNwse: 1017
        case .zoomIn: 1018
        case .zoomOut: 1019
        case .grab: 1020
        case .grabbing: 1021
        }
    }
}

extension AndroidTypedPage {
    public func wheel(_ event: AndroidWheel, at time: Double) {
        guard let runtime = underlyingRuntime else { return }
        event.apply(to: runtime, at: time)
    }

    public func mouseMove(id: UInt64, to point: Vec2, at time: Double) {
        guard let runtime = underlyingRuntime, !runtime.touching() else { return }
        guard let point = runtime.mapWindowPoint(point) else {
            _ = runtime.observePointerLeave(at: time)
            return
        }
        runtime.withPointerTelemetry(.init(id: id)) {
            runtime.pointerMove(to: point, at: time)
        }
    }

    public func mouseButton(id: UInt64, position: Vec2, button: PointerButton, pressed: Bool, at time: Double) {
        guard let runtime = underlyingRuntime, !runtime.touching() else { return }
        runtime.withPointerTelemetry(.init(id: id)) {
            guard let point = runtime.mapWindowPoint(position) else {
                if !pressed { runtime.releaseOffPlane(button, mods: .none, at: time) }
                return
            }
            runtime.setPrimaryPointer(.hover)
            if runtime.pointer() != point { runtime.pointerMove(to: point, at: time) }
            if pressed { runtime.buttonDown(at: point, button: button, at: time) }
            else { runtime.buttonUp(at: point, button: button, at: time) }
        }
    }

    public func cancelMouse(at time: Double) { underlyingRuntime?.cancelPointer(at: time) }

    public var currentCursor: Cursor { underlyingRuntime?.currentCursor() ?? .default }
}
