import Foundation
import RuneMotion

/// A growth stack whose width changed: its rows measure at the new width at once,
/// but their new heights wait until the width is stable, and a streaming row
/// shrinks only a while after (`crates/rune/src/runtime/types.rs:472`).
public enum WidthHold: Equatable, Sendable {
    case off
    /// Heights wait until `until`; a streaming row may shrink from `shrinkFrom`.
    case rewrap(until: Double, shrinkFrom: Double)

    /// Seconds new heights wait after a width change (`WidthHold::HOLD`).
    public static let hold: Double = 0.12
    /// Seconds a streaming row keeps its height after a width change before shrinking (`WidthHold::SHRINK`).
    public static let shrink: Double = 0.4

    /// The width changed at `now` (`WidthHold::rewrap`).
    public static func rewrap(at now: Double) -> WidthHold {
        .rewrap(until: now + hold, shrinkFrom: now + shrink)
    }

    /// Whether a height set at `at` waits for the width to settle (`WidthHold::defers`).
    public func defers(at time: Double) -> Bool {
        if case let .rewrap(until, _) = self {
            return time < until
        }
        return false
    }

    /// Whether a streaming row may shrink at `now` (`WidthHold::may_shrink`).
    public func mayShrink(at now: Double) -> Bool {
        if case let .rewrap(_, shrinkFrom) = self {
            return now >= shrinkFrom
        }
        return true
    }
}

/// Per-row growth/fold tracking entry (`GrowTrack` + layout metadata).
internal struct RuntimeGrowthEntry: Sendable {
    var track: GrowTrack
    var edge: StreamEdge
    var spring: Spring
    var foldLimit: Float
    var naturalHeight: Float = 0
    var withheld: Float = 0
    var lastWidth: Float = 0
    var lastFirstChildTop: Float? = nil
    var contentSlide: (was: Float, dy: Float)? = nil
    private(set) var featherTop: Float?
    private(set) var featherDepth: Float = 0

    /// An open stream can lag added content or temporarily hold space
    /// already shown when a rewrap makes the natural box shorter. Layout
    /// must keep both the row and following siblings on the same height.
    var needsStreamingHeightClamp: Bool {
        track.streaming && (abs(track.h - naturalHeight) > 0.1 || withheld > 0.01)
    }

    /// The feather cannot move back over lines the reader has already
    /// seen. A rewrap may temporarily conceal extra content below it.
    mutating func prepareFeather(rewrapping: Bool, revealRemaining: @autoclosure () -> Float = 0) {
        let row = track
        let paced = row.streaming || row.isPaced
        let withheld = row.streaming ? max(0, naturalHeight - row.target) : 0
        guard edge.clip && !(edge.overflow && paced),
              row.h < row.target - 0.01 || row.mask > 0.01 || withheld > 0.01 || rewrapping || row.isShuttingFold else {
            if edge.clip && !edge.overflow && paced && row.target >= row.h - 1e-3 {
                // A fully visible line is also a boundary. Restarting a stream
                // must never put the moving mask over already revealed text.
                featherTop = max(featherTop ?? -.infinity, row.h)
            } else {
                featherTop = nil
            }
            featherDepth = 0
            return
        }
        let growth = row.moving
            ? min(1, max(max(0, row.target - row.h) * 0.25, row.mask / max(1, edge.maskMax)))
            : 0
        let reveal = withheld > 0.01 && growth < 1 ? revealRemaining() : 0
        let floor = edge.floor + max(0, edge.maskMax * 0.5 - edge.floor) * max(growth, reveal)
        var depth = max(row.mask, min(withheld, floor), rewrapping ? edge.floor : 0)
        if paced && row.target >= row.h - 1e-3 {
            if let top = featherTop { depth = min(depth, max(0, row.h - top)) }
            featherTop = max(featherTop ?? -.infinity, row.h - depth)
        } else {
            featherTop = nil
        }
        featherDepth = depth
    }

    // The packed sign selects a spatial falloff curve. GrowTrack.linearEdge
    // controls how quickly the depth arrives, independent of the smoothstep
    // profile used for every growing row (growth_rows.rs).
    var signedFeather: Float? {
        guard featherDepth > 0.01 else { return nil }
        return featherDepth
    }
}

/// Consecutive `foldGlide` rows in one growth stack that open or shut together on one spring (`GrowthRun`).
internal enum RuntimeGrowthRun: Sendable {
    case formed(rows: [String], extents: [Float], targets: [Float], track: GrowTrack)
    case broken

    static func link(keys: [String], grows: [String: RuntimeGrowthEntry]) -> RuntimeGrowthRun? {
        guard keys.count > 1 else { return nil }
        var entries: [RuntimeGrowthEntry] = []
        entries.reserveCapacity(keys.count)
        for k in keys {
            guard let e = grows[k] else { return nil }
            entries.append(e)
        }
        guard let spring = entries[0].track.glide else { return nil }
        var track = GrowTrack.settled(entries.reduce(0) { $0 + $1.track.h })
        track.setKind(
            streaming: false,
            whole: true,
            glide: (FoldGlide(spring: spring, feather: entries[0].track.feather), .infinity)
        )
        track.retarget(entries.reduce(0) { $0 + $1.track.target })
        return .formed(
            rows: keys,
            extents: entries.map { max($0.track.target, $0.track.h) },
            targets: entries.map { $0.track.target },
            track: track
        )
    }

    mutating func commit(order: [String], grows: inout [String: RuntimeGrowthEntry]) -> Bool {
        guard case .formed(let rows, let extents, let targets, let track) = self else { return false }
        let aims = zip(rows, targets).allSatisfy { k, t in
            guard let row = grows[k] else { return t <= 1e-4 }
            return abs(row.track.target - t) < 1e-4 && (t <= 1e-4 || order.contains(k))
        }
        let present = rows.compactMap { order.firstIndex(of: $0) }
        let contiguous = present.count < 2 || zip(present, present.dropFirst()).allSatisfy { $1 == $0 + 1 }
        if aims && !present.isEmpty && contiguous {
            return true
        }
        let speed = track.v
        for (k, extent) in zip(rows, extents) {
            if var g = grows[k], g.track.h > 1e-4, g.track.h < extent - 1e-4,
               abs(g.track.h - g.track.target) > 1e-4 {
                g.track.v = speed
                grows[k] = g
            }
        }
        self = .broken
        return false
    }

    var rows: [String] {
        switch self {
        case .formed(let rows, _, _, _): return rows
        case .broken: return []
        }
    }

    var moving: Bool {
        if case .formed(_, _, _, let track) = self {
            return track.moving
        }
        return false
    }

    mutating func step(
        by dt: Float,
        spring: Spring,
        edge: StreamEdge,
        grows: inout [String: RuntimeGrowthEntry]
    ) -> Float {
        guard case .formed(let rows, let extents, let targets, var track) = self else { return 0 }
        track.step(by: dt, spring: spring, edge: edge, carryingTail: false)
        var left = track.h
        var grown: Float = 0
        for (k, extent) in zip(rows, extents) {
            let h = max(0, min(left, extent))
            left -= extent
            guard var entry = grows[k] else { continue }
            let atEdge = h > 1e-4 && h < extent - 1e-4
            grown += max(0, h - entry.track.h)
            entry.track.h = h
            entry.track.v = atEdge ? track.v : 0
            entry.track.mask = atEdge ? track.mask : 0
            grows[k] = entry
        }
        self = .formed(rows: rows, extents: extents, targets: targets, track: track)
        return grown
    }
}

/// Per-`growth(...)` stack state for width-change rewrap deferral, closing rows, and fold runs (`RowStack` in `types.rs`).
internal struct RuntimeGrowthStackState: Sendable {
    var window: Vec2? = nil
    var width: Float
    var widthHold: WidthHold
    var pendingHeights: [String: Float] = [:]
    /// Row growth keys (`growth:<path>` / `fold:<path>`) in presented order, including closing rows.
    var order: [String] = []
    /// Removed row growth keys mapped to when their space starts closing.
    var closing: [String: Double] = [:]
    var gap: Float = 0
    /// Room below the last row beyond the stack's own bottom padding and border.
    var trailingSpace: Float = 0
    var spring: Spring = Growth.spring
    var edge: StreamEdge = .feather
    /// Fold rows opening or shutting together as one block.
    var runs: [RuntimeGrowthRun] = []
    var tailHandoff: TailHandoff?

    /// A deferred shrink keeps the clock awake but does not add space.
    func rowGrowing(_ key: String, _ row: GrowTrack) -> Bool {
        let edge = row.h + 1.0 / 128.0
        return row.target > edge || pendingHeights[key].map { $0 > edge } == true
    }

    init(
        width: Float,
        widthHold: WidthHold = .off,
        pendingHeights: [String: Float] = [:],
        order: [String] = [],
        closing: [String: Double] = [:],
        gap: Float = 0,
        spring: Spring = Growth.spring,
        edge: StreamEdge = .feather,
        runs: [RuntimeGrowthRun] = []
    ) {
        self.width = width
        self.widthHold = widthHold
        self.pendingHeights = pendingHeights
        self.order = order
        self.closing = closing
        self.gap = gap
        self.spring = spring
        self.edge = edge
        self.runs = runs
    }

    /// Computes vertical shifts for surviving child indices (`survivingKeys`) and extra stack height
    /// contributed by still-closing rows in `order`.
    func closingLayoutAdjustments(
        survivingKeys: [String?],
        growthRows: [String: RuntimeGrowthEntry]
    ) -> (childShiftsY: [Float], stackExtraH: Float) {
        guard !closing.isEmpty else {
            return ([Float](repeating: 0, count: survivingKeys.count), 0)
        }
        var keyToChildIndex: [String: Int] = [:]
        var hasSurviving = false
        for (idx, k) in survivingKeys.enumerated() {
            if let k {
                keyToChildIndex[k] = idx
                hasSurviving = true
            }
        }
        var childShifts = [Float](repeating: 0, count: survivingKeys.count)
        var accumClosing: Float = 0
        var seenClosing = false
        for k in order {
            if closing[k] != nil, let entry = growthRows[k] {
                if hasSurviving {
                    accumClosing += max(0, entry.track.h) + gap
                } else {
                    if seenClosing {
                        accumClosing += gap
                    }
                    accumClosing += max(0, entry.track.h)
                    seenClosing = true
                }
            } else if let cIdx = keyToChildIndex[k] {
                childShifts[cIdx] = accumClosing
            }
        }
        return (childShifts, accumClosing)
    }
}
