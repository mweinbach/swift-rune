import RuneMotion

/// Controls which primitives keep a constant size under uniform zoom.
public enum ScaleMode: Sendable, Hashable {
    case layer
    case screenUnits
}

public struct ScreenScale: Sendable, Hashable {
    public var nonScalingStrokes: Bool
    public var screenText: Bool

    public init(nonScalingStrokes: Bool = false, screenText: Bool = false) {
        self.nonScalingStrokes = nonScalingStrokes
        self.screenText = screenText
    }

    public static let none = Self()
    public static let strokes = Self(nonScalingStrokes: true)
    public static let text = Self(screenText: true)
    public static let all = Self(nonScalingStrokes: true, screenText: true)
    public var any: Bool { nonScalingStrokes || screenText }

    /// Collapsed geometry stays collapsed even with screen-space strokes.
    func preservesStrokeWidth(_ scale: Vec2) -> Bool {
        nonScalingStrokes && scale.x > 1e-6 && scale.y > 1e-6
    }

    func strokeScale(_ scale: Vec2) -> Float {
        preservesStrokeWidth(scale) ? 1 : (scale.x + scale.y) * 0.5
    }
}

/// Two independent two-bit choices, each inheriting unless explicitly set.
/// The distinction between an untouched flag and a local opt-out matters
/// when a memoized subtree is moved beneath a screen-unit parent.
struct ScreenUnitOverride: Sendable, Equatable {
    private var bits: UInt8 = 0

    private subscript(shift: UInt8) -> Bool? {
        get {
            switch (bits >> shift) & 3 {
            case 1: false
            case 2: true
            default: nil
            }
        }
        set {
            let value: UInt8 = newValue.map { $0 ? 2 : 1 } ?? 0
            bits = (bits & ~(3 << shift)) | (value << shift)
        }
    }

    var strokes: Bool? {
        get { self[0] }
        set { self[0] = newValue }
    }
    var text: Bool? {
        get { self[2] }
        set { self[2] = newValue }
    }

    // Box is local to this element. It never participates in resolve().
    var box: Bool {
        get { bits & 16 != 0 }
        set { bits = newValue ? bits | 16 : bits & ~16 }
    }

    func resolve(_ inherited: ScreenScale) -> ScreenScale {
        ScreenScale(nonScalingStrokes: strokes ?? inherited.nonScalingStrokes, screenText: text ?? inherited.screenText)
    }
}

extension El {
    public func scaleMode(_ mode: ScaleMode) -> Self {
        screenScale(mode == .screenUnits ? .all : .none)
    }

    public func nonScalingStrokes(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().screenUnits.strokes = enabled
        return copy
    }

    public func screenText(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().screenUnits.text = enabled
        return copy
    }

    /// Keep this box and its children in screen units under ancestor zoom.
    /// Its origin still follows the parent, and its own authored, live, hover
    /// and press scales still apply. This flag is local to the box.
    public func screenBox(_ enabled: Bool = true) -> Self {
        guard enabled != isScreenBox else { return self }
        var copy = self
        copy.ensureCold().screenUnits.box = enabled
        return copy
    }

    var isScreenBox: Bool { _cold?.screenUnits.box == true }

    func screenFit(_ units: ScreenScale, inherited: Vec2, own: Vec2, inFlight: Bool) -> ScreenFit {
        guard !inFlight, inherited.x > 1e-6, inherited.y > 1e-6,
              inherited.x * own.x > 1e-6, inherited.y * own.y > 1e-6 else { return .scaled }
        if isScreenBox { return .box }
        return units.screenText && plainText != nil ? .text : .scaled
    }

    public func screenScale(_ mode: ScreenScale) -> Self {
        nonScalingStrokes(mode.nonScalingStrokes).screenText(mode.screenText)
    }

    func resolveScreenScale(_ inherited: ScreenScale) -> ScreenScale {
        _cold?.screenUnits.resolve(inherited) ?? inherited
    }

    public func liveScaleScreen(_ value: Binding<Float>, _ mode: ScreenScale) -> Self {
        liveScale(value).screenScale(mode)
    }

    public func liveScaleScreen(_ value: Live<Float>, _ mode: ScreenScale) -> Self {
        liveScaleScreen(value.binding, mode)
    }

    /// Change the box width about the authored origin without rescaling children or laying out siblings.
    public func liveWFrac(_ value: Binding<Float>) -> Self { bindLive(.widthFrac, value) }
    public func liveWFrac(_ value: Live<Float>) -> Self { liveWFrac(value.binding) }

    /// Change the box height about the authored origin without rescaling children or laying out siblings.
    public func liveHFrac(_ value: Binding<Float>) -> Self { bindLive(.heightFrac, value) }
    public func liveHFrac(_ value: Live<Float>) -> Self { liveHFrac(value.binding) }

    func hasMovingSizeFraction(store: borrowing AnimationStore, path: String) -> Bool {
        guard let bindings = _cold?.liveBindings else { return false }
        for binding in bindings where binding.target == .widthFrac || binding.target == .heightFrac {
            if store.isMoving(NodeId.hash("live:\(path):\(binding.target)"), Props.UNIFORM_SCALE) { return true }
        }
        return false
    }

    /// Resolve live fractions against the presented box. Use exact endpoints for
    /// leading and trailing origins to avoid drift as widths change.
    func applyLiveSizeFractions(
        _ box: inout MotionRect, store: borrowing AnimationStore, path: String, resting: Bool = false
    ) {
        guard let bindings = _cold?.liveBindings else { return }
        func scaleAxis(_ lo: inout Float, _ hi: inout Float, _ pivot: Float, _ fraction: Float) {
            let f = fraction.isFinite ? max(0, fraction) : 0
            guard f != 1 else { return }
            let length = max(0, hi - lo)
            let result = min(length * f, 1e15)
            if pivot == 1 {
                lo = hi - result
            } else {
                if pivot != 0 { lo += pivot * (length - result) }
                hi = lo + result
            }
        }
        for binding in bindings where binding.target == .widthFrac || binding.target == .heightFrac {
            let id = NodeId.hash("live:\(path):\(binding.target)")
            let value = (resting ? store.target(id, Props.UNIFORM_SCALE) : nil)
                ?? store.get(id, Props.UNIFORM_SCALE) ?? 1
            if binding.target == .widthFrac {
                scaleAxis(&box.left, &box.right, origin.x, value)
            } else {
                scaleAxis(&box.top, &box.bottom, origin.y, value)
            }
        }
    }
}

/// Mirrors paint/build/pose.rs. The device pixel ratio is applied separately
/// in Swift, so the inherited scale here consists entirely of user zoom.
enum ScreenFit { case scaled, box, text }

extension PixelSnap.Inherit {
    mutating func rebaseScreenBox(shifted: Bool) {
        layer = 0
        if shifted { parent = nil }
    }
}
