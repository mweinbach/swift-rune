/// Shared conversion between Swift's seconds-based convenience APIs and
/// the media backends' whole-nanosecond clock.
internal enum MediaDuration {
    /// Keep duration builders on the same whole-nanosecond clock as the backends.
    /// Beyond Int64 seconds only a coarse seconds count fits in Double.
    static func requestedSeconds(_ duration: Duration) -> Double {
        guard duration > .zero else { return 0 }
        guard duration < .seconds(UInt64(1) << 63) else { return duration / .seconds(1) }
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds / 1_000_000_000) / 1_000_000_000
    }

    /// Recover nanosecond requests passed through Swift's seconds-based API.
    static func durationFromSeconds(_ seconds: Double) -> Duration {
        guard seconds.isFinite, seconds > 0 else { return .zero }
        guard seconds < Double(UInt64.max) else { return .seconds(UInt64.max) }
        let whole = UInt64(seconds)
        let nanos = UInt64(((seconds - Double(whole)) * 1_000_000_000).rounded())
        return .seconds(whole) + .nanoseconds(nanos)
    }
}
