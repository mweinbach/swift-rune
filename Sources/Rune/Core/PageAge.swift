import Foundation

/// Port of `rune_core::time::page_age` / `page_clock::page_age` (upstream edb36c63f, #3301).
public enum RunePageClock {
    /// How long the page has existed, from the start of its navigation: what a browser has for a
    /// process's age (`rune::process_age` there). `performance.now()` counts from
    /// `performance.timeOrigin`; Swift's WASI build reads it through the page-supplied monotonic
    /// clock (`rune-page-clock.mjs` `withRunePageClock`). `nil` off the web, and for a reading
    /// that isn't a finite, non-negative time.
    public static func pageAge() -> TimeInterval? {
        #if os(WASI)
        return pageAge(milliseconds: Double(RuneWASIClock.monotonic.nanoseconds) / 1_000_000.0)
        #else
        return nil
        #endif
    }

    /// `Duration::try_from_secs_f64(performance_now / 1000.0).ok()`: the page age for a raw
    /// `performance.now()` reading in milliseconds, or `nil` when it isn't finite and non-negative.
    public static func pageAge(milliseconds: Double) -> TimeInterval? {
        let seconds = milliseconds / 1000.0
        guard seconds.isFinite, seconds >= 0.0 else { return nil }
        return seconds
    }
}
