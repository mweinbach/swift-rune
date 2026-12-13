import Foundation

/// Cross-platform spelling of Rune's existing monotonic time point.
public typealias RuneInstant = IOSInstant

extension RuneInstant {
    public func checkedDurationSince(_ earlier: Self) -> Duration? {
        self >= earlier ? sinceOrigin - earlier.sinceOrigin : nil
    }

    public func durationSince(_ earlier: Self) -> Duration { saturatingDurationSince(earlier) }

    /// Bounds arithmetic to nonnegative clock values with representable
    /// signed seconds. An interval with a negative sign is not a clock delay.
    public func checkedAdd(_ amount: Duration) -> Self? {
        guard amount >= .zero, sinceOrigin >= .zero,
              amount <= .seconds(Int64.max) - sinceOrigin else { return nil }
        return self + amount
    }

    public func checkedSub(_ amount: Duration) -> Self? {
        guard amount >= .zero, sinceOrigin >= amount else { return nil }
        return self - amount
    }

    public func elapsed() -> Duration { Self.now().saturatingDurationSince(self) }
    public static func - (lhs: Self, rhs: Self) -> Duration { lhs.saturatingDurationSince(rhs) }
    public static func += (lhs: inout Self, rhs: Duration) { lhs.sinceOrigin += rhs }
    public static func -= (lhs: inout Self, rhs: Duration) { lhs.sinceOrigin -= rhs }
}

public enum RuneTime {
    public static let unixEpoch = Date(timeIntervalSince1970: 0)

    public static func now() -> RuneInstant { .now() }

    public static func systemNow() -> Date {
        #if os(WASI)
        return Date(timeIntervalSince1970: Double(RuneWASIClock.realtime.nanoseconds) / 1_000_000_000)
        #else
        return Date()
        #endif
    }
}

/// Port of `rune_core::time::page_age` / `page_clock::page_age` (upstream edb36c63f, #3301).
public enum RunePageClock {
    /// How long the page has existed, from the start of its navigation: what a browser has for a
    /// process's age (`rune::process_age` there). `performance.now()` counts from
    /// `performance.timeOrigin`; Swift's WASI build reads it through the page-supplied monotonic
    /// clock (`rune-page-clock.mjs` `withRunePageClock`). `nil` off the web, and for a reading
    /// that isn't a finite, non-negative time.
    public static func pageAge() -> TimeInterval? {
        #if os(WASI) && RUNE_BROWSER_TEXT
        return pageAge(milliseconds: Double(RuneWASIClock.monotonic.nanoseconds) / 1_000_000.0)
        #else
        return nil
        #endif
    }

    /// `Duration::try_from_secs_f64(performance_now / 1000.0).ok()`: the page age for a raw
    /// `performance.now()` reading in milliseconds, or `nil` when it isn't finite and non-negative.
    public static func pageAge(milliseconds: Double) -> TimeInterval? {
        let seconds = milliseconds / 1000.0
        guard seconds.isFinite, seconds >= 0.0, seconds < Double(UInt64.max) else { return nil }
        return seconds
    }
}
