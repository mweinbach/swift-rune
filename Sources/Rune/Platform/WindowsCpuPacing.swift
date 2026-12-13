/// CPU submission is an immediate blit. Suppress internal redraw bursts during
/// the remainder of the monitor period without waking an otherwise idle HWND.
enum WindowsCpuPacing: Equatable, Sendable {
    case idle
    case cooldown(until: Double, pendingRedraw: Bool)
    case animating(until: Double)

    enum Event {
        case redraw(Double)
        case due(Double)
        case settled(until: Double, idle: Bool)
        case stop
    }

    var deadline: Double? {
        switch self {
        case let .animating(until), let .cooldown(until, true): until
        default: nil
        }
    }

    /// Returns true exactly when a caller may draw a frame.
    @discardableResult
    mutating func step(_ event: Event) -> Bool {
        switch event {
        case .redraw(let now):
            switch self {
            case .cooldown(let until, _) where now < until:
                self = .cooldown(until: until, pendingRedraw: true)
            case .animating(let until) where now < until: break
            default:
                self = .idle
                return true
            }
        case .due(let now):
            guard let deadline, now >= deadline else { return false }
            self = .idle
            return true
        case .settled(let until, let idle):
            self = idle ? .cooldown(until: until, pendingRedraw: false) : .animating(until: until)
        case .stop:
            self = .idle
        }
        return false
    }
}

/// Each CPU surface keeps its own phase. The first monitor period needs no DWM
/// call, keeping the expensive cold query off the first input and layout paths.
struct WindowsCpuRefreshGrid: Sendable {
    private var sample: (at: Double, rate: UInt32?, grid: VSyncGrid)?

    mutating func next(at now: Double, monitorMillisHz rate: UInt32?,
                       query: (Double) -> VSyncGrid? = VSyncGrid.queryDwm) -> Double {
        if let sample, sample.rate == rate, now < sample.at + PollPaceConstants.refreshTTL {
            return PollPaceConstants.nextTick(after: now, grid: sample.grid)
        }
        let dwm = sample == nil ? nil : query(now)
        let grid = VSyncGrid.resolve(dwm: dwm, monitorMillisHz: rate, previous: sample?.grid, anchor: now)
            ?? VSyncGrid(timebase: now, interval: WindowPacingConstants.timerFrame)
        sample = (now, rate, grid)
        return PollPaceConstants.nextTick(after: now, grid: grid)
    }
}

/// Lives with a single retained CPU image, including its final handover frame.
struct WindowsCpuClock: Sendable {
    private(set) var pacing = WindowsCpuPacing.idle
    private var grid = WindowsCpuRefreshGrid()

    mutating func delay(at now: Double, timer: Bool) -> Double? {
        if timer && pacing.step(.due(now)) { return nil }
        if pacing.step(.redraw(now)) { return nil }
        return pacing.deadline
    }

    mutating func settle(at now: Double, active: Bool, refreshHz: Int32) {
        let rate = refreshHz > 0 ? UInt32(clamping: UInt64(refreshHz) * 1_000) : nil
        let until = grid.next(at: now, monitorMillisHz: rate)
        pacing.step(.settled(until: until, idle: !active))
    }

    mutating func stop() { pacing.step(.stop) }

    @discardableResult
    mutating func displayChanged() -> Bool {
        let pending = pacing.deadline != nil
        self = Self()
        return pending
    }
}
