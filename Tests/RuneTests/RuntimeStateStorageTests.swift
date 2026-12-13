import Testing
import RuneMotion
@testable import Rune

/// Swift stores runtime state behind a concrete generic type. Probe the same
/// transitions as Rust's shared-prefix checks without casting a class layout.
@Suite("Runtime state across window promotion")
struct RuntimeStateStorageTests {
    private struct Empty {}
    private final class Lifetime {
        var value = 0
    }

    private func check<State>(
        _ initial: State, update: (inout State) -> Void, validate: (State) -> Bool
    ) {
        let shared = SharedState<State>()
        let own = Runtime(state: initial, viewport: Vec2(640, 480)) { _, _ in
            col().sizeFull().child(el().key("control").size(20, 10))
        }
        let peer = Runtime(state: initial, viewport: Vec2(240, 180)) { _, _ in el() }
        own.linkSharedState(shared, waker: Waker())
        peer.linkSharedState(shared, waker: Waker())
        own.update(at: 1.5) { model, _ in update(&model) }
        _ = own.frame(at: 1.5)
        _ = peer.syncSharedStateRevision()
        #expect(validate(own.state))
        #expect(validate(peer.state))
        #expect(own.viewport == Vec2(640, 480))
        #expect(own.currentTime == 1.5)
        #expect(own.element(byKey: "control")?.target[2] == 20)
        #expect(peer.viewport == Vec2(240, 180))
    }

    @Test func emptyScalarAndAlignedModels() {
        check((), update: { _ in }, validate: { _ in true })
        check(Empty(), update: { _ in }, validate: { _ in true })
        check(UInt8(1), update: { $0 = 7 }, validate: { $0 == 7 })
        check(UInt128(1), update: { $0 = UInt128.max - 8 }, validate: { $0 == UInt128.max - 8 })
        check(SIMD8<Double>(repeating: 3), update: { $0[7] = 42 },
              validate: { $0[7] == 42 && $0[5] == 3 })
    }

    @Test func modelReferencesAreReleasedByTheLastPeer() {
        weak var weakReference: Lifetime?
        do {
            let reference = Lifetime()
            weakReference = reference
            check(reference, update: { $0.value = 42 }, validate: { $0.value == 42 })
        }
        #expect(weakReference == nil)
    }
}
