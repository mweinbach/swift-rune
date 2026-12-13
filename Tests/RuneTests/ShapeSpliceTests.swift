import Foundation
import Testing
@testable import Rune

@Suite("Atomic live canvas splices", .serialized)
struct ShapeSpliceTests {
    private static func bars(_ phase: UInt64, count: Int = 3, color: Color = .black,
                             spare: Shape = Shape()) -> Shape {
        var shape = spare
        for index in 0..<count {
            let h = Float((UInt64(index * 3) &+ phase) % 14) + 4
            shape = shape.rect([4 + Float(index * 14), 20 - h, 10, h], color: color)
        }
        return shape
    }

    private static func compare(_ actual: RenderFrame, _ expected: RenderFrame,
                                sourceLocation: SourceLocation = #_sourceLocation) {
        let equal = actual.instances.withUnsafeBytes { a in
            expected.instances.withUnsafeBytes { b in a.elementsEqual(b) }
        }
        #expect(equal, "spliced instances differ from a full paint", sourceLocation: sourceLocation)
        #expect(actual.marks == expected.marks, sourceLocation: sourceLocation)
        #expect(actual.surfaces.count == expected.surfaces.count, sourceLocation: sourceLocation)
        #expect(actual.filters == expected.filters, sourceLocation: sourceLocation)
    }

    private func make(_ live: LiveShape, _ active: LiveRev, _ passive: ShapeRevision) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(180, 120), pixelScale: 1) { _, _ in
            let chart: El<Void> = canvasWithLive(active) { _, _, spare in
                Self.bars(active.get(), count: 3, color: .white, spare: spare)
            }
            return col().key("root").size(180, 120).bg(.white).clipRounded(6)
                .child(el().key("sib-top").size(180, 16).bg(.black))
                .child(canvasLive(live).key("ls").size(180, 28).brightness(1.1))
                .child(chart.key("lr").size(180, 28))
                .child(el().key("pr").size(180, 24).shapeWithRev(passive) { _, _, spare in
                    Self.bars(passive.get(), count: 2, spare: spare)
                })
        }
    }

    @Test func fixedLengthWithBrightnessAndRoundedClipsIsByteIdentical() {
        let live = LiveShape(Self.bars(0, count: 4))
        let active = LiveRev(), passive = ShapeRevision()
        let runtime = make(live, active, passive)
        _ = runtime.renderFrame(at: 0)
        let initial = runtime.paintCount
        for phase in UInt64(1)...3 {
            #expect(live.set(Self.bars(phase, count: 4)))
            active.bump()
            let frame = runtime.renderFrame(at: Double(phase) / 60)
            #expect(runtime.activeShapeSplices == phase)
            #expect(runtime.paintCount == initial)
            #expect(runtime.paintKeepLastMisses == 2)
            #expect(runtime.paintKeepLastMisses + runtime.paintKeepLastKept == runtime.flatNodes.count)
            #expect(!runtime.hasDirtyActiveShape())
            Self.compare(frame, make(live, active, passive).renderFrame(at: 0))
        }
        live.set(Self.bars(4, count: 4))
        passive.bump()
        let held = runtime.withPassiveShapeMode(.hold) { runtime.renderFrame(at: 0.08) }
        #expect(runtime.paintCount == initial && runtime.activeShapeSplices == 4)
        #expect(!runtime.hasDirtyActiveShape() && runtime.hasDirtyPassiveShape())
        Self.compare(held, make(live, active, ShapeRevision()).renderFrame(at: 0))
        #expect(runtime.repaintDirtyVersionedShapes())
        #expect(runtime.lastRepaintSpliced)
        if let promoted = runtime.versionedShapeFrame {
            Self.compare(promoted, make(live, active, passive).renderFrame(at: 0))
        } else { Issue.record("missing promoted frame") }
        // Dirty active and passive data in a normal paint cannot be separated.
        live.set(Self.bars(5, count: 4))
        passive.bump()
        let both = runtime.renderFrame(at: 0.1)
        #expect(runtime.paintCount == initial + 1 && runtime.activeShapeSplices == 4)
        Self.compare(both, make(live, active, passive).renderFrame(at: 0))
        // Active changes that alter the command count need a full paint.
        live.set(Self.bars(6, count: 5))
        let longer = runtime.renderFrame(at: 0.12)
        #expect(runtime.paintCount == initial + 2 && runtime.activeShapeSplices == 4)
        Self.compare(longer, make(live, active, passive).renderFrame(at: 0))
    }

    @Test func backgroundBumpDuringResolveCannotBeSwallowed() {
        let revision = LiveRev()
        let live = LiveShape(Self.bars(0))
        let buildStarted = DispatchSemaphore(value: 0)
        let published = DispatchSemaphore(value: 0)
        var race = false
        let runtime = Runtime(state: (), viewport: Vec2(150, 56), pixelScale: 1) { _, _ in
            let a: El<Void> = canvasWithLive(revision) { _, _, buffer in
                let phase = revision.get()
                if race {
                    race = false
                    buildStarted.signal()
                    #expect(published.wait(timeout: .now() + 10) == .success)
                }
                return Self.bars(phase, spare: buffer)
            }
            return col().sizeFull().child(a.size(120, 24)).child(canvasLive(live).size(120, 24))
        }
        _ = runtime.renderFrame(at: 0)
        let count = runtime.paintCount
        race = true
        revision.bump()
        live.set(Self.bars(1))
        DispatchQueue.global().async {
            if buildStarted.wait(timeout: .now() + 10) == .success {
                revision.bump()
                live.set(Self.bars(2))
                published.signal()
            }
        }
        let first = runtime.renderFrame(at: 0.016)
        #expect(runtime.hasDirtyActiveShape())
        #expect(runtime.livePending && runtime.paintCount == count && runtime.activeShapeSplices == 1)
        let next = runtime.renderFrame(at: 0.032)
        #expect(!runtime.hasDirtyActiveShape())
        #expect(runtime.activeShapeSplices == 2 && runtime.paintCount == count)
        #expect(first.instances != next.instances)
        Self.compare(next, runtime.renderFrame(at: 0.048))
    }

    @Test func otherLiveValuesAndPointerInvalidateAnOtherwiseCleanCanvas() {
        let live = LiveShape(Self.bars(0))
        let pixels = Pixels.fromRGBA(width: 2, height: 2, rgba: Array(repeating: 255, count: 16))
        let alpha = Live<Float>(1), width = Live<Float>(1), message = LiveText("Hello")
        let runtime = Runtime(state: (), viewport: Vec2(160, 120), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(canvasLive(live).size(140, 24))
                .child(el().size(16, 16).pixels(pixels))
                .child(el().size(40, 16).bg(.black).liveOpacity(alpha.binding))
                .child(el().size(40, 16).bg(.white).liveWFrac(width.binding))
                .child(text(message).size(100, 20))
        }
        _ = runtime.renderFrame(at: 0)
        live.set(Self.bars(1))
        _ = runtime.renderFrame(at: 0.016)
        #expect(runtime.activeShapeSplices == 1)
        func combined(_ phase: UInt64, _ edit: () -> Void) {
            let before = runtime.paintCount
            edit()
            live.set(Self.bars(phase))
            _ = runtime.renderFrame(at: Double(phase) / 60)
            #expect(runtime.paintCount == before + 1)
            #expect(runtime.activeShapeSplices == 1)
            #expect(!runtime.hasDirtyActiveShape())
        }
        combined(2) { pixels.set(width: 2, height: 2, rgba: Array(repeating: 127, count: 16)) }
        combined(3) { _ = alpha.set(0.4) }
        combined(4) { _ = width.set(0.5) }
        combined(5) { _ = message.set("Goodbye") }
        combined(6) { runtime.pointerMove(to: Vec2(20, 20), at: 0.1) }
    }

    @Test func unsafeContextsRejectActivePatches() {
        for context in ["raise", "rotate", "opacity", "cache", "blur", "retained"] {
            let live = LiveShape(Self.bars(0))
            func make() -> Runtime<Void> {
                Runtime(state: (), viewport: Vec2(160, 60), pixelScale: 1) { _, _ in
                    let leaf: El<Void> = canvasLive(live).key("chart").size(120, 24)
                    let group: El<Void> = col().key("group").size(120, 24).child(leaf)
                    let content: El<Void>
                    switch context {
                    case "raise": content = leaf.raise()
                    case "rotate": content = leaf.rotate(0.25)
                    case "opacity": content = leaf.opacity(0.6)
                    case "cache": content = group.cache()
                    case "blur": content = group.blur(2)
                    default: content = group.retainedLayer(RetainedLayerSpec(id: 901))
                    }
                    return col().sizeFull().bg(.white).child(content)
                }
            }
            let runtime = make()
            _ = runtime.renderFrame(at: 0)
            let before = runtime.paintCount
            live.set(Self.bars(1))
            let changed = runtime.renderFrame(at: 0.016)
            #expect(runtime.activeShapeSplices == 0 && runtime.paintCount == before + 1, "\(context)")
            Self.compare(changed, make().renderFrame(at: 0))
        }
    }

    @Test func lengthChangingSiblingsAndEmptyCanvasesPreserveOrder() {
        let a = ShapeRevision(), b = ShapeRevision(), c = ShapeRevision()
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(170, 80), pixelScale: 1.5) { _, _ in
                func canvas(_ revision: ShapeRevision, _ key: String) -> El<Void> {
                    el().key(key).size(150, 24).shapeWithRev(revision) { _, _, buffer in
                        Self.bars(revision.get(), count: Int(revision.get()), spare: buffer)
                    }
                }
                return col().sizeFull().bg(.white).child(canvas(a, "a")).child(canvas(b, "b")).child(canvas(c, "c"))
            }
        }
        let runtime = make()
        _ = runtime.renderFrame(at: 0)
        for (i, j, k) in [(2, 3, 4), (1, 0, 5), (0, 5, 0), (0, 0, 0), (5, 2, 1)] {
            a.set(UInt64(i))
            b.set(UInt64(j))
            c.set(UInt64(k))
            #expect(runtime.repaintDirtyVersionedShapes())
            #expect(runtime.lastRepaintSpliced)
            if let patched = runtime.versionedShapeFrame { Self.compare(patched, make().renderFrame(at: 0)) }
            else { Issue.record("missing spliced frame") }
        }
    }
}
