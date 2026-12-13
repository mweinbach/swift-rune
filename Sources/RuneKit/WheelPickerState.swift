#if !RuneKitCoreOnly || RuneKitWheelPicker
import Foundation
import Rune

public enum WheelPhase: Sendable, Hashable {
    case idle, dragging, settling
}

struct WheelStepOutcome: Equatable {
    var consumed = false
    var committed: Int?
    var live: Int?
    var haptic = false
    var needsWake = false
}

/// One wheel's physical and keyboard state. Offsets and velocities stay in rows
/// and rows per second. A looping spring can cross the seam multiple times
/// without reversing direction or changing its destination.
public struct WheelPickerState: Sendable, Equatable {
    private static let frameDT = 1.0 / 60
    private static let positionEpsilon = 0.002
    private static let velocityEpsilon = 0.02

    public private(set) var offset: Double = 0
    public private(set) var velocity: Double = 0
    public private(set) var selectedIndex: Int?
    public private(set) var phase: WheelPhase = .idle
    private var targetOffset: Double = 0
    private var len = 0
    private var looping = false
    private var haptics = true
    private var lastTickIndex: Int?
    private var dragStartOffset: Double = 0
    private(set) var dragStartSelected: Int?
    private var wheelActive = false
    private var wheelStartSelected: Int?
    private var typeahead = ""
    private var typeaheadAt = -Double.infinity
    private var lastPollAt: Double?
    private var pendingSettle: Int?
    private(set) var isInitialized = false

    public init() {}

    public static func at(_ index: Int) -> Self {
        var state = Self()
        state.snapToIndex(index)
        return state
    }

    public var targetIndex: Int? { pendingSettle ?? selectedIndex }
    public var isDragging: Bool { phase == .dragging }
    public var isSettling: Bool { phase == .settling }

    public func offsetPx(_ itemHeight: Float) -> Float { Float(offset * Double(itemHeight)) }

    public mutating func setOffset(_ offset: Double) {
        self.offset = offset.isFinite ? offset : 0
        targetOffset = self.offset
        velocity = 0
        phase = .idle
        pendingSettle = nil
        lastPollAt = nil
        isInitialized = true
    }

    public mutating func setOffsetPx(_ pixels: Float, itemHeight: Float) {
        guard itemHeight.isFinite, itemHeight > 0, pixels.isFinite else { return }
        setOffset(Double(pixels) / Double(itemHeight))
    }

    mutating func syncContext(len: Int, looping: Bool, haptics: Bool) {
        self.len = len
        self.looping = looping
        self.haptics = haptics
    }

    public mutating func snapToIndex(_ index: Int) {
        let index = max(0, index)
        setOffset(Double(index))
        selectedIndex = index
        lastTickIndex = index
    }

    public mutating func scrollToIndex(_ index: Int, len: Int, looping: Bool, animated: Bool) {
        guard len > 0 else { return }
        var target = looping ? index % len : max(0, min(index, len - 1))
        if target < 0 { target += len }
        self.len = len
        self.looping = looping
        isInitialized = true
        let delta = looping
            ? circularDelta(from: offset, to: Double(target), len: len)
            : Double(target) - offset
        if !animated || (abs(delta) < Self.positionEpsilon && abs(velocity) < Self.velocityEpsilon) {
            snapToIndex(target)
            return
        }
        targetOffset = offset + delta
        selectedIndex = target
        pendingSettle = target
        phase = .settling
        lastPollAt = nil
    }

    @discardableResult
    public mutating func scrollToValue<Value: Equatable>(
        _ items: [WheelOption<Value>], value: Value, looping: Bool, animated: Bool
    ) -> Int? {
        guard let index = items.firstIndex(where: { !$0.disabled && $0.value == value }) else { return nil }
        scrollToIndex(index, len: items.count, looping: looping, animated: animated)
        return index
    }

    public mutating func beginDrag(currentOffset: Double, currentSelected: Int?) {
        setOffset(currentOffset)
        dragStartOffset = offset
        dragStartSelected = currentSelected
        lastTickIndex = currentSelected
        phase = .dragging
    }

    private mutating func track(_ nearest: Int?) -> Bool {
        guard let nearest else { return false }
        let crossed = nearest != lastTickIndex
        selectedIndex = nearest
        lastTickIndex = nearest
        return crossed
    }

    @discardableResult
    public mutating func updateDrag(
        dyPx: Float, itemHeight: Float, len: Int, looping: Bool, isDisabled: (Int) -> Bool = { _ in false }
    ) -> (nearest: Int?, crossed: Bool) {
        self.len = len
        self.looping = looping
        guard len > 0, itemHeight.isFinite, itemHeight > 0 else { return (nil, false) }
        let rows = dyPx.isFinite ? Double(dyPx) / Double(itemHeight) : 0
        offset = applyWheelBounds(dragStartOffset - rows, len: len, looping: looping, rubberBand: true)
        targetOffset = offset
        phase = .dragging
        let nearest = snapNearestIndex(offset, len: len, looping: looping, isDisabled: isDisabled)
        return (nearest, track(nearest))
    }

    public mutating func cancelDrag() {
        offset = dragStartOffset
        targetOffset = dragStartOffset
        selectedIndex = dragStartSelected
        lastTickIndex = dragStartSelected
        velocity = 0
        phase = .idle
        pendingSettle = nil
        lastPollAt = nil
    }

    @discardableResult
    public mutating func finishDrag(
        velocityYPx: Float, itemHeight: Float, len: Int, looping: Bool, animatePoll: Bool,
        now: Double, isDisabled: (Int) -> Bool = { _ in false }
    ) -> (landing: Int?, crossed: Bool) {
        self.len = len
        self.looping = looping
        guard len > 0, itemHeight.isFinite, itemHeight > 0 else {
            phase = .idle
            velocity = 0
            return (nil, false)
        }
        let speed = velocityYPx.isFinite ? -Double(velocityYPx) / Double(itemHeight) : 0
        let projected = projectLandingOffset(offset, velocityRowsPerSec: speed)
        guard let target = snapNearestIndex(projected, len: len, looping: looping, isDisabled: isDisabled) else {
            cancelDrag()
            return (nil, false)
        }
        if animatePoll {
            targetOffset = looping
                ? projected + circularDelta(from: wrapOffset(projected, len: len), to: Double(target), len: len)
                : Double(target)
            velocity = speed
            pendingSettle = target
            phase = .settling
            lastPollAt = now.isFinite ? now : nil
            return (target, false)
        }
        let crossed = lastTickIndex != target
        snapToIndex(target)
        return (target, crossed)
    }

    public mutating func startGlide(_ index: Int, len: Int, looping: Bool, now: Double) {
        scrollToIndex(index, len: len, looping: looping, animated: true)
        if isSettling && now.isFinite { lastPollAt = now }
    }

    mutating func applyWheel(
        _ event: WheelEvent, itemHeight: Float, len: Int, looping: Bool, animatePoll: Bool,
        now: Double, currentSelected: Int?, isDisabled: (Int) -> Bool
    ) -> WheelStepOutcome {
        self.len = len
        self.looping = looping
        guard len > 0, itemHeight.isFinite, itemHeight > 0 else { return .init() }
        let ended = event.phase == .ended || event.phase == .cancelled
        let moves = abs(event.dy) > Float.ulpOfOne
        guard event.ticks != nil || (moves && abs(event.dy) >= abs(event.dx)) || (ended && wheelActive)
        else { return .init() }
        isInitialized = true
        if !event.precise || event.notch || event.ticks != nil {
            let ticks = event.ticks ?? (event.dy > 0 ? 1 : -1)
            guard ticks.isFinite, abs(ticks) >= Float.ulpOfOne else { return .init(consumed: true) }
            let steps = Int(exactly: ticks.rounded()) ?? (ticks > 0 ? Int.max : -Int.max)
            let delta = steps == 0 ? (ticks > 0 ? -1 : 1) : -max(steps, -Int.max)
            let next = stepEnabledIndex(currentSelected, delta: delta, len: len, looping: looping, isDisabled: isDisabled)
            wheelActive = false
            guard let next else { return .init(consumed: true) }
            let changed = next != currentSelected
            if changed && animatePoll {
                startGlide(next, len: len, looping: looping, now: now)
            } else {
                snapToIndex(next)
            }
            return .init(consumed: true, committed: changed ? next : nil, live: next,
                         haptic: changed, needsWake: isSettling)
        }
        if !wheelActive && (event.phase == .began || moves) {
            if let currentSelected, phase == .idle { offset = Double(currentSelected) }
            wheelActive = true
            wheelStartSelected = currentSelected
            lastTickIndex = currentSelected
        }
        if moves && event.dy.isFinite {
            let next = offset - Double(event.dy) / Double(itemHeight)
            offset = applyWheelBounds(next, len: len, looping: looping, rubberBand: false)
            targetOffset = offset
        }
        let nearest = snapNearestIndex(offset, len: len, looping: looping, isDisabled: isDisabled)
        let crossed = track(nearest)
        var outcome = WheelStepOutcome(consumed: true, live: nearest, haptic: crossed)
        if ended {
            let start = wheelStartSelected
            wheelStartSelected = nil
            wheelActive = false
            if let nearest {
                if animatePoll {
                    startGlide(nearest, len: len, looping: looping, now: now)
                    outcome.needsWake = isSettling
                } else {
                    snapToIndex(nearest)
                    if nearest != start { outcome.committed = nearest }
                }
            }
        }
        return outcome
    }

    /// Type-ahead keeps the previous prefix for 750 ms. If the combined prefix
    /// misses, retry with just the new input to support repeated initials.
    public mutating func applyTypeahead(
        _ fragment: String, now: Double, labels: [String], disabled: [Bool]
    ) -> Int? {
        guard !labels.isEmpty else { return nil }
        let printable = fragment.unicodeScalars.filter {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control
        }
        guard !printable.isEmpty else { return nil }
        let clock = now.isFinite ? now : 0
        if clock - typeaheadAt > 0.75 { typeahead.removeAll(keepingCapacity: true) }
        let hasPrefix = !typeahead.isEmpty
        let addition = String(printable).lowercased()
        typeahead += addition
        typeaheadAt = clock
        var start = (selectedIndex ?? 0) % labels.count
        if selectedIndex != nil && typeahead.utf8.count == 1 { start = (start + 1) % labels.count }
        func find(_ prefix: String) -> Int? {
            for step in labels.indices {
                let i = (start + step) % labels.count
                if disabled.indices.contains(i) && disabled[i] { continue }
                if labels[i].lowercased().utf8.starts(with: prefix.utf8) { return i }
            }
            return nil
        }
        if let match = find(typeahead) { return match }
        guard hasPrefix else { return nil }
        typeahead = addition
        return find(typeahead)
    }

    private func roundedRow(_ position: Double) -> Int? {
        guard len > 0 else { return nil }
        let raw = position.rounded()
        if looping { return (Int(exactly: wrapOffset(raw, len: len)) ?? 0) % len }
        return min(len - 1, max(0, Int(exactly: raw) ?? (raw > 0 ? len - 1 : 0)))
    }

    /// Exact critically damped spring step. Limit elapsed time after a pause
    /// to keep the next visible step bounded.
    public mutating func stepMotion(_ now: Double) -> (moving: Bool, crossed: Bool, settled: Int?) {
        guard isSettling else { return (false, false, nil) }
        let clock = now.isFinite ? now : 0
        let dt = lastPollAt.map { min(0.1, max(0, clock - $0)) } ?? Self.frameDT
        lastPollAt = clock
        let x = offset - targetOffset
        let w = 2 * Double.pi / 0.28
        let e = exp(-w * dt)
        let displacement = e * (1 + w * dt) * x + e * dt * velocity
        let nextVelocity = -e * w * w * dt * x + e * (1 - w * dt) * velocity
        if abs(displacement) < Self.positionEpsilon && abs(nextVelocity) < Self.velocityEpsilon {
            let target = pendingSettle ?? roundedRow(targetOffset)
            let crossed = track(target)
            setOffset(target.map(Double.init) ?? targetOffset)
            return (false, crossed, target)
        }
        offset = targetOffset + displacement
        velocity = nextVelocity
        return (true, track(roundedRow(offset)), nil)
    }

    @discardableResult
    public mutating func poll(_ now: Double, _ tx: inout Tx) -> Int? {
        let (moving, crossed, settled) = stepMotion(now)
        if crossed && haptics { tx.haptic(.selection) }
        if moving { Self.scheduleWake(now, &tx) }
        return settled
    }

    static func scheduleWake(_ now: Double, _ tx: inout Tx) {
        if now.isFinite { tx.wakeAt(now + frameDT) }
    }
}
#endif
