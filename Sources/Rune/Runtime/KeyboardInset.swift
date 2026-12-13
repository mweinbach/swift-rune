// crates/rune/src/runtime/cx/keyboard_inset.rs
import RuneMotion

/// Timing curves reported by UIKit for software keyboard transitions.
public enum KeyboardCurve: Int, Sendable, Hashable, CaseIterable {
    case easeInOut = 0
    case easeIn = 1
    case easeOut = 2
    case linear = 3
    case iosKeyboard = 7

    public static let `default` = Self.iosKeyboard

    public static func fromUIKitRaw(_ raw: Int) -> Self {
        Self(rawValue: raw) ?? .iosKeyboard
    }

    public func easing() -> Easing {
        switch self {
        case .easeInOut: .easeInOut
        case .easeIn: .easeIn
        case .easeOut: .easeOut
        case .linear: .linear
        case .iosKeyboard: .cubicBezier(CubicBezier(0.38, 0.70, 0.125, 1))
        }
    }

    public func eval(_ x: Float) -> Float {
        guard x.isFinite else { return 1 }
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        return min(1, max(0, easing().evalWithSlope(x).0))
    }
}

public enum KeyboardDismissMode: UInt8, Sendable, Equatable, Hashable {
    case none, onDrag, interactive
}

extension El {
    /// The first scroll view that claims the finger chooses how to dismiss
    /// the software keyboard. Short vertical lists also accept drag dismissal.
    public consuming func keyboardDismissMode(_ mode: KeyboardDismissMode) -> Self {
        storedKeyboardDismissMode = mode
        return self
    }

    var storedKeyboardDismissMode: KeyboardDismissMode {
        get { _cold?.keyboardDismissMode ?? .none }
        set {
            if newValue != storedKeyboardDismissMode { ensureCold().keyboardDismissMode = newValue }
        }
    }
}

/// An app takes ownership of keyboard-aware layout on its first viewport
/// read, including a read in a child view or memoized subtree.
final class KeyboardReadLatch {
    private(set) var read = false
    func record() { read = true }

    // Host geometry samples already follow the platform animation curve.
    // Avoid chasing each sampled rectangle with another default spring.
    var geometryPending = false
    func takeGeometryChange() -> Bool {
        defer { geometryPending = false }
        return geometryPending
    }
}

struct KeyboardInsetTracker {
    // UIKit also exposes the occluded edge through Swift Rune's safe-area API.
    var originalSafeBottom: Float?
    static let defaultDuration: Float = 0.25
    private struct Animation {
        let from: Float
        let to: Float
        let duration: Double
        let curve: KeyboardCurve
        var elapsed: Double = 0
    }

    private struct Drag {
        let base: Float
        var engaged = false
        var inset: Float
        var y: Float
        var time: Double
        var velocity: Float = 0
    }

    enum Outcome: Equatable { case none, dismissed, restored }

    private(set) var current: Float = 0
    private(set) var target: Float = 0
    private var animation: Animation?
    private var drag: Drag?
    var hostTracksDismissal = false
    var dismissRequested = false
    var blurPending = false
    var lastFrame: Double?
    var splitDelta: Double?
    var animating: Bool { animation != nil }
    var interactive: Bool { drag != nil }
    var engaged: Bool { drag?.engaged == true }

    private static func sanitize(_ points: Float) -> Float {
        points.isFinite ? max(0, points) : 0
    }

    mutating func setImmediate(_ points: Float) -> Bool {
        let clean = Self.sanitize(points)
        animation = nil
        drag = nil
        guard current != clean || target != clean else { return false }
        current = clean
        target = clean
        return true
    }

    mutating func animate(to points: Float, duration seconds: Float, curve: KeyboardCurve, reduced: Bool) -> Bool {
        let to = Self.sanitize(points)
        let duration = seconds.isFinite ? min(5, max(0, Double(seconds))) : 0
        drag = nil
        if reduced || duration == 0 || abs(current - to) <= 1e-4 {
            return setImmediate(to)
        }
        if let a = animation, abs(a.to - to) <= 1e-4, abs(a.duration - duration) <= 1e-4,
           a.curve == curve, a.elapsed <= 1e-4 {
            return false
        }
        animation = Animation(from: current, to: to, duration: duration, curve: curve)
        target = to
        return true
    }

    mutating func step(_ elapsed: Double, reduced: Bool) -> (changed: Bool, landedPositive: Bool) {
        guard var a = animation else { return (false, false) }
        if elapsed.isFinite && elapsed > 0 { a.elapsed += elapsed }
        if reduced || a.elapsed >= a.duration {
            animation = nil
            let changed = current != a.to || target != a.to
            current = a.to
            target = a.to
            return (changed, current > 0 && (!reduced || changed))
        }
        let fraction = a.curve.eval(Float(a.elapsed / a.duration))
        let next = Self.sanitize(a.from + (a.to - a.from) * fraction)
        animation = a
        guard abs(current - next) > 1e-5 else { return (false, false) }
        current = next
        return (true, false)
    }

    @discardableResult
    mutating func beginInteractive(y: Float, time: Double) -> Bool {
        let base = max(current, target)
        guard base > 0 else { return false }
        drag = Drag(base: base, inset: min(current, base), y: y, time: time)
        return true
    }

    mutating func updateInteractive(y: Float, time: Double, viewHeight: Float, zoom: Float) -> Bool {
        guard var d = drag, y.isFinite, viewHeight.isFinite, viewHeight > 0 else { return false }
        let scale = zoom.isFinite && zoom > 1e-3 ? zoom : 1
        let dt = time - d.time
        if dt.isFinite && dt > 1e-4 {
            let v = (y - d.y) / Float(dt)
            d.velocity = d.engaged ? d.velocity * 0.4 + v * 0.6 : v
            d.time = time
        }
        d.y = y
        if y > max(0, viewHeight - d.base / scale) { d.engaged = true }
        guard d.engaged else {
            drag = d
            return false
        }
        animation = nil
        d.inset = min(d.base, max(0, (viewHeight - y) * scale))
        let changed = abs(current - d.inset) > 1e-4
        current = d.inset
        drag = d
        return changed
    }

    mutating func endInteractive(cancelled: Bool, reduced: Bool) -> Outcome {
        let pending = drag
        drag = nil
        guard let d = pending, d.engaged else { return .none }
        let dismiss = !cancelled && (d.inset <= 0.5 * d.base || (d.velocity >= 300 && d.inset < d.base))
        if dismiss { dismissRequested = true }
        let remaining = dismiss ? d.inset : max(0, d.base - d.inset)
        let duration = remaining <= 1e-3 ? 0 : Self.defaultDuration * min(1, max(0.25, remaining / d.base))
        _ = animate(to: dismiss ? 0 : d.base, duration: duration, curve: .iosKeyboard, reduced: reduced)
        return dismiss ? .dismissed : .restored
    }
}

extension Cx {
    /// The destination of the keyboard animation, in logical points.
    public func keyboardInsetTarget() -> Float {
        envState.keyboardRead?.record()
        return envState.keyboardInsetTarget
    }
}

extension Runtime {
    private var reducedKeyboardMotion: Bool { reducedMotion || cxSettings.hostReducedMotion }

    public func keyboardInsetTarget() -> Float { cxSettings.keyboard.target }
    public func keyboardInsetAnimating() -> Bool { cxSettings.keyboard.animating }
    public func keyboardInsetRead() -> Bool { cxSettings.keyboardRead.read }
    public func keyboardInteractiveDismissActive() -> Bool { cxSettings.keyboard.engaged }
    public func keyboardDismissRequested() -> Bool { cxSettings.keyboard.dismissRequested }

    public func takeKeyboardDismissRequest() -> Bool {
        defer { cxSettings.keyboard.dismissRequested = false }
        return keyboardDismissRequested()
    }

    public func animateKeyboardInset(_ target: Float, duration: Float, curve: KeyboardCurve) {
        let reduced = reducedKeyboardMotion
        if cxSettings.keyboard.animate(to: target, duration: duration, curve: curve, reduced: reduced) {
            keyboardMetricsChanged()
            if !keyboardInsetAnimating() && keyboardInset() > 0 { selectionState.pendingFollowCaret = true }
        }
    }

    public func setKeyboardInsetAnimated(_ target: Float, duration: Float, curve: KeyboardCurve = .default) {
        animateKeyboardInset(target, duration: duration, curve: curve)
    }

    @discardableResult
    func setIOSKeyboardSafeArea(_ insets: SIMD4<Float>) -> Bool {
        cxSettings.keyboard.originalSafeBottom = insets.z
        var combined = insets
        combined.z = max(insets.z, keyboardInset())
        return setSafeAreaInsets(combined)
    }

    func keyboardMetricsChanged() {
        if let safe = cxSettings.keyboard.originalSafeBottom {
            cxSettings.safeAreaInsets.z = max(safe, keyboardInset())
        }
        cxSettings.keyboardRead.geometryPending = true
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
    }

    func stepKeyboardInset(at now: Double) {
        let elapsed = cxSettings.keyboard.splitDelta ?? (now - (cxSettings.keyboard.lastFrame ?? now))
        cxSettings.keyboard.lastFrame = now
        cxSettings.keyboard.splitDelta = nil
        if cxSettings.keyboard.blurPending {
            cxSettings.keyboard.blurPending = false
            var tx = makeTx(at: now)
            tx.blur()
            applyTx(tx, at: now)
        }
        guard keyboardInsetAnimating() else { return }
        let reduced = reducedKeyboardMotion
        let dt = max(0, elapsed) * Double(max(0, timeScale))
        let result = cxSettings.keyboard.step(dt, reduced: reduced)
        if result.changed { keyboardMetricsChanged() }
        if result.landedPositive { selectionState.pendingFollowCaret = true }
    }

    private var hasKeyboardTarget: Bool {
        mobileEditableField() != nil || mobileAppEditor() != nil
    }

    private func dismissMode(at point: Vec2) -> KeyboardDismissMode {
        var current = gestureStartIndex(at: point)
        while let i = current, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if node.effectiveInert || subtreeExiting(i) || !hoverAllowed(i) { break }
            if node.el.layout.scrollAxes.contains(.vertical) { return node.el.storedKeyboardDismissMode }
            current = node.parentIndex
        }
        return .none
    }

    func beginTouchKeyboardDismiss(origin: Vec2, horizontal: Bool, pan: NodeId?, downTime: Double) {
        let mode: KeyboardDismissMode
        if let pan, let i = nodeIndexById[pan] {
            mode = flatNodes[i].el.storedKeyboardDismissMode
        } else {
            mode = horizontal ? .none : dismissMode(at: origin)
        }
        switch mode {
        case .none:
            return
        case .onDrag:
            let blur = hasKeyboardTarget
            guard keyboardInset() > 0 || keyboardInsetTarget() > 0 || blur else { return }
            cxSettings.keyboard.dismissRequested = true
            if blur { cxSettings.keyboard.blurPending = true }
            if cxSettings.keyboard.hostTracksDismissal {
                // The browser reports the real dismiss animation through visualViewport.
                markNeedsCommit()
            } else {
                animateKeyboardInset(0, duration: KeyboardInsetTracker.defaultDuration, curve: .iosKeyboard)
            }
        case .interactive:
            if !horizontal { cxSettings.keyboard.beginInteractive(y: origin.y, time: downTime) }
        }
    }

    func updateTouchKeyboardDismiss(y: Float, time: Double) {
        guard cxSettings.keyboard.interactive else { return }
        let scale = zoom()
        let height = viewport.y
        if cxSettings.keyboard.updateInteractive(y: y, time: time, viewHeight: height, zoom: scale) {
            keyboardMetricsChanged()
        }
    }

    func finishTouchKeyboardDismiss(cancelled: Bool) {
        guard cxSettings.keyboard.interactive else { return }
        let reduced = reducedKeyboardMotion
        let outcome = cxSettings.keyboard.endInteractive(cancelled: cancelled, reduced: reduced)
        if outcome == .dismissed && hasKeyboardTarget { cxSettings.keyboard.blurPending = true }
        if outcome != .none { keyboardMetricsChanged() }
    }
}
