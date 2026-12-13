import Rune

/// Pointer history for controlled menus. A diagonal route to the open child
/// crosses sibling rows before reaching it. Delay switching those siblings
/// while the pointer is making progress toward the near edge of the child.
internal final class MenuAimStore {
    private struct Entry {
        var point: Vec2?
        var child: String?
        var started: Double?
        var until: Double?

        mutating func clearGrace() {
            started = nil
            until = nil
        }
    }

    enum Intent { case toward, neutral, away }

    private static let capacity = 64
    private var frames: [String: SIMD4<Float>] = [:]
    private var history: [String: Entry] = [:]

    static func current() -> MenuAimStore {
        runtimeSlot(MenuAimStore.init).withValue { $0 }
    }

    private static func valid(_ rect: SIMD4<Float>) -> Bool {
        rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.z > 0 && rect.w.isFinite && rect.w > 0
    }

    static func intent(from previous: Vec2, to point: Vec2, child: SIMD4<Float>, opensRight: Bool) -> Intent {
        guard valid(child), previous.x.isFinite, previous.y.isFinite, point.x.isFinite, point.y.isFinite else {
            return .away
        }
        let x1 = child.x + child.z, y1 = child.y + child.w
        if point.x >= child.x, point.x <= x1, point.y >= child.y, point.y <= y1 { return .toward }

        // The menu may be flipped at a window edge, independently of RTL.
        let edge = opensRight ? child.x : x1
        let direction: Float = opensRight ? 1 : -1
        let advance = (point.x - previous.x) * direction
        guard (previous.x - edge) * direction <= 2, advance >= 0 else { return .away }
        let apex = Vec2(opensRight ? min(previous.x - 4, edge - 1) : max(previous.x + 4, edge + 1), previous.y)
        let upper = Vec2(edge, child.y - 8)
        let lower = Vec2(edge, y1 + 8)
        func cross(_ a: Vec2, _ b: Vec2) -> Float {
            (a.x - point.x) * (b.y - point.y) - (a.y - point.y) * (b.x - point.x)
        }
        let a = cross(apex, upper), b = cross(upper, lower), c = cross(lower, apex)
        guard !(min(a, b, c) < 0 && max(a, b, c) > 0) else { return .away }
        return advance > 0 ? .toward : .neutral
    }

    func layout(_ key: String, _ rect: [Float]) {
        guard rect.count >= 4 else { return }
        let bounds = SIMD4(rect[0], rect[1], rect[2], rect[3])
        guard Self.valid(bounds) else { return }
        if frames.count >= Self.capacity && frames[key] == nil { frames.removeAll(keepingCapacity: true) }
        frames[key] = bounds
    }

    private func entry(_ key: String) -> Entry {
        if let cached = history[key] { return cached }
        if history.count >= Self.capacity { history.removeAll(keepingCapacity: true) }
        return Entry()
    }

    func sync(_ key: String, child: String?) {
        var item = entry(key)
        if item.child != child {
            item.child = child
            item.clearGrace()
        }
        history[key] = item
    }

    func move(_ key: String, parent: String?, point: Vec2, at time: Double) {
        guard point.x.isFinite, point.y.isFinite, time.isFinite else { return }
        if let parent {
            var item = entry(parent)
            item.point = point
            item.clearGrace()
            history[parent] = item
        }
        var item = entry(key)
        defer { history[key] = item }
        let last = item.point
        item.point = point
        guard let last, let childKey = item.child, let child = frames[childKey] else {
            item.clearGrace()
            return
        }
        guard point != last else { return }
        let origin = frames[key].map { $0.x + $0.z * 0.5 } ?? last.x
        let right = child.x + child.z * 0.5 >= origin
        switch Self.intent(from: last, to: point, child: child, opensRight: right) {
        case .toward:
            let started = item.started ?? time
            item.started = started
            let deadline = min(started + 1, time + 0.1)
            item.until = deadline > time ? deadline : nil
        case .neutral:
            break
        case .away:
            // Jitter can withdraw the resting delay but cannot reset the
            // one-second cap. Entering or replacing the child resets both.
            item.until = nil
        }
    }

    func remaining(_ key: String, for child: String, at time: Double) -> Double? {
        guard time.isFinite, let current = history[key], current.child == child,
              let until = current.until else { return nil }
        let remaining = until - time
        guard remaining > 0.0001 else {
            history[key]?.until = nil
            return nil
        }
        return max(remaining, 0.01)
    }
}
