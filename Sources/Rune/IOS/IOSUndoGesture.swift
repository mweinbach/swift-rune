import Foundation

/// UIKit's motion shake and three-finger history shortcuts. These contacts
/// are claimed as a group. The first two are cancelled in the app when the
/// third arrives, and the rest of the sequence stays owned until lift.
struct IOSUndoGesture: Sendable {
    enum Event: Sendable {
        case motionEnded(subtype: Int, now: Double, undo: Bool, redo: Bool)
        case shakeResolved(IOSEditAction?)
        case touch(UInt64, TouchPhase, Vec2, Double)
        case cancelAll
    }

    enum Effect: Equatable, Sendable {
        case presentShake(undo: Bool, redo: Bool)
        case dismissShake
        case perform(IOSEditAction)
        case toggleMenu
        case claimTouches
    }

    private struct Finger: Sendable {
        let id: UInt64
        var start: Vec2
        var current: Vec2
        var travelSquared: Float = 0

        mutating func update(_ p: Vec2) {
            current = p
            let dx = p.x - start.x, dy = p.y - start.y
            travelSquared = max(travelSquared, dx * dx + dy * dy)
        }
    }

    private enum Phase: Sendable {
        case idle
        case tracking(Vec2, Double, Float, Int)
        case consumed
    }

    private var fingers: [Finger] = []
    private var phase: Phase = .idle
    private var lastShake: Double?
    private var prompt: (undo: Bool, redo: Bool)?
    private var lastTap: Double?

    var claimsTouches: Bool {
        if case .idle = phase { return false }
        return true
    }

    private var centroid: Vec2 {
        var sum = Vec2.zero
        for f in fingers {
            sum.x += f.current.x
            sum.y += f.current.y
        }
        let n = Float(max(1, fingers.count))
        return Vec2(sum.x / n, sum.y / n)
    }

    mutating func step(_ event: Event) -> Effects<Effect> {
        var out = Effects<Effect>()
        switch event {
        case let .motionEnded(subtype, now, undo, redo):
            guard subtype == 1, now.isFinite, undo || redo, prompt == nil else { break }
            if let lastShake, now - lastShake < 0.5 { break }
            lastShake = now
            prompt = (undo, redo)
            out.push(.presentShake(undo: undo, redo: redo))
        case let .shakeResolved(choice):
            guard let allowed = prompt else { break }
            prompt = nil
            if choice == .undo && allowed.undo { out.push(.perform(.undo)) }
            if choice == .redo && allowed.redo { out.push(.perform(.redo)) }
        case let .touch(id, contact, point, time):
            guard point.x.isFinite, point.y.isFinite else { break }
            let index = fingers.firstIndex { $0.id == id }
            switch contact {
            case .started:
                guard index == nil else { break }
                fingers.append(Finger(id: id, start: point, current: point))
                if fingers.count == 3 && !claimsTouches {
                    for i in fingers.indices {
                        fingers[i].start = fingers[i].current
                        fingers[i].travelSquared = 0
                    }
                    phase = .tracking(centroid, time, 0, 3)
                    out.push(.claimTouches)
                } else if fingers.count > 3 {
                    phase = .consumed
                }
            case .moved:
                guard let index else { break }
                fingers[index].update(point)
                guard case let .tracking(start, began, travel, remaining) = phase else { break }
                phase = .tracking(start, began, max(travel, fingers[index].travelSquared), remaining)
                if remaining == 3 && fingers.count == 3 {
                    let p = centroid
                    let dx = p.x - start.x, dy = p.y - start.y
                    if abs(dx) >= 44 && abs(dx) > abs(dy) * 1.5 {
                        phase = .consumed
                        lastTap = nil
                        out.push(.perform(dx < 0 ? .undo : .redo))
                    }
                }
            case .ended:
                guard let index else { break }
                var finger = fingers.remove(at: index)
                finger.update(point)
                switch phase {
                case let .tracking(start, began, travel, remaining):
                    let maximum = max(travel, finger.travelSquared)
                    guard remaining <= 1 else {
                        phase = .tracking(start, began, maximum, remaining - 1)
                        break
                    }
                    phase = fingers.isEmpty ? .idle : .consumed
                    guard fingers.isEmpty, (0...0.35).contains(time - began), maximum <= 20 * 20 else { break }
                    if let previous = lastTap, (0...0.4).contains(time - previous) {
                        lastTap = nil
                        out.push(.perform(.undo))
                    } else {
                        lastTap = time
                        out.push(.toggleMenu)
                    }
                case .consumed:
                    if fingers.isEmpty { phase = .idle }
                case .idle: break
                }
            case .cancelled:
                if let index { fingers.remove(at: index) }
                if fingers.isEmpty { phase = .idle }
                else if claimsTouches { phase = .consumed }
            }
        case .cancelAll:
            fingers.removeAll(keepingCapacity: true)
            phase = .idle
            lastTap = nil
            if prompt != nil {
                prompt = nil
                out.push(.dismissShake)
            }
        }
        return out
    }
}
