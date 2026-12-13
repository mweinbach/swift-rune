import Foundation
import Rune
import RuneMotion

// MARK: - RollingText wheel (`containers/rolling_text/wheel.rs`)
//
// rolling-number's motion, for Rune: its critically damped spring, the wheel target in the
// number's direction, the outward cascade of new glyphs, where new and leaving columns slide
// from and to, and the entrance that holds a new digit below its slot while room opens.

/// The order new glyphs cascade in (`rune_kit::Cascade`).
public enum Cascade: Sendable, Equatable, Hashable {
    /// From the digits already on screen outward, so a growing number grows from them; left to
    /// right when nothing stays. Digits rolling in place roll together. The default.
    case outward
    /// Left to right across every changing glyph, rolling ones included, like a departure board.
    case start
    /// Right to left across every changing glyph.
    case end
    /// Every new glyph at once.
    case none

    public static let `default`: Cascade = .outward
}

public enum RollingTextWheel {
    static let tau: Float = 2 * Float.pi

    /// rolling-number's spring over `duration` seconds: `x(t) = target + (d + (v + 10d)·t)·e^(−10t)`
    /// with `t` in durations, critically damped at `ω = 10 / duration`.
    public static func spring(_ duration: Float) -> Spring {
        Spring(duration: max(duration, 1e-3) * tau / 10.0, bounce: 0.0)
    }

    /// The duration a spring of this period stands for (the inverse of `spring(_:)`).
    public static func durationOf(_ spring: Spring) -> Float {
        spring.duration * 10.0 / tau
    }

    @inline(__always)
    static func divEuclid(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b < 0) ? (b > 0 ? q - 1 : q + 1) : q
    }

    @inline(__always)
    static func remEuclid(_ a: Int64, _ b: Int64) -> Int64 {
        let r = a % b
        return r < 0 ? r + abs(b) : r
    }

    /// The nearest wheel position showing `index` from `position`, rolling only the way `trend`
    /// points (up for `1`, down for `-1`, the short way for `0`).
    public static func rollTarget(_ position: Int64, _ index: Int64, _ trend: Int) -> Int64 {
        var target = divEuclid(position, 10) * 10 + index
        if trend > 0 && target < position {
            target += 10
        } else if trend < 0 && target > position {
            target -= 10
        } else if trend == 0 {
            let d = position - target
            target += Int64((Double(d) / 10.0).rounded()) * 10
        }
        return target
    }

    private static let faceStrings = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]

    static func faceString(_ position: Int64) -> String {
        faceStrings[Int(remEuclid(position, 10))]
    }

    /// The face a wheel shows at `position`.
    public static func face(_ position: Int64) -> Character {
        Character(UnicodeScalar(UInt8(48 + remEuclid(position, 10))))
    }

    /// rolling-number's `entryRanks`: 0 for tokens that stay, then 1, 2, ... in cascade order.
    public static func entryRanks(_ retained: [Bool], _ cascade: Cascade) -> [Int] {
        switch cascade {
        case .none:
            return retained.map { $0 ? 0 : 1 }
        case .start:
            var rank = 0
            return retained.map {
                if $0 { return 0 }
                rank += 1
                return rank
            }
        case .end:
            var ranks = [Int](repeating: 0, count: retained.count)
            var rank = 0
            for i in retained.indices.reversed() where !retained[i] {
                rank += 1
                ranks[i] = rank
            }
            return ranks
        case .outward:
            break
        }
        var ranks = retained.indices.map { retained[$0] ? 0 : $0 + 1 }
        if !retained.contains(true) { return ranks }
        var last: Int? = nil
        for i in retained.indices {
            if retained[i] {
                last = i
            } else {
                ranks[i] = last.map { i - $0 } ?? Int.max
            }
        }
        last = nil
        for i in retained.indices.reversed() {
            if retained[i] {
                last = i
            } else if let l = last {
                ranks[i] = min(ranks[i], l - i)
            }
        }
        return ranks
    }

    /// rolling-number's `collapsePositions`: each key missing from `positions` takes the x of the
    /// next key that has one, or the end of the last one when none follows (`edge` when there are
    /// none at all). New columns slide out from there, leaving ones into it.
    public static func collapse(_ keys: [String], _ positions: (String) -> (Float, Float)?, edge: Float) -> [Float?] {
        var out = [Float?](repeating: nil, count: keys.count)
        var pending: [Int] = []
        var end = edge
        for (i, k) in keys.enumerated() {
            if let (x, w) = positions(k) {
                for p in pending { out[p] = x }
                pending.removeAll(keepingCapacity: true)
                end = x + w
            } else {
                pending.append(i)
            }
        }
        for p in pending { out[p] = end }
        return out
    }

    /// How long the entrance holds a new digit below its slot, in durations.
    public static let hold: Float = 0.14

    /// rolling-number's `entrance` as an easing for a presence offset that starts one line below:
    /// 14 % of the duration holding while horizontal room opens, then a critically damped rise,
    /// `h·(1 + 10p)·e^(−10p)`, sampled at the same 49 points.
    public static let entrance: [Vec2] = (0...48).map { i in
        let x = Float(i) / 48.0
        if i == 48 { return Vec2(1.0, 1.0) }
        let p = min(max((x - hold) / (1.0 - hold), 0.0), 1.0)
        return Vec2(x, 1.0 - (1.0 + 10.0 * p) * expf(-10.0 * p))
    }

    /// The share of a 0.035-line vertical smear rolling-number blends in at each of 49 points of a
    /// roll of `rows` faces from rest (`blurEnvelope`): none below 4 rows a second, all of it by
    /// `full` rows a second (24 for a roll, 6 for an entrance).
    public static func blurEnvelope(rows: Float, duration: Float, full: Float) -> [Float] {
        var out = [Float](repeating: 0, count: 49)
        func position(_ t: Float) -> Float { rows * (1.0 - (1.0 + 10.0 * t) * expf(-10.0 * t)) }
        let step = duration / 48.0
        let onset = full / 6.0
        for i in 1..<48 {
            let t = Float(i) / 48.0
            let speed = abs((position(t + 1.0 / 48.0) - position(t - 1.0 / 48.0)) / (2.0 * step))
            out[i] = min(max((speed - onset) / (full - onset), 0.0), 1.0)
        }
        return out
    }

    private final class BeatCache: @unchecked Sendable {
        let lock = NSLock()
        var map: [UInt64: ([Beat]?, [Beat]?)] = [:]
    }

    private static let beatCache = BeatCache()

    /// Keyframes for a roll of `rows` faces over `duration`: the sharp strip's opacity and the
    /// smear's, or none when the roll never gets fast enough to smear. Built once per roll length
    /// and duration (in 10 ms steps) and kept for the life of the process, at most 256 of them.
    public static func blurBeats(rows: UInt64, duration: Float) -> (sharp: [Beat]?, smear: [Beat]?) {
        let rows = min(rows, 12)
        guard rows > 0, duration.isFinite, duration >= 0 else { return (nil, nil) }
        let ms = UInt32(min(Double(UInt32.max), Double((duration * 100.0).rounded())))
        let cacheKey = (rows << 32) | UInt64(ms)
        beatCache.lock.lock()
        defer { beatCache.lock.unlock() }
        if let b = beatCache.map[cacheKey] { return b }
        if beatCache.map.count >= 256 { return (nil, nil) }
        let d = Float(ms) / 100.0
        let env = blurEnvelope(rows: Float(rows), duration: d, full: 24.0)
        func beats(_ f: (Float) -> Float) -> [Beat] {
            (0..<49).map { i in
                Beat(at: Double(d) * Double(i) / 48.0).opacity(f(env[i])).easing(.linear)
            }
        }
        let b: ([Beat]?, [Beat]?) = env.allSatisfy({ $0 == 0 }) ? (nil, nil) : (beats { 1.0 - $0 }, beats { $0 })
        beatCache.map[cacheKey] = b
        return b
    }
}
