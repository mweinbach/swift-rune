import Foundation
import RuneMotion

/// Middle-button autoscroll as on Chromium's Windows and Linux hosts.
internal struct MiddleAutoscroll {
    struct Active {
        let horizontal: String?
        let vertical: String?
        let origin: Vec2
        var at: Vec2
        var last: Double
        var held = true
        var away = false
        var armed = false

        var velocity: Vec2 {
            func speed(_ distance: Float) -> Float {
                guard abs(distance) > 15 else { return 0 }
                let magnitude = 0.04 * powf(abs(distance), 2.2)
                return distance < 0 ? -magnitude : magnitude
            }
            return Vec2(horizontal == nil ? 0 : speed(at.x - origin.x),
                        vertical == nil ? 0 : speed(at.y - origin.y))
        }
    }

    #if os(Linux) || os(Windows)
    private(set) var enabled = true
    #else
    private(set) var enabled = false
    #endif

    mutating func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if !enabled { cancel() }
    }

    private(set) var active: Active?
    private var swallowed: PointerButton?
    var wantsFrame: Bool { active?.armed == true }

    mutating func start(horizontal: String?, vertical: String?, origin: Vec2, now: Double) {
        guard active == nil, swallowed == nil, horizontal != nil || vertical != nil else { return }
        active = Active(horizontal: horizontal, vertical: vertical, origin: origin, at: origin, last: now)
    }

    @discardableResult
    mutating func move(to point: Vec2, at now: Double) -> Bool {
        guard var current = active else { return false }
        current.at = point
        let moving = current.velocity != .zero
        let arm = moving && !current.armed
        if arm { current.last = now }
        current.armed = moving
        current.away = current.away || moving
        active = current
        return arm
    }

    mutating func step(at now: Double) -> (Active, SIMD2<Double>)? {
        guard var current = active, current.armed else { return nil }
        let dt = min(0.05, max(0, now - current.last))
        current.last = now
        active = current
        let velocity = current.velocity
        return (current, SIMD2(Double(velocity.x) * dt, Double(velocity.y) * dt))
    }

    /// A stopped gesture can wake after layout adds content in its direction.
    /// Reset the time origin so a long wait at the edge does not become a jump.
    mutating func room(at now: Double) -> Bool {
        guard var current = active, !current.armed, current.velocity != .zero else { return false }
        current.armed = true
        current.last = now
        active = current
        return true
    }

    mutating func stuck() { active?.armed = false }

    mutating func press(_ button: PointerButton) -> Bool {
        guard active != nil else { return false }
        active = nil
        swallowed = button
        return true
    }

    func willTakeRelease(_ button: PointerButton) -> Bool {
        swallowed == button || (button == .middle && active?.held == true)
    }

    mutating func release(_ button: PointerButton) -> Bool {
        guard willTakeRelease(button) else { return false }
        if swallowed == button { swallowed = nil }
        else if active?.away == true { active = nil }
        else { active?.held = false }
        return true
    }

    mutating func key() -> Bool {
        guard active != nil else { return false }
        cancel()
        return true
    }

    mutating func cancel() { active = nil; swallowed = nil }

    private static let panCursors: [String: Cursor] = {
        let names = ["middle", "middle_horizontal", "middle_vertical", "north", "north_east",
                     "north_west", "south", "south_east", "south_west", "east", "west"]
        var cursors: [String: Cursor] = [:]
        for name in names {
            if let url = Bundle.runeModule.url(forResource: "pan_" + name, withExtension: "png", subdirectory: "Cursors"),
               let bytes = try? Data(contentsOf: url) {
                cursors[name] = .image(CursorImage(png: bytes, hot: SIMD2(16, 16), crisp: true))
            }
        }
        return cursors
    }()

    var cursor: Cursor? {
        guard let current = active else { return nil }
        let v = current.velocity
        let ns = v.y < 0 ? "north" : (v.y > 0 ? "south" : "")
        let ew = v.x < 0 ? "west" : (v.x > 0 ? "east" : "")
        let name: String
        if !ns.isEmpty { name = ew.isEmpty ? ns : ns + "_" + ew }
        else if !ew.isEmpty { name = ew }
        else if current.horizontal == nil { name = "middle_vertical" }
        else if current.vertical == nil { name = "middle_horizontal" }
        else { name = "middle" }
        return Self.panCursors[name]
    }
}

extension Runtime {
    internal var autoscrollEnabled: Bool { slice2State.autoscroll.enabled }
    internal var autoscrollActive: Bool { slice2State.autoscroll.active != nil }
    internal var autoscrollHeld: Bool { slice2State.autoscroll.active?.held == true }

    /// Web hosts choose the behavior from the browser's platform, independently
    /// of the platform that compiled the WASI module.
    internal func setAutoscrollEnabled(_ enabled: Bool) {
        slice2State.autoscroll.setEnabled(enabled)
    }

    internal func startMiddleAutoscroll(at point: Vec2, now: Double) {
        let start = WheelStart.at(rawGestureStartIndex(at: point))
        let x = scrollContainerAt(at: point, axis: .horizontal, start: start)
        let y = scrollContainerAt(at: point, axis: .vertical, start: start)
        slice2State.autoscroll.start(horizontal: x, vertical: y, origin: point, now: now)
    }

    private func autoscrollViewport(_ path: String?, horizontal: Bool) -> Int? {
        guard let path, scrollMaxExtents[path] != nil, let index = nodeByPath[path],
              flatNodes[index].el.layout.scrollAxes.contains(horizontal ? .horizontal : .vertical),
              !subtreeExiting(index) else { return nil }
        return index
    }

    internal func laidMiddleAutoscroll(at now: Double) {
        guard let views = slice2State.autoscroll.active, !views.armed else { return }
        let x = autoscrollViewport(views.horizontal, horizontal: true)
        let y = autoscrollViewport(views.vertical, horizontal: false)
        guard x != nil || y != nil else { slice2State.autoscroll.cancel(); return }
        let v = views.velocity
        guard v != .zero else { return }
        func room(_ index: Int?, on axis: Int) -> Bool {
            let velocity = axis == 0 ? v.x : v.y
            guard let index, velocity != 0 else { return false }
            let node = flatNodes[index]
            let offset = preciseScrollOffset(path: node.path)[axis]
            let maximum = preciseScrollMax(path: node.path)[axis]
            let delta = axis == 0 && node.flow == .rtl ? -velocity : velocity
            return maximum > 0 && (delta < 0 ? offset > 0 : offset < maximum)
        }
        if (room(x, on: 0) || room(y, on: 1)), slice2State.autoscroll.room(at: now) {
            wakeAt(now)
        }
    }

    internal func fireMiddleAutoscroll(at now: Double) {
        guard let (views, delta) = slice2State.autoscroll.step(at: now) else { return }
        let x = autoscrollViewport(views.horizontal, horizontal: true)
        let y = autoscrollViewport(views.vertical, horizontal: false)
        guard x != nil || y != nil else { slice2State.autoscroll.cancel(); return }
        guard delta != .zero else { wakeAt(now); return }
        var moved = false
        // Use the same exact offsets as virtual windows and external scroll
        // requests. A fractional delta may move the local view without changing
        // the whole document's Float projection.
        if let idx = x, let path = views.horizontal, delta.x != 0 {
            let before = preciseScrollOffset(path: path)
            let distance = flatNodes[idx].flow == .rtl ? -delta.x : delta.x
            let offset = min(preciseScrollMax(path: path).x, max(0, before.x + distance))
            slice2State.scrollHorizontalVelocities.removeValue(forKey: path)
            if offset != before.x {
                moved = true
                let next = SIMD2(offset, before.y)
                scrollCommands.store(next, path: path)
                applyManualScroll(path: path, to: Vec2(Float(next.x), Float(next.y)), at: now)
                holdScrollSnap(path: path, horizontal: true)
            }
        }
        if let idx = y, let path = views.vertical, delta.y != 0 {
            let before = preciseScrollOffset(path: path)
            let limit = preciseScrollMax(path: path).y
            let offset = min(limit, max(0, before.y + delta.y))
            if offset != before.y {
                moved = true
                let y = setPreciseScrollY(offset, path: path)
                applyManualScroll(path: path, to: Vec2(Float(before.x), y), at: now)
                holdScrollSnap(path: path, horizontal: false)
            }
            let pinned = flatNodes[idx].el.layout.stickBottom && delta.y >= 0 && offset >= limit - 0.5
            updateScrollMode(forPath: path, event: pinned ? .pin : .rest)
            if pinned { wasPinnedToBottom.insert(path) } else { wasPinnedToBottom.remove(path) }
        }
        if moved { wakeAt(now) } else { slice2State.autoscroll.stuck() }
    }
}
