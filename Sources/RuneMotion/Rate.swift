// Port of upstream `crates/rune-motion/src/rate.rs` (upstream d2a6e65a9):
// sampling frequency configuration for animated vector graphics (such as monochrome SMIL SVG icons).

/// Sampling frequency for animated vector graphics (monochrome SMIL SVG icons and future vector
/// animation surfaces) (`rune_motion::AnimRate`).
///
/// Follows Rune's `fps` convention (`Cycle.DISPLAY_RATE`, `LoopSpec.fps`):
/// - `AnimRate.displayRate` (`0.0`): sample on the host display link while active motion runs
///   (60/120 Hz, still respecting window `ambientFps` when unsteered and sleeping on flat holds
///   or once finished).
/// - Positive finite Hz (clamped to `>= 1.0` Hz): cap sampling to `1.0 / fps` seconds with
///   timer wakes and forward pixel-change probing.
///
/// Animated SVG icons default to `AnimRate.iconDefault` (`30.0` Hz).
public struct AnimRate: Sendable, Hashable, CustomStringConvertible {
    /// Configured rate in Hz, or `0.0` for display rate. Canonicalized so `-0.0` never appears.
    public let fps: Float

    @inline(__always)
    private init(raw fps: Float) {
        self.fps = fps
    }

    /// Default sampling rate in Hz for animated monochrome SVG icons (`AnimRate::DEFAULT_ICON_FPS`).
    public static let defaultIconFps: Float = 30.0

    /// Sample on every host display frame while active motion runs (`0.0`, `Cycle.DISPLAY_RATE`)
    /// (`AnimRate::DISPLAY_RATE`).
    public static let displayRate = AnimRate(raw: Cycle.DISPLAY_RATE)

    /// Default sampling rate for animated monochrome SVG icons (`30.0` Hz) (`AnimRate::ICON_DEFAULT`).
    public static let iconDefault = AnimRate(raw: defaultIconFps)

    /// Normalizes a requested rate in Hz: finite positive values clamp to at least `1.0` Hz;
    /// `Cycle.DISPLAY_RATE` (`0.0`), negative, and non-finite values select `displayRate`
    /// (`AnimRate::from_fps`).
    @inline(__always)
    public static func fromFps(_ fps: Float) -> AnimRate {
        if fps.isFinite && fps > 0.0 {
            return AnimRate(raw: fps < 1.0 ? 1.0 : fps)
        }
        return displayRate
    }

    /// Same as `AnimRate.fromFps(_:)`.
    @inline(__always)
    public init(fps: Float) {
        self = AnimRate.fromFps(fps)
    }

    /// True when active motion rides the host display link instead of a capped timer
    /// (`AnimRate::is_display_rate`).
    @inline(__always)
    public var isDisplayRate: Bool {
        fps == Cycle.DISPLAY_RATE
    }

    /// Minimum sampling interval in seconds for capped rates, or `nil` for `displayRate`
    /// (`AnimRate::step_secs`).
    @inline(__always)
    public var stepSecs: Double? {
        isDisplayRate ? nil : 1.0 / Double(fps)
    }

    /// Canonical bit pattern used for keying caches so distinct rates never alias.
    @inline(__always)
    public var bits: UInt32 {
        fps.bitPattern
    }

    public static func == (lhs: AnimRate, rhs: AnimRate) -> Bool {
        lhs.fps.bitPattern == rhs.fps.bitPattern
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(fps.bitPattern)
    }

    public var description: String {
        isDisplayRate ? "AnimRate(displayRate)" : "AnimRate(\(fps) Hz)"
    }
}
