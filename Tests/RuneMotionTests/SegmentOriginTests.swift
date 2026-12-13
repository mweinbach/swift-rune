import Foundation
import Testing
@testable import RuneMotion

@Suite("Segment origins and lane conversion work")
struct SegmentOriginTests {
    @Test func originIsTheCurrentSegmentStartRatherThanTheFinalDestination() {
        let id = NodeId(72), property = Prop<Vec2>.custom(153, .spatial, name: "vector")
        var store = AnimationStore()
        #expect(store.origin(id, property) == nil)
        store.set(id, property, Vec2(20, 40))
        #expect(store.origin(id, property) == Vec2(20, 40))
        let animation = Anim<Vec2>(curve: .linear(1))
        store.animate(id, property, to: Vec2(40, 80), anim: animation)
        store.tickAt(0.5)
        #expect(store.origin(id, property) == Vec2(20, 40))
        #expect(store.sample(id, property) == Vec2(30, 60))
        store.animate(id, property, to: Vec2(100, 120), anim: animation.delay(1))
        #expect(store.target(id, property) == Vec2(100, 120))
        #expect(store.origin(id, property) == Vec2(20, 40))
        store.tickAt(1.75)
        #expect(store.origin(id, property) == Vec2(40, 80))
        store.remove(id, property)
        #expect(store.origin(id, property) == nil)
    }

    @Test func staggerUsesEndpointDistanceWithoutIntegerRoundTrip() {
        let end = Int.max - 1
        let stagger = Stagger(step: 1, maxDelay: 10, from: .index(end))
        #expect(stagger.delay(index: end, count: Int.max) == 0)
        #expect(stagger.delay(index: 0, count: Int.max) == 10)
        #expect(Stagger(step: 1, maxDelay: 8, from: .index(1)).delay(index: 0, count: 6) == 1)
    }

    @Test func eachCubicNeighborIsConvertedOnceRegardlessOfLaneCount() {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var calls = 0
            func increment() { lock.withLock { calls += 1 } }
        }
        struct Counted: Animatable {
            let x: Float
            let counter: Counter
            static var laneCount: Int { 4 }
            static var zeroValue: Self { Self(x: 0, counter: Counter()) }
            static func == (lhs: Self, rhs: Self) -> Bool { lhs.x == rhs.x }
            func toLanes() -> MotionLanes {
                counter.increment()
                return MotionLanes(x, 2 * x, 3 * x, 4 * x)
            }
            static func fromLanes(_ lanes: MotionLanes) -> Self { Self(x: lanes[0], counter: Counter()) }
        }

        let counter = Counter()
        let a = Counted(x: 1, counter: counter), b = Counted(x: 2, counter: counter)
        let prop = Prop<Counted>.custom(154, .spatial, name: "counted")
        var store = AnimationStore()
        let frames = Keyframes<Counted>().cubic(a, duration: 0.2).cubic(b, duration: 0.2).repeat(2)
        store.playKeyframes(NodeId(91), prop, frames)
        // One initial conversion and two conversions per cubic, including
        // the wraparound tangent from the last frame back to the first.
        #expect(counter.calls == 9)
        #expect(b.scaled(by: 3).x == 6)
        #expect(counter.calls == 10)
    }
}
