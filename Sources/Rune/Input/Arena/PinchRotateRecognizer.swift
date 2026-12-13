import Foundation
import RuneMotion

public enum GestureChannel: Sendable, Hashable { case pan, pinch, rotate }

public enum GestureDominance: Sendable, Hashable {
    case simultaneous
    case dominantLock
    case pinchRotateExclusive
    case custom(panPinch: Bool, panRotate: Bool, pinchRotate: Bool)

    public func allows(_ a: GestureChannel, _ b: GestureChannel) -> Bool {
        if a == b { return true }
        switch self {
        case .simultaneous: return true
        case .dominantLock: return false
        case .pinchRotateExclusive: return a == .pan || b == .pan
        case .custom(let panPinch, let panRotate, let pinchRotate):
            if a != .rotate && b != .rotate { return panPinch }
            if a != .pinch && b != .pinch { return panRotate }
            return pinchRotate
        }
    }
}

/// Tracks all active fingers while a stable pair drives pan, pinch and
/// rotation. Replacing one finger reanchors the pair without a motion jump.
public struct PinchRotateRecognizer: ArenaMember, Sendable {
    private enum Pan: Sendable {
        case disabled, locked
        case armed(Vec2)
        case active(previous: Vec2, total: Vec2)
    }
    private enum Pinch: Sendable {
        case disabled, locked
        case armed(Float)
        case active(previous: Float)
    }
    private enum Rotate: Sendable {
        case disabled, locked
        case armed(previous: Float?, accumulated: Float)
        case active(previous: Float)
    }

    private var enablePan = true
    private var enablePinch = true
    private var enableRotate = true
    private var forcePanOnPinch = true
    private var dominance = GestureDominance.simultaneous
    private var panSlop = ArenaDefaults.panSlop
    private var spanSlop = ArenaDefaults.spanSlop
    private var minSpan = ArenaDefaults.minSpan
    private var rotateSlop = ArenaDefaults.rotateSlopDeg
    private var minContacts = 2

    private var pan = Pan.disabled
    private var pinch = Pinch.disabled
    private var rotate = Rotate.disabled
    private var arenaWon = false
    private var pair: (UInt64, UInt64)?
    private var mid = Vec2.zero
    private var lastTime: Double = 0
    private var pending: [RecognizerOutput] = []

    public var name: String { "pinch_rotate" }
    public private(set) var priority = 0
    public private(set) var trackedContacts: [ArenaContact] = []
    public private(set) var dominantChannel: GestureChannel?
    public var contactCount: Int { trackedContacts.count }

    public init() {}
    public static func pinchOnly() -> Self {
        Self().withPan(false).withRotate(false).withForcePanOnPinch(false)
    }
    public static func rotateOnly() -> Self {
        Self().withPan(false).withPinch(false).withForcePanOnPinch(false)
    }
    public static func twoFingerPanOnly() -> Self {
        Self().withPinch(false).withRotate(false).withForcePanOnPinch(false)
    }

    public func withPan(_ enabled: Bool) -> Self {
        var copy = self
        copy.enablePan = enabled
        return copy
    }
    public func withPinch(_ enabled: Bool) -> Self {
        var copy = self
        copy.enablePinch = enabled
        return copy
    }
    public func withRotate(_ enabled: Bool) -> Self {
        var copy = self
        copy.enableRotate = enabled
        return copy
    }
    public func withDominance(_ value: GestureDominance) -> Self {
        var copy = self
        copy.dominance = value
        return copy
    }
    public func withForcePanOnPinch(_ enabled: Bool) -> Self {
        var copy = self
        copy.forcePanOnPinch = enabled
        return copy
    }
    public func withPanSlop(_ slop: Float) -> Self {
        var copy = self
        copy.panSlop = arenaSlop(slop, ArenaDefaults.panSlop)
        return copy
    }
    public func withSpanSlop(_ slop: Float) -> Self {
        var copy = self
        copy.spanSlop = arenaSlop(slop, ArenaDefaults.spanSlop)
        return copy
    }
    public func withMinSpan(_ points: Float) -> Self {
        var copy = self
        copy.minSpan = max(1, arenaSlop(points, ArenaDefaults.minSpan))
        return copy
    }
    public func withRotateSlopDeg(_ degrees: Float) -> Self {
        var copy = self
        copy.rotateSlop = arenaSlop(degrees, ArenaDefaults.rotateSlopDeg)
        return copy
    }
    public func withMinContacts(_ count: Int) -> Self {
        var copy = self
        copy.minContacts = max(2, count)
        return copy
    }
    public func withPriority(_ priority: Int) -> Self {
        var copy = self
        copy.priority = priority
        return copy
    }

    public func isChannelActive(_ channel: GestureChannel) -> Bool {
        switch channel {
        case .pan: if case .active = pan { return true }
        case .pinch: if case .active = pinch { return true }
        case .rotate: if case .active = rotate { return true }
        }
        return false
    }

    private var isActive: Bool {
        isChannelActive(.pan) || isChannelActive(.pinch) || isChannelActive(.rotate)
    }

    private func canActivate(_ channel: GestureChannel) -> Bool {
        (!isChannelActive(.pan) || dominance.allows(.pan, channel))
            && (!isChannelActive(.pinch) || dominance.allows(.pinch, channel))
            && (!isChannelActive(.rotate) || dominance.allows(.rotate, channel))
    }

    private mutating func applyDominance(_ winner: GestureChannel) {
        if dominantChannel == nil { dominantChannel = winner }
        if !dominance.allows(winner, .pan), case .armed = pan { pan = .locked }
        if !dominance.allows(winner, .pinch), case .armed = pinch { pinch = .locked }
        if !dominance.allows(winner, .rotate), case .armed = rotate { rotate = .locked }
    }

    private struct Sample {
        var midpoint: Vec2?
        var span: Float
        var angle: Float?

        init(_ a: Vec2, _ b: Vec2, minSpan: Float) {
            let m = Vec2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
            midpoint = m.x.isFinite && m.y.isFinite ? m : nil
            span = arenaDistance(a, b)
            if span.isFinite && span >= minSpan {
                // Screen coordinates point down. Report counterclockwise turns as positive.
                let value = atan2f(-(b.y - a.y), b.x - a.x) * (180 / Float.pi)
                angle = value.isFinite ? value : nil
            }
        }
    }

    private static func wrapped(_ degrees: Float) -> Float {
        guard degrees.isFinite else { return 0 }
        let remainder = (degrees + 180).truncatingRemainder(dividingBy: 360)
        let value = (remainder < 0 ? remainder + 360 : remainder) - 180
        return value == -180 ? 180 : value
    }

    private mutating func anchor(_ a: ArenaContact, _ b: ArenaContact, replacing: Bool) {
        let sample = Sample(a.pos, b.pos, minSpan: minSpan)
        pair = (a.id, b.id)
        if !replacing {
            mid = sample.midpoint ?? .zero
            dominantChannel = nil
            pan = enablePan ? .armed(mid) : .disabled
            pinch = enablePinch ? .armed(sample.span) : .disabled
            rotate = enableRotate ? .armed(previous: sample.angle, accumulated: 0) : .disabled
            return
        }
        if let p = sample.midpoint { mid = p }
        switch pan {
        case .armed: pan = .armed(mid)
        case .active(_, let total): pan = .active(previous: mid, total: total)
        default: break
        }
        switch pinch {
        case .armed: pinch = .armed(sample.span)
        case .active: pinch = .active(previous: sample.span.isFinite ? max(minSpan, sample.span) : minSpan)
        default: break
        }
        switch rotate {
        case .armed(_, let total): rotate = .armed(previous: sample.angle, accumulated: total)
        case .active(let previous): rotate = .active(previous: sample.angle ?? previous)
        default: break
        }
    }

    private mutating func emit(_ output: RecognizerOutput, into out: inout [RecognizerOutput]) {
        if arenaWon { out.append(output) } else { pending.append(output) }
    }

    private mutating func resetChannels() {
        pair = nil
        dominantChannel = nil
        pan = .disabled
        pinch = .disabled
        rotate = .disabled
    }

    private mutating func endChannels(cancelled: Bool, count: Int, into out: inout [RecognizerOutput]) {
        if case .active(_, let total) = pan {
            emit(.pan(phase: .ended, pos: mid, dx: 0, dy: 0, totalDx: total.x, totalDy: total.y,
                      time: lastTime, cancelled: cancelled), into: &out)
        }
        if case .active = pinch {
            emit(.pinch(phase: .ended, mid: mid, delta: 0, contactCount: count,
                        time: lastTime, cancelled: cancelled), into: &out)
        }
        if case .active = rotate {
            emit(.rotate(phase: .ended, mid: mid, degrees: 0, contactCount: count,
                         time: lastTime, cancelled: cancelled), into: &out)
        }
        resetChannels()
    }

    private mutating func startPan(_ total: Vec2, into out: inout [RecognizerOutput]) {
        pan = .active(previous: mid, total: total)
        emit(.pan(phase: .began, pos: mid, dx: 0, dy: 0, totalDx: 0, totalDy: 0,
                  time: lastTime, cancelled: false), into: &out)
    }

    private mutating func movePan(into out: inout [RecognizerOutput]) {
        let dx: Float, dy: Float, total: Vec2
        switch pan {
        case .disabled, .locked: return
        case .armed(let origin):
            let d = arenaDistance(origin, mid)
            guard d.isFinite, d > panSlop else { return }
            guard canActivate(.pan) else { pan = .locked; return }
            let scale = (d - panSlop) / d
            dx = (mid.x - origin.x) * scale
            dy = (mid.y - origin.y) * scale
            total = Vec2(dx, dy)
            startPan(total, into: &out)
            applyDominance(.pan)
        case .active(let previous, let prior):
            dx = mid.x - previous.x
            dy = mid.y - previous.y
            total = Vec2(prior.x + dx, prior.y + dy)
            pan = .active(previous: mid, total: total)
            guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        }
        emit(.pan(phase: .changed, pos: mid, dx: dx, dy: dy, totalDx: total.x, totalDy: total.y,
                  time: lastTime, cancelled: false), into: &out)
    }

    private mutating func movePinch(_ span: Float, into out: inout [RecognizerOutput]) {
        guard span.isFinite else { return }
        let current = max(span, minSpan)
        let delta: Float
        switch pinch {
        case .disabled, .locked: return
        case .armed(let initial):
            guard initial.isFinite else { pinch = .armed(span); return }
            let diff = span - initial
            guard abs(diff) > spanSlop else { return }
            guard canActivate(.pinch) else { pinch = .locked; return }
            let boundary = max(minSpan, diff > 0 ? initial + spanSlop : initial - spanSlop)
            delta = current / boundary - 1
            if forcePanOnPinch, case .armed = pan, dominance.allows(.pinch, .pan), canActivate(.pan) {
                startPan(.zero, into: &out)
            }
            pinch = .active(previous: current)
            applyDominance(.pinch)
            emit(.pinch(phase: .began, mid: mid, delta: 0, contactCount: contactCount,
                        time: lastTime, cancelled: false), into: &out)
        case .active(let previous):
            delta = current / previous - 1
            pinch = .active(previous: current)
            guard delta.isFinite, delta != 0 else { return }
        }
        emit(.pinch(phase: .changed, mid: mid, delta: delta.isFinite ? delta : 0,
                    contactCount: contactCount, time: lastTime, cancelled: false), into: &out)
    }

    private mutating func moveRotate(_ angle: Float, into out: inout [RecognizerOutput]) {
        let degrees: Float
        switch rotate {
        case .disabled, .locked: return
        case .armed(let previous, let total):
            guard let previous else { rotate = .armed(previous: angle, accumulated: 0); return }
            let sum = total + Self.wrapped(angle - previous)
            guard abs(sum) > rotateSlop else {
                rotate = .armed(previous: angle, accumulated: sum)
                return
            }
            guard canActivate(.rotate) else { rotate = .locked; return }
            degrees = sum > 0 ? sum - rotateSlop : sum + rotateSlop
            rotate = .active(previous: angle)
            applyDominance(.rotate)
            emit(.rotate(phase: .began, mid: mid, degrees: 0, contactCount: contactCount,
                         time: lastTime, cancelled: false), into: &out)
        case .active(let previous):
            degrees = Self.wrapped(angle - previous)
            rotate = .active(previous: angle)
            guard degrees != 0 else { return }
        }
        emit(.rotate(phase: .changed, mid: mid, degrees: degrees, contactCount: contactCount,
                     time: lastTime, cancelled: false), into: &out)
    }

    public mutating func onEvent(_ event: ArenaEvent, contacts: ContactTracker,
                                 out: inout [RecognizerOutput]) -> ArenaDecision {
        guard case .pointer(let ev) = event else { return .pending }
        lastTime = ev.time
        trackedContacts.removeAll(keepingCapacity: true)
        trackedContacts.append(contentsOf: contacts.contacts)
        switch ev.kind {
        case .down:
            if pair == nil, contacts.count >= minContacts, let (a, b) = contacts.primaryPair {
                anchor(a, b, replacing: false)
            }
        case .move:
            guard let (first, second) = pair, ev.contactId == first || ev.contactId == second,
                  let a = contacts.get(first), let b = contacts.get(second) else { return .pending }
            let active = isActive
            let sample = Sample(a.pos, b.pos, minSpan: minSpan)
            if let midpoint = sample.midpoint { mid = midpoint }
            movePan(into: &out)
            movePinch(sample.span, into: &out)
            if let angle = sample.angle { moveRotate(angle, into: &out) }
            if !active && isActive && !arenaWon { return .accept }
        case .up, .cancel:
            if let (first, second) = pair {
                if contacts.count < minContacts {
                    endChannels(cancelled: ev.kind == .cancel, count: contacts.count, into: &out)
                } else if ev.contactId == first || ev.contactId == second, let (a, b) = contacts.primaryPair {
                    anchor(a, b, replacing: true)
                }
            }
            if contacts.isEmpty && !arenaWon && !isActive { return .reject }
        }
        return .pending
    }

    public mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput]) {
        switch resolution {
        case .accepted:
            arenaWon = true
            out.append(contentsOf: pending)
        case .rejected: resetChannels()
        case .cancelled:
            if arenaWon { endChannels(cancelled: true, count: 0, into: &out) }
            else { resetChannels() }
            trackedContacts.removeAll(keepingCapacity: true)
        }
        pending.removeAll(keepingCapacity: true)
    }

    public mutating func reset() {
        arenaWon = false
        resetChannels()
        mid = .zero
        lastTime = 0
        trackedContacts.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
    }
}
