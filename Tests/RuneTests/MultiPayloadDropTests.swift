import Testing
import RuneMotion
@testable import Rune

@Suite("Chained in-app payload handlers", .serialized)
struct MultiPayloadDropTests {
    private struct A: Sendable { let n: Int }
    private struct B: Sendable { let n: Int }
    private struct C: Sendable {}
    private struct Board {
        var drag = DragPayload(A(n: 1))
        var acceptB = true
        var version = 0
        var results: [String] = []
        var hover: [String] = []
        var ends: [PayloadDragOutcome] = []
    }
    private typealias Item = El<Board>

    private static func single(_ item: Item, version: Int = 0) -> Item {
        item.onPayloadDropAs(A.self) { model, value, _, _ in model.results.append("a\(value.n + version)") }
    }

    private static func multiple(_ item: Item, version: Int = 0) -> Item {
        single(item, version: version)
            .onPayloadDropAs(B.self) { model, value, _, _ in model.results.append("b\(value.n + version)") }
    }

    private func scene(_ target: @escaping (Board, Item) -> Item) -> Runtime<Board> {
        let rt = Runtime(state: Board(), viewport: Vec2(400, 240), pixelScale: 1) { state, _ in
            let source: Item = el().key("src").absolute(x: 10, y: 10).size(80, 40)
                .dragThreshold(4).onDragPayload { $0.drag }
                .onPayloadDragEnd { state, result, _ in state.ends.append(result) }
            let dest: Item = el().key("target").absolute(x: 120, y: 20).size(180, 140)
            return col().sizeFull().child(source).child(target(state, dest))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @discardableResult
    private func drop<T: Sendable>(_ value: T, on rt: Runtime<Board>) -> String? {
        let t = rt.currentTime + 0.01
        rt.update(at: t) { s, tx in s.drag = DragPayload(value); tx.instant() }
        _ = rt.frame(at: t)
        rt.pointerDown(at: Vec2(30, 30), at: t + 0.01)
        rt.pointerMove(to: Vec2(160, 80), at: t + 0.02)
        _ = rt.frame(at: t + 0.03)
        let hovered = rt.appDragHovered()
        rt.pointerUp(at: Vec2(160, 80), at: t + 0.04)
        _ = rt.frame(at: t + 0.05)
        return hovered
    }

    @Test func singleTypeStaysInlineAndCopiesPreserveIdentity() throws {
        let one = Self.single(el())
        let single = try #require(one.appDropTarget)
        let two = try #require(Self.multiple(el()).appDropTarget)
        let other = try #require(Self.multiple(el()).appDropTarget)
        let overridden = try #require(Self.single(one).appDropTarget)
        #expect(single.drops.extraHeapBytes == 0 && overridden.drops.extraHeapBytes == 0)
        #expect(two.drops.extraHeapBytes >= 2 * MemoryLayout<PayloadDropSlot.Entry>.stride)
        #expect(single.drops.matches(overridden.drops, identity: false))
        #expect(!single.drops.matches(overridden.drops, identity: true))
        #expect(!single.drops.matches(two.drops, identity: false))
        #expect(two.drops.matches(other.drops, identity: false))
        #expect(!two.drops.matches(other.drops, identity: true))
        #expect(two.drops.matches(two.drops, identity: true))
        #expect(single.acceptsForHover(Board(), DragPayload(A(n: 1))))
        #expect(!single.acceptsForDrop(Board(), DragPayload(B(n: 2))))
        #if DEBUG
        #expect(MemoDifference.first(one, Self.single(one), state: Board()) == nil)
        #expect(MemoDifference.first(one, Self.multiple(el()), state: Board())?.kind == "payload drop types")
        #endif
    }

    @MainActor @Test func incompatibleAndRejectedTypesFallThroughToParent() {
        let rt = scene { _, target in
            let child = Self.multiple(target).acceptsPayload { state, payload in
                state.acceptB || !payload.is(B.self)
            }.onPayloadHover { state, event, _ in
                if event.entered() { state.hover.append("enter") }
                if event.left() { state.hover.append("leave") }
            }
            return el().key("parent").absolute(x: 0, y: 0).size(400, 240)
                .onPayloadDrop { state, _, _, _ in state.results.append("outer") }.child(child)
        }
        #expect(drop(A(n: 3), on: rt) == "target")
        #expect(drop(B(n: 8), on: rt) == "target")
        #expect(drop(C(), on: rt) == "parent")
        rt.update(at: rt.currentTime) { state, _ in state.acceptB = false }
        #expect(drop(B(n: 9), on: rt) == "parent")
        #expect(rt.state.results == ["a3", "b8", "outer", "outer"])
        #expect(rt.state.hover == ["enter", "leave", "enter", "leave"])
    }

    @MainActor @Test func sameTypeOverridesOnlyItsOwnEntry() {
        let rt = scene { _, target in
            Self.multiple(target).onPayloadDropAs(A.self) { model, _, _, _ in model.results.append("replacement") }
        }
        drop(A(n: 4), on: rt)
        drop(B(n: 7), on: rt)
        #expect(drop(C(), on: rt) == nil)
        #expect(rt.state.results == ["replacement", "b7"])
        #expect(rt.state.ends == [.dropped, .dropped, .cancelled])
    }

    @MainActor @Test func erasedAndUntypedRegistrationPreserveExistingRestrictions() throws {
        let erased = PayloadDropHandler { (model: inout Board, _, _, _) in model.results.append("erased") }
        let rt = scene { _, target in Self.multiple(target).onPayloadDropHandler(erased) }
        drop(A(n: 1), on: rt)
        drop(B(n: 2), on: rt)
        #expect(drop(C(), on: rt) == nil)
        #expect(rt.state.results == ["erased", "erased"])
        let spec = try #require(Self.single(el()).onPayloadDropHandler(erased).appDropTarget)
        #expect(spec.drops.handler(for: ObjectIdentifier(A.self)) === erased)
        #expect(!spec.acceptsForHover(Board(), DragPayload(C())))
        let reverse = scene { _, target in Self.single(target.onPayloadDropHandler(erased)) }
        #expect(drop(B(n: 3), on: reverse) == nil)
        drop(A(n: 5), on: reverse)
        #expect(reverse.state.results == ["a5"])
        let untyped = scene { _, target in
            Self.multiple(target).onPayloadDrop { model, _, _, _ in model.results.append("both") }
        }
        drop(A(n: 4), on: untyped)
        drop(B(n: 4), on: untyped)
        #expect(drop(C(), on: untyped) == nil)
        #expect(untyped.state.results == ["both", "both"])
    }

    @MainActor @Test func hoverOnlyAndMappedStatePreserveTypeDispatch() {
        let hover = scene { _, target in
            target.onPayloadHover { state, event, _ in
                if event.entered() { state.hover.append("enter") }
                if event.left() { state.hover.append("leave") }
            }
        }
        #expect(drop(C(), on: hover) == "target")
        #expect(hover.state.hover == ["enter", "leave"])
        #expect(hover.state.ends == [.cancelled])
        var child = Board()
        let lifted = scene { _, _ in
            Self.multiple(el().key("target").absolute(x: 120, y: 20).size(180, 140))
                .mapState(get: { child }, set: { child = $0 })
        }
        drop(A(n: 9), on: lifted)
        drop(B(n: 8), on: lifted)
        #expect(child.results == ["a9", "b8"])
    }

    @MainActor @Test func memoRootRefreshesBothRegisteredTypesAndCallbackCaptures() {
        let rt = scene { model, _ in
            let fixed: Item = memo("memo-destination", UInt64(0)) { el().size(180, 140) }
            let placed = fixed.key("target").absolute(x: 120, y: 20)
            return model.version == 0 ? Self.single(placed) : Self.multiple(placed, version: model.version)
        }
        #expect(drop(B(n: 10), on: rt) == nil)
        rt.update(at: rt.currentTime) { state, _ in state.version = 2 }
        #expect(drop(B(n: 10), on: rt) == "target")
        rt.update(at: rt.currentTime) { state, _ in state.version = 3 }
        #expect(drop(A(n: 4), on: rt) == "target")
        #expect(rt.state.results == ["b12", "a7"])
    }
}
