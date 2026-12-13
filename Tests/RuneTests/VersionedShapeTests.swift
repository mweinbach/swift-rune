import Foundation
import Testing
@testable import Rune

@Suite("Versioned canvas snapshots and quiet paints")
struct VersionedShapeTests {
    private let size = Vec2(60, 20)

    @Test func geometryKeyHoldPeekAndExplicitMarking() {
        let revision = ShapeRevision(3)
        var calls = 0
        let builder = ShapeBuilder(revision: revision.get) { size, scale, spare in
            calls += 1
            #expect(spare.isEmpty)
            return spare.rect([0, 0, Float(revision.get()), size.y * scale], color: .white)
        }
        #expect(builder.isVersioned && !builder.isActive && builder.isDirty)
        builder.beginPaintFrame(.live)
        let first = builder.resolve(size: size, scale: 1, mode: .live)
        #expect(first == builder.resolve(size: size, scale: 1, mode: .live))
        #expect(calls == 1 && builder.isDirty && builder.frameRev == 3)
        builder.markLivePaintedInFrame(.live)
        #expect(!builder.isDirty && builder.frameRev == nil)
        revision.bump()
        let peek = builder(size, 1)
        #expect(peek != first && builder.isDirty && calls == 2)
        builder.beginPaintFrame(.hold)
        let held = builder.resolve(size: size, scale: 1, mode: .hold)
        #expect(held == first && calls == 2 && builder.resolvedRev == nil)
        builder.markLivePaintedInFrame(.hold)
        #expect(builder.isDirty)
        builder.beginPaintFrame(.live)
        #expect(builder.resolve(size: size, scale: 1, mode: .live) == peek)
        builder.markLivePainted()
        #expect(!builder.isDirty && calls == 3)
        _ = builder.resolve(size: size, scale: 2, mode: .live)
        _ = builder.resolve(size: Vec2(20, 20), scale: 2, mode: .live)
        #expect(calls == 5)
        revision.bump()
        builder.beginPaintFrame(.live)
        revision.bump()
        #expect(builder.effectiveRev(.live) == 5 && builder.effectiveRev(.peek) == 6)
        builder.markLivePaintedInFrame(.live)
        #expect(builder.isDirty && builder.lastPaintedRev == 5)
    }

    @Test func cacheIsNotBorrowedAcrossReentrantUserCode() {
        let revision = ShapeRevision()
        var nested = false
        var builder: ShapeBuilder!
        builder = ShapeBuilder(revision: revision.get) { size, scale, buffer in
            if !nested {
                nested = true
                _ = builder.resolve(size: size, scale: scale, mode: .peek)
                nested = false
            }
            return buffer.rect([0, 0, size.x, size.y], color: .white)
        }
        #expect(!builder(size, 2).isEmpty)
        revision.bump()
        #expect(!builder(size, 2).isEmpty)
        builder = nil
    }

    @Test func quietTimerDoesNotConsumeAPassiveRevision() throws {
        let revision = ShapeRevision()
        var calls = 0
        let chart = El<Float>().key("chart").size(100, 20).shapeWithRev(revision) { size, _, buffer in
            calls += 1
            return buffer.rect([0, 0, 12 + Float(revision.get()) * 8, size.y], color: .white)
        }
        let runtime = Runtime(state: Float(30), viewport: Vec2(200, 80), pixelScale: 1) { width, _ in
            col().sizeFull().child(el().size(width, 12).bg(.black)).child(chart)
        }
        let initial = runtime.renderFrame(at: 0)
        #expect(initial.instances.contains { $0.rect.z == 12 })
        revision.bump()
        #expect(!runtime.livePending && runtime.hasDirtyPassiveShape())
        let held = runtime.withPassiveShapeMode(.hold) { runtime.renderFrame(at: 0.01) }
        #expect(held.instances == initial.instances)
        #expect(runtime.hasDirtyVersionedShape() && calls == 1)
        runtime.update(at: 0.02) { width, tx in tx.instant(); width = 48 }
        let sibling = runtime.withPassiveShapeMode(.hold) { runtime.renderFrame(at: 0.02) }
        #expect(sibling.instances.contains { $0.rect.z == 48 })
        #expect(sibling.instances.contains { $0.rect.z == 12 })
        #expect(runtime.hasDirtyPassiveShape() && calls == 1)
        let count = runtime.paintCount
        #expect(runtime.repaintDirtyVersionedShapes())
        #expect(runtime.lastRepaintSpliced && runtime.paintCount == count)
        let live = try #require(runtime.versionedShapeFrame)
        #expect(live.instances.contains { $0.rect.z == 20 })
        #expect(!runtime.hasDirtyVersionedShape() && calls == 2)
        #expect(!runtime.repaintDirtyVersionedShapes())
    }

    @Test func receiptLivesInTheWindowAndHoldDoesNotInventOne() throws {
        let revision = ShapeRevision()
        let chart = El<Void>().key("shared").size(36, 20).shapeWithRev(revision) { _, _, buffer in
            buffer.rect([0, 0, Float(revision.get() + 1), 20], color: .white)
        }
        let make = { Runtime(state: (), viewport: Vec2(80, 40), pixelScale: 1) { _, _ in chart } }
        let one = make(), two = make()
        _ = one.renderFrame(at: 0)
        #expect(!one.hasDirtyPassiveShape())
        _ = two.withPassiveShapeMode(.hold) { two.renderFrame(at: 0) }
        #expect(two.hasDirtyPassiveShape())
        #expect(two.repaintDirtyVersionedShapes() && !two.hasDirtyPassiveShape())
        revision.bump()
        _ = one.renderFrame(at: 0.01)
        #expect(!one.hasDirtyPassiveShape() && two.hasDirtyPassiveShape())
        let index = try #require(two.layoutObservers.versionedShapes.first)
        #expect(two.shapePaintedRev(two.flatNodes[index].nodeId) == 0)
        #expect(two.repaintDirtyVersionedShapes())
        #expect(two.versionedShapeFrame?.instances == one.versionedShapeFrame?.instances)
    }

    @Test func remountCarryAndRemoval() throws {
        let revision = ShapeRevision()
        let runtime = Runtime(state: 0, viewport: Vec2(120, 40), pixelScale: 1) { phase, _ in
            if phase == 2 { return el().sizeFull() }
            return el().key("chart").size(100, 20).shapeWithRev(revision) { _, _, spare in
                spare.rect([0, 0, 12 + Float(revision.get()), 20], color: .black)
            }
        }
        _ = runtime.renderFrame(at: 0)
        #expect(!runtime.hasDirtyVersionedShape())
        revision.bump()
        runtime.update(at: 0.1) { phase, tx in phase = 1; tx.instant() }
        _ = runtime.withPassiveShapeMode(.hold) { runtime.renderFrame(at: 0.1) }
        let index = try #require(runtime.layoutObservers.versionedShapes.first)
        let builder = try #require(runtime.flatNodes[index].el._cold?.shapeBuilder)
        #expect(builder.effectiveRev(.hold) == 0)
        #expect(runtime.hasDirtyVersionedShape())
        runtime.update(at: 0.2) { phase, tx in phase = 2; tx.instant() }
        _ = runtime.renderFrame(at: 0.2)
        #expect(runtime.layoutObservers.versionedShapes.isEmpty)
        #expect(runtime.versionedShapeState == nil && !runtime.hasDirtyVersionedShape())
    }

    @Test func modeRestoresAcrossNestedThrow() {
        enum Failure: Error { case interrupted }
        let rt = Runtime(state: (), viewport: size) { _, _ in el() }
        #expect(throws: Failure.self) {
            try rt.withPassiveShapeMode(.hold) {
                rt.withPassiveShapeMode(.peek) { #expect(rt.passiveShapeMode == .peek) }
                #expect(rt.passiveShapeMode == .hold)
                throw Failure.interrupted
            }
        }
        #expect(rt.passiveShapeMode == .live)
    }

    @Test func sameLiveSourceAndAtomicSnapshot() {
        let live = LiveShape(Shape().rect([0, 0, 5, 1], color: .black))
        let a = ShapeBuilder(live), b = ShapeBuilder(live)
        #expect(ShapeBuilder.sameForReuse(a, b))
        #expect(!ShapeBuilder.sameForReuse(a, ShapeBuilder(LiveShape(live.get()))))
        a.beginPaintFrame(.live)
        let snapshot = a.resolve(size: size, scale: 1, mode: .live)
        live.set(Shape().rect([0, 0, 6, 1], color: .white))
        #expect(snapshot == a.resolve(size: .zero, scale: 3, mode: .live))
        a.markLivePaintedInFrame(.live)
        #expect(a.isDirty)
        a.beginPaintFrame(.hold)
        #expect(snapshot != a.resolve(size: size, scale: 1, mode: .hold))
        a.markLivePaintedInFrame(.hold)
        #expect(!a.isDirty)
    }
}
