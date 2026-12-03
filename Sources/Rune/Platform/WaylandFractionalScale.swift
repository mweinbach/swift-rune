import Foundation

// =============================================================================
// Wayland `wp_fractional_scale_v1` + `wp_viewporter` scale math and per-surface protocol state
// machine for layer-shell overlays (`platform/layer_shell_machine/scale.rs`, `ae6e40434`).
//
// Kept cross-platform so every transition and rounding edge case runs headless on every host.
// =============================================================================

/// Effective backing scale for a Wayland layer surface (`layer_shell_machine::scale::SurfaceScale`).
public enum LayerShellSurfaceScale: Sendable, Equatable, Hashable {
    /// Scale denominator defined by `wp_fractional_scale_v1`: `120` represents `1.0x`.
    public static let fractionalDenominator: UInt32 = 120

    /// Whole integer scale (`wl_surface.set_buffer_scale`), used when either
    /// `wp_fractional_scale_manager_v1` or `wp_viewporter` is unavailable. Always `>= 1`.
    case integer(Int32)
    /// Fractional scale in 120ths (`wp_fractional_scale_v1.preferred_scale` + `wp_viewport`),
    /// always `>= 1` (`120` = 1.0x, `150` = 1.25x, `180` = 1.5x, `210` = 1.75x).
    case fractional(UInt32)

    /// Default whole scale `1`.
    public static let `default`: LayerShellSurfaceScale = .integer(1)

    /// Whole scale clamped to at least `1`.
    public static func whole(_ factor: Int32) -> LayerShellSurfaceScale {
        .integer(max(factor, 1))
    }

    /// Fractional scale in 120ths, rejecting `0` as invalid wire input.
    public static func fractional120(_ scale120: UInt32) -> LayerShellSurfaceScale? {
        scale120 > 0 ? .fractional(scale120) : nil
    }

    /// Normalizes a scale into a valid value (`>= 1`).
    public var normalized: LayerShellSurfaceScale {
        switch self {
        case .integer(let n): return .integer(max(n, 1))
        case .fractional(let n): return .fractional(max(n, 1))
        }
    }

    /// Whether this is a fractional (`wp_viewport`) scale.
    public var isFractional: Bool {
        if case .fractional = self { return true }
        return false
    }

    /// Initial backing scale from the monitor's `scale_factor` before the compositor sends
    /// `preferred_scale` or `preferred_buffer_scale`.
    public static func fromMonitor(scaleFactor: Double, fractionalCapable: Bool) -> LayerShellSurfaceScale {
        if fractionalCapable {
            if scaleFactor.isFinite, scaleFactor > 0 {
                let scaled = (scaleFactor * Double(fractionalDenominator)).rounded()
                let n = UInt32(min(max(scaled, 1.0), Double(UInt32.max)))
                return .fractional(n)
            }
            return .fractional(fractionalDenominator)
        } else if scaleFactor.isFinite, scaleFactor > 0 {
            let n = Int32(min(max(scaleFactor.rounded(.up), 1.0), Double(Int32.max)))
            return .integer(max(n, 1))
        } else {
            return .integer(1)
        }
    }

    /// Floating-point scale factor (`device_px / logical_pt`) for layout and rendering.
    public var asFloat: Float {
        switch self {
        case .integer(let n): return Float(max(n, 1))
        case .fractional(let n): return Float(Double(max(n, 1)) / Double(Self.fractionalDenominator))
        }
    }

    /// The `wl_surface.set_buffer_scale` factor to send on the wire (`1` whenever
    /// `wp_viewport.set_destination` maps the buffer to the logical size).
    public var bufferScale: Int32 {
        switch self {
        case .integer(let n): return max(n, 1)
        case .fractional: return 1
        }
    }

    /// Converts `self` into a fractional scale (`n * 120` for integers) or an integer scale
    /// (`ceil(n / 120)` for fractions) to match the surface's active scaling mode.
    public func coerceMode(fractional fractionalMode: Bool) -> LayerShellSurfaceScale {
        if fractionalMode {
            switch self {
            case .fractional(let n):
                return .fractional(max(n, 1))
            case .integer(let n):
                let (product, overflow) = UInt32(max(n, 1)).multipliedReportingOverflow(by: Self.fractionalDenominator)
                return .fractional(overflow ? UInt32.max : product)
            }
        } else {
            switch self {
            case .integer(let n):
                return .integer(max(n, 1))
            case .fractional(let n):
                let (sum, overflow) = max(n, 1).addingReportingOverflow(Self.fractionalDenominator - 1)
                let ceil = (overflow ? UInt32.max : sum) / Self.fractionalDenominator
                return .integer(max(Int32(min(ceil, UInt32(Int32.max))), 1))
            }
        }
    }

    /// Positive integer logical destination size matching `zwlr_layer_surface_v1`'s surface-local
    /// coordinates (`ceil().max(1.0)`), valid for `wp_viewport.set_destination`.
    public static func logicalDestination(_ logical: (Float, Float)) -> (Int32, Int32) {
        func toInt(_ v: Float) -> Int32 {
            if !v.isFinite || v <= 1.0 { return 1 }
            let c = Double(v.rounded(.up))
            return Int32(min(max(c, 1), Double(Int32.max)))
        }
        return (toInt(logical.0), toInt(logical.1))
    }

    /// Exact pixel buffer dimensions for `logical` at `self`, clamped to `1...maxDim`.
    ///
    /// - Fractional mode computes `round(logical * scale120 / 120)` in exact integer arithmetic
    ///   (`(logical * scale120 + 60) / 120`, halfway away from zero as `wp_fractional_scale_v1`
    ///   specifies), avoiding float drift on non-terminating scales like `140/120`.
    /// - Integer fallback computes `logical * factor`, preserving divisibility by `factor` when
    ///   clamped to `maxDim >= factor` so `wl_surface.set_buffer_scale` never triggers
    ///   `wl_surface::error::invalid_size`.
    public func bufferSize(_ logical: (Float, Float), maxDim: UInt32) -> (UInt32, UInt32) {
        let (lw, lh) = Self.logicalDestination(logical)
        let maxDim = max(maxDim, 1)
        let maxU64 = UInt64(maxDim)
        func satMul(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let (r, o) = a.multipliedReportingOverflow(by: b)
            return o ? UInt64.max : r
        }
        func satAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let (r, o) = a.addingReportingOverflow(b)
            return o ? UInt64.max : r
        }
        switch self {
        case .fractional(let scale120):
            let s = UInt64(max(scale120, 1))
            let half = UInt64(Self.fractionalDenominator / 2)
            let denom = UInt64(Self.fractionalDenominator)
            func scaleDim(_ d: Int32) -> UInt32 {
                let px = satAdd(satMul(UInt64(d), s), half) / denom
                return UInt32(min(max(px, 1), maxU64))
            }
            return (scaleDim(lw), scaleDim(lh))
        case .integer(let factor):
            let f = UInt64(UInt32(max(factor, 1)))
            func scaleDim(_ d: Int32) -> UInt32 {
                let raw = satMul(UInt64(d), f)
                if raw <= maxU64 {
                    return UInt32(max(raw, 1))
                } else if maxU64 >= f {
                    return UInt32(max((maxU64 / f) * f, 1))
                } else {
                    return maxDim
                }
            }
            return (scaleDim(lw), scaleDim(lh))
        }
    }
}

/// Integer literals read as whole `wl_surface.preferred_buffer_scale` factors, so existing
/// integer-scale call sites keep compiling after readiness moved to `LayerShellSurfaceScale`.
extension LayerShellSurfaceScale: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int32) {
        self = .integer(value)
    }
}

/// Per-surface Wayland scaling protocol state machine (`layer_shell_machine::scale::{State,Event,Effect,step}`).
public enum LayerShellScale {
    public enum State: Sendable, Equatable {
        /// Either `wp_fractional_scale_manager_v1` or `wp_viewporter` was absent when the surface
        /// was created: fall back to integer `wl_surface.set_buffer_scale`.
        case integer(sentBufferScale: Int32?)
        /// Both `wp_fractional_scale_v1` and `wp_viewport` are attached. `set_buffer_scale` stays at
        /// `1` and `wp_viewport.set_destination` maps the pixel buffer to the logical size.
        case fractional(preferred120: UInt32?, bufferScaleOneSent: Bool, sentDestination: Destination?)

        public static let integerInitial: State = .integer(sentBufferScale: nil)
        public static let fractionalInitial: State = .fractional(preferred120: nil, bufferScaleOneSent: false, sentDestination: nil)
        public static let `default`: State = integerInitial

        public var isFractional: Bool {
            if case .fractional = self { return true }
            return false
        }
    }

    /// `(width, height)` sent via `wp_viewport.set_destination`.
    public struct Destination: Sendable, Equatable, Hashable {
        public var width: Int32
        public var height: Int32
        public init(_ width: Int32, _ height: Int32) {
            self.width = width
            self.height = height
        }
    }

    public enum Event: Sendable, Equatable {
        /// `wp_fractional_scale_v1.preferred_scale(scale120)` arrived.
        case preferredFractional(UInt32)
        /// `wl_surface.preferred_buffer_scale(factor)` arrived.
        case preferredInteger(Int32)
        /// Caller is about to configure or present a buffer for `logical` at `scale`.
        case apply(logicalWidth: Float, logicalHeight: Float, scale: LayerShellSurfaceScale)
    }

    public enum Effect: Sendable, Equatable {
        /// Forward a new effective scale to readiness.
        case reportScale(LayerShellSurfaceScale)
        /// Call `wl_surface.set_buffer_scale(factor)`.
        case setBufferScale(Int32)
        /// Call `wp_viewport.set_destination(width, height)`.
        case setDestination(Int32, Int32)
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.fractional(let preferred, let oneSent, let dst), .preferredFractional(let raw)):
            if raw == 0 || preferred == raw { return .none }
            state = .fractional(preferred120: raw, bufferScaleOneSent: oneSent, sentDestination: dst)
            return .one(.reportScale(.fractional(raw)))
        // While `wp_fractional_scale_v1` is active it is the sole authority for scale;
        // `preferred_buffer_scale` is the rounded-up legacy hint and must not cause a rescale.
        case (.fractional, .preferredInteger):
            return .none
        case (.fractional(let preferred, let oneSent, let sentDst), .apply(let w, let h, _)):
            let d = LayerShellSurfaceScale.logicalDestination((w, h))
            let dst = Destination(d.0, d.1)
            let sendScale = !oneSent
            let sendDst = sentDst != dst
            state = .fractional(
                preferred120: preferred,
                bufferScaleOneSent: oneSent || sendScale,
                sentDestination: sendDst ? dst : sentDst
            )
            switch (sendScale, sendDst) {
            case (true, true): return .two(.setBufferScale(1), .setDestination(dst.width, dst.height))
            case (true, false): return .one(.setBufferScale(1))
            case (false, true): return .one(.setDestination(dst.width, dst.height))
            case (false, false): return .none
            }
        case (.integer, .preferredInteger(let factor)):
            return .one(.reportScale(.whole(factor)))
        case (.integer, .preferredFractional):
            return .none
        case (.integer(let sent), .apply(_, _, let scale)):
            guard case .integer(let factor) = scale.coerceMode(fractional: false) else { return .none }
            if sent == factor { return .none }
            state = .integer(sentBufferScale: factor)
            return .one(.setBufferScale(factor))
        }
    }
}
