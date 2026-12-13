import Foundation
import Rune
import RuneKit
import Testing

private func decorateSlot(_ element: FxElement) -> FxElement {
    element.effect(301).effectBleed(8).effectData([0.5, 1.5, 2.5, 3.5]).effectFallback(.white)
}

private struct ShadeBorder: FxModifier {
    func apply<State>(_ element: El<State>) -> El<State> {
        element.effectFallbackBorder(2, .black)
    }
}

@MainActor
@Suite("GPU effect decorators", .serialized)
struct FxDecoratorTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private func slot<State>(_ mark: UInt32, _ runtime: Runtime<State>, _ time: Double) -> EffectSlot? {
        let frame = runtime.renderFrame(at: time)
        return runtime.effectSlot(mark: mark, in: frame)
    }

    @Test func composedSlotsMatchDirectRenderingAndKeepHandlers() throws {
        let function: FxFn = decorateSlot
        let fx = Fx.identity().then(.fromFn(function))
            .then(Fx { $0.effectBackdrop().effectAppliesOpacity().applying(ShadeBorder()) })
            .then(.identity())
        #expect(!fx.isIdentity)
        #expect(Fx().isIdentity)
        let actual = Runtime(state: 0, viewport: Vec2(200, 100)) { _, _ -> El<Int> in
            let element: El<Int> = el().key("target").size(80, 40)
                .onPress { count, _ in count += 1 }.child(text("decorated").key("child"))
            return col().child(fx.apply(element))
        }
        let expected = Runtime(state: (), viewport: Vec2(200, 100)) { _, _ -> El<Void> in
            col().child(el().key("target").size(80, 40)
                .effect(301).effectBleed(8).effectData([0.5, 1.5, 2.5, 3.5])
                .effectFallback(.white).effectBackdrop().effectAppliesOpacity().effectFallbackBorder(2, .black)
                .child(text("decorated").key("child")))
        }
        let actualSlot = try #require(slot(301, actual, 0))
        let expectedSlot = try #require(slot(301, expected, 0))
        #expect(actualSlot == expectedSlot)
        #expect(actualSlot.data == [0.5, 1.5, 2.5, 3.5])
        #expect(actual.elements().contains { $0.key == "child" })
        actual.pointerDown(at: Vec2(70, 36), at: 0.01)
        actual.pointerUp(at: Vec2(70, 36), at: 0.02)
        #expect(actual.state == 1)
        let marked = Runtime(state: "", viewport: Vec2(130, 90)) { _, _ -> El<String> in
            col().child(Fx.slot(302).apply(el().size(40, 40)))
        }
        #expect(slot(302, marked, 0)?.mark == 302)
    }

    @Test func namedEffectsWakeClientsAndResolveAgainstCurrentRegistry() throws {
        let name = "rune-kit-test/runtime-glow"
        defer { Fx.uninstall(name) }
        let fx = Fx.named(name)
        let client = FxClient()
        let count = Counter()
        let waker = Waker {
            _ = Fx.isInstalled(name)
            count.increment()
        }
        client.setWaker(waker)
        #expect(!client.changed())
        let before = Fx.generation()
        #expect(!Fx.uninstall(name))
        #expect(Fx.generation() == before)
        let runtime = Runtime(state: (), viewport: Vec2(160, 80)) { _, _ -> El<Void> in
            col().child(fx.apply(el().key("content").size(80, 40)))
        }
        #expect(slot(301, runtime, 0) == nil)
        Fx.installFn(name, decorateSlot)
        #expect(Fx.isInstalled(name))
        #expect(client.changed())
        #expect(!client.changed())
        #expect(Fx.generation() > before)
        #expect(count.value == 1)
        runtime.update(at: 0.1) { _, _ in }
        #expect(slot(301, runtime, 0.1)?.data == [0.5, 1.5, 2.5, 3.5])
        let other = Runtime(state: true, viewport: Vec2(160, 80)) { _, _ -> El<Bool> in
            col().child(Fx.apply(name, el().size(50, 20)))
        }
        #expect(slot(301, other, 0) != nil)
        Fx.install(name) { node in
            // Looking up another effect from a decorator must not deadlock.
            Fx.named(name + ".missing").apply(node).effect(302)
        }
        runtime.update(at: 0.2) { _, _ in }
        #expect(slot(302, runtime, 0.2) != nil)
        #expect(Fx.uninstall(name))
        #expect(!Fx.isInstalled(name))
        #expect(client.changed())
        #expect(!client.changed())
        #expect(count.value == 3)
        runtime.update(at: 0.3) { _, _ in }
        #expect(slot(302, runtime, 0.3) == nil)
    }

    @Test func registeredNamesUseExactBytesAndWeakSubscriptions() {
        let composed = "effect/é"
        let decomposed = "effect/e\u{301}"
        defer { Fx.uninstall(composed) }
        var listener: FxClient? = FxClient()
        let weakListener = { [weak listener] in listener }
        let count = Counter()
        listener?.setWaker(Waker { count.increment() })
        listener = nil
        #expect(weakListener() == nil)
        Fx.install(composed) { $0.effect(305) }
        #expect(Fx.isInstalled(composed))
        #expect(!Fx.isInstalled(decomposed))
        #expect(count.value == 0)
    }
}
