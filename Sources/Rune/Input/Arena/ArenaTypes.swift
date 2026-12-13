import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// Distances are logical window points. All gesture clocks are in seconds.
public enum ArenaDefaults {
    public static let tapSlop: Float = 8
    public static let clickSlop: Float = 4
    public static let panSlop: Float = 8
    public static let spanSlop: Float = 16
    public static let minSpan: Float = 16
    public static let rotateSlopDeg: Float = 8
    public static let multiTapSlop: Float = 40
    public static let doubleTapInterval: Double = 0.35
    public static let longPressDelay: Double = 0.5
}

@inline(__always) internal func arenaDistance(_ a: Vec2, _ b: Vec2) -> Float {
    hypot(b.x - a.x, b.y - a.y)
}

@inline(__always) internal func arenaSlop(_ value: Float, _ fallback: Float) -> Float {
    value.isFinite && value >= 0 ? value : fallback
}

@inline(__always) internal func arenaInterval(_ value: Double, _ fallback: Double) -> Double {
    value.isFinite && value > 0 ? value : fallback
}

public struct ArenaContact: Sendable, Equatable {
    public var id: UInt64
    public var origin: Vec2
    public var pos: Vec2
    public var downTime: Double
    public var lastTime: Double

    public init(id: UInt64, origin: Vec2, pos: Vec2, downTime: Double, lastTime: Double) {
        self.id = id
        self.origin = origin
        self.pos = pos
        self.downTime = downTime
        self.lastTime = lastTime
    }
}

/// Ordered by first down. A duplicate down updates a sample without changing
/// its origin, order or press time, so the primary pair remains stable.
public struct ContactTracker: Sendable, Equatable {
    public private(set) var contacts: [ArenaContact] = []
    public var count: Int { contacts.count }
    public var isEmpty: Bool { contacts.isEmpty }

    public init() {}

    @discardableResult
    public mutating func down(_ id: UInt64, _ pos: Vec2, _ time: Double) -> Bool {
        guard pos.x.isFinite, pos.y.isFinite, time.isFinite else { return false }
        if moveTo(id, pos, time) { return false }
        contacts.append(.init(id: id, origin: pos, pos: pos, downTime: time, lastTime: time))
        return true
    }

    @discardableResult
    public mutating func moveTo(_ id: UInt64, _ pos: Vec2, _ time: Double) -> Bool {
        guard pos.x.isFinite, pos.y.isFinite, time.isFinite,
              let index = contacts.firstIndex(where: { $0.id == id }) else { return false }
        contacts[index].pos = pos
        contacts[index].lastTime = time
        return true
    }

    @discardableResult
    public mutating func up(_ id: UInt64) -> ArenaContact? {
        guard let i = contacts.firstIndex(where: { $0.id == id }) else { return nil }
        return contacts.remove(at: i)
    }

    public mutating func clear() { contacts.removeAll(keepingCapacity: true) }
    public func get(_ id: UInt64) -> ArenaContact? { contacts.first { $0.id == id } }

    public var primaryPair: (ArenaContact, ArenaContact)? {
        count >= 2 ? (contacts[0], contacts[1]) : nil
    }

    public var centroid: Vec2? {
        guard !contacts.isEmpty else { return nil }
        var x: Double = 0, y: Double = 0
        for contact in contacts {
            x += Double(contact.pos.x)
            y += Double(contact.pos.y)
        }
        let p = Vec2(Float(x / Double(count)), Float(y / Double(count)))
        return p.x.isFinite && p.y.isFinite ? p : nil
    }

    public var meanRadius: Float? {
        guard let centroid else { return nil }
        var sum: Double = 0
        for contact in contacts { sum += Double(arenaDistance(centroid, contact.pos)) }
        let radius = Float(sum / Double(count))
        return radius.isFinite ? radius : nil
    }
}

public enum ArenaPointerKind: Sendable, Hashable { case down, move, up, cancel }

public struct ArenaPointerEvent: Sendable, Equatable {
    public var contactId: UInt64
    public var kind: ArenaPointerKind
    public var pos: Vec2
    public var time: Double
    public var touch: Bool

    public init(contactId: UInt64, kind: ArenaPointerKind, pos: Vec2, time: Double, touch: Bool = true) {
        self.contactId = contactId
        self.kind = kind
        self.pos = pos
        self.time = time
        self.touch = touch
    }

    public static func down(_ id: UInt64, _ pos: Vec2, _ time: Double) -> Self {
        Self(contactId: id, kind: .down, pos: pos, time: time)
    }
    public static func moveTo(_ id: UInt64, _ pos: Vec2, _ time: Double) -> Self {
        Self(contactId: id, kind: .move, pos: pos, time: time)
    }
    public static func up(_ id: UInt64, _ pos: Vec2, _ time: Double) -> Self {
        Self(contactId: id, kind: .up, pos: pos, time: time)
    }
    public static func cancel(_ id: UInt64, _ pos: Vec2, _ time: Double) -> Self {
        Self(contactId: id, kind: .cancel, pos: pos, time: time)
    }
    public func withTouch(_ touch: Bool) -> Self {
        var copy = self
        copy.touch = touch
        return copy
    }
}

public enum ArenaEvent: Sendable, Equatable {
    case pointer(ArenaPointerEvent)
    case tick(now: Double)
    case blur(now: Double)
}

public struct ArenaMemberId: Sendable, Hashable, RawRepresentable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public func raw() -> UInt32 { rawValue }
}

public enum ArenaDecision: Sendable, Hashable { case pending, accept, reject }
public enum ArenaResolution: Sendable, Hashable { case accepted, rejected, cancelled }
public enum ArenaMemberStatus: Sendable, Hashable { case pending, accepted, rejected, cancelled }
public enum ArenaState: Sendable, Hashable { case open, closed, held, resolved }

public enum RecognizerOutput: Sendable, Equatable {
    case tap(pos: Vec2, time: Double)
    case doubleTap(pos: Vec2, time: Double)
    case longPress(pos: Vec2, time: Double)
    case pan(phase: GesturePhase, pos: Vec2, dx: Float, dy: Float, totalDx: Float,
             totalDy: Float, time: Double, cancelled: Bool)
    case pinch(phase: GesturePhase, mid: Vec2, delta: Float, contactCount: Int, time: Double, cancelled: Bool)
    case rotate(phase: GesturePhase, mid: Vec2, degrees: Float, contactCount: Int, time: Double, cancelled: Bool)
}

public struct ArenaOutput: Sendable, Equatable {
    public var member: ArenaMemberId
    public var output: RecognizerOutput
    public init(member: ArenaMemberId, output: RecognizerOutput) {
        self.member = member
        self.output = output
    }
}

/// Custom recognizers stage outputs while deciding, then receive a resolution
/// when admitted, rejected by competition, or cancelled by the input owner.
public protocol ArenaMember {
    var name: String { get }
    var priority: Int { get }
    var nextDeadline: Double? { get }
    var wantsHold: Bool { get }
    mutating func onEvent(_ event: ArenaEvent, contacts: ContactTracker,
                          out: inout [RecognizerOutput]) -> ArenaDecision
    mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput])
    mutating func reset()
}

public extension ArenaMember {
    var name: String { "member" }
    var priority: Int { 0 }
    var nextDeadline: Double? { nil }
    var wantsHold: Bool { false }
    mutating func onResolve(_ resolution: ArenaResolution, out: inout [RecognizerOutput]) {}
}
