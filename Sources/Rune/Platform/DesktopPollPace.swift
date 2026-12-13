#if os(Windows)
import CRuneWin32
#endif

extension VSyncGrid {
    /// DWM reports QPC ticks and the nominal rational display refresh.
    /// Some drivers provide a short vblank pulse width in the period field.
    static func dwm(now: Double, qpcNow: Int64, frequency: Int64, vblank: UInt64,
                    period: UInt64, numerator: UInt32, denominator: UInt32) -> Self? {
        guard now.isFinite, (1_000...100_000_000_000).contains(frequency), qpcNow > 0, vblank > 0,
              vblank <= UInt64(Int64.max), period <= UInt64(Int64.max),
              let ns = DXGIFrameStatistics.nanoseconds(period, frequency: UInt64(frequency)) else { return nil }
        let nominal = numerator > 0 && denominator > 0
            ? UInt64(denominator) * 1_000_000_000 / UInt64(numerator) : 0
        let duration = ns < 1_000_000 || ns < nominal / 2 ? nominal : ns
        let interval = Double(duration) / 1_000_000_000
        guard PollPaceConstants.isValidPeriod(interval) else { return nil }
        let ticks = Int64(vblank) - qpcNow
        guard let delta = DXGIFrameStatistics.nanoseconds(ticks.magnitude, frequency: UInt64(frequency))
            else { return nil }
        let seconds = Double(delta) / 1_000_000_000
        // Discard frozen RDP clocks and predictions beyond the next vblank.
        guard seconds <= (ticks > 0 ? interval : 1) else { return nil }
        let timebase = now + (ticks < 0 ? -seconds : seconds)
        return timebase.isFinite ? Self(timebase: timebase, interval: interval) : nil
    }

    static func resolve(dwm: Self?, monitorMillisHz: UInt32?, previous: Self?, anchor: Double) -> Self? {
        let clock = dwm.flatMap { PollPaceConstants.isValidPeriod($0.interval) ? $0 : nil }
        guard let hz = monitorMillisHz, hz >= 1_000 else { return clock }
        let interval = Double(1_000_000_000_000 / UInt64(hz)) / 1_000_000_000
        guard PollPaceConstants.isValidPeriod(interval) else { return clock }
        if let clock, PollPaceConstants.periodsMatch(clock.interval, interval) { return clock }
        let phase = previous.flatMap { PollPaceConstants.periodsMatch($0.interval, interval) ? $0.timebase : nil }
        return Self(timebase: phase ?? anchor, interval: interval)
    }

    /// If there is no current display, infer the refresh only for a single
    /// available display. A current display with unknown refresh stays unknown.
    static func chooseRefresh(current: UInt32??, available: [UInt32?]) -> UInt32? {
        if let current { return current }
        return available.count == 1 ? available[0] : nil
    }

    static func queryDwm(now: Double) -> Self? {
        #if os(Windows)
        var raw = RuneWinDisplayTiming()
        if rune_win_display_timing(&raw) != 0 {
            return dwm(now: now, qpcNow: raw.now, frequency: raw.frequency,
                       vblank: raw.vblank, period: raw.period,
                       numerator: raw.numerator, denominator: raw.denominator)
        }
        #endif
        return nil
    }

    static func desktop(now: Double, refreshHz: Int32, previous: Self?, polled: Double) -> Self? {
        let measured = queryDwm(now: now)
        let frequency = refreshHz > 0 ? UInt32(clamping: UInt64(refreshHz) * 1_000) : nil
        return resolve(dwm: measured, monitorMillisHz: frequency, previous: previous,
                       anchor: measured == nil ? polled : now)
    }
}

extension PollPace {
    mutating func sync(now: Double, active: Bool, polled: Double?, due: Double?,
                       sample: (_ previous: VSyncGrid?, _ polled: Double) -> VSyncGrid?) {
        let previous = previousGrid
        for case let .sampleGrid(polled, due) in step(.sync(now: now, active: active, polled: polled, due: due)) {
            step(.grid(now: now, polled: polled, due: due, grid: sample(previous, polled)))
        }
    }

    func pollOnlyDeadline(polled: Double?, due: Double?) -> Double? {
        guard let due else { return nil }
        guard let polled else { return due }
        if case let .armed(ticket, deadline, at, _, _) = self, polled == ticket, due == deadline {
            return at
        }
        return max(due, polled + WindowPacingConstants.timerFrame)
    }

    func deadline(polled: Double?, due: Double?, motion: Double?, active: Bool) -> Double? {
        let poll = (active ? self : PollPace.idle).pollOnlyDeadline(polled: polled, due: due)
        guard let motion else { return poll }
        return min(motion, poll ?? motion)
    }

    /// Schedule only sub-frame app polls against a display grid. Motion,
    /// caret, callback and pending input deadlines remain independently due.
    mutating func wake<State>(_ runtime: Runtime<State>, after now: Double, active: Bool,
                              wall: Double, started: Double, scale: Double,
                              refresh: () -> Int32) -> Double? {
        guard scale.isFinite && scale > 0 else { return runtime.nextWakeDeadline(after: now) }
        let due = runtime.pollWakeDeadline().map { started + $0 / scale }
        let polled = due == nil ? nil : started + runtime.polledAt() / scale
        sync(now: wall, active: active, polled: polled, due: due) { previous, at in
            .desktop(now: wall, refreshHz: refresh(), previous: previous, polled: at)
        }
        guard let poll = pollOnlyDeadline(polled: polled, due: due) else {
            return runtime.nextWakeDeadline(after: now)
        }
        let other = runtime.nextWakeDeadline(after: now, includePaint: true, includePoll: false)
        let next = max(now, (poll - started) * scale)
        return min(next, other ?? next)
    }
}


extension Runtime {
    /// The Swift Win32 host keeps legacy polling clients alive when they
    /// supplied no wake. An explicit poll deadline always retains its cadence.
    func windowsPollDeadline(_ proposed: Double?, at now: Double, timeScale: Double) -> Double? {
        guard poll != nil, pollWakeDeadline() == nil else { return proposed }
        return min(proposed ?? .infinity, now + timeScale * 0.016)
    }
}
