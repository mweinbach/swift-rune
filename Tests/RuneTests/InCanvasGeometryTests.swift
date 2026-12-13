import Testing
@testable import Rune

@Suite("Canvas window chrome and geometry")
struct InCanvasGeometryTests {
    private let titled = InCanvas.FrameMetrics(titled: true, resizable: true)
    private let bounds = MotionRect.fromXYWH(100, 50, 300, 228)
    private let canvas = Vec2(800, 600)

    @Test func hitPriorityAndHalfOpenEdges() throws {
        let close = try #require(titled.closeButton(in: bounds))
        let center = Vec2(close.x + close.width * 0.5, close.y + close.height * 0.5)
        #expect(titled.hitTest(center, in: bounds) == .closeButton)
        let edges: [(Float, Float, ResizeEdge)] = [
            (101, 51, .northWest), (399, 51, .northEast), (101, 276, .southWest), (399, 276, .southEast),
            (200, 51, .north), (200, 276, .south), (101, 150, .west), (399, 150, .east)
        ]
        for (x, y, edge) in edges { #expect(titled.hitTest(Vec2(x, y), in: bounds) == .resize(edge)) }
        #expect(titled.hitTest(Vec2(200, 65), in: bounds) == .titleBar)
        #expect(titled.hitTest(Vec2(200, 120), in: bounds) == .content)
        #expect(titled.hitTest(Vec2(99, 120), in: bounds) == nil)
        #expect(titled.hitTest(Vec2(400, 120), in: bounds) == nil)
        #expect(titled.hitTest(Vec2(.nan, 120), in: bounds) == nil)
        #expect(InCanvas.FrameMetrics.borderless.closeButton(in: bounds) == nil)
        #expect(InCanvas.FrameMetrics.borderless.hitTest(Vec2(101, 51), in: bounds) == .content)
    }

    @Test func resizingPreservesTheOppositeEdgeAndKeepsChromeReachable() {
        #expect(InCanvas.clampOrigin(Vec2(-900, -50), size: bounds.size, canvas: canvas, titled: true) == Vec2(-252, 0))
        #expect(InCanvas.clampOrigin(Vec2(1200, 900), size: bounds.size, canvas: canvas, titled: true) == Vec2(752, 572))
        #expect(InCanvas.clampContentSize(Vec2(.nan, -10), minimum: Vec2(120, 80),
                                          maximum: Vec2(400, 300), aspect: nil) == Vec2(120, 80))
        #expect(InCanvas.clampContentSize(Vec2(300, 100), minimum: Vec2(100, 100),
                                          maximum: Vec2(400, 400), aspect: Vec2(2, 1)) == Vec2(300, 150))
        let constraints = InCanvas.MoveConstraints(canvas: canvas, minimum: Vec2(180, 100), titled: true)
        let start = MotionRect.fromXYWH(200, 100, 300, 228)
        let shrunk = constraints.resized(start, edge: .west, delta: Vec2(250, 0))
        #expect(shrunk.width == 180)
        #expect(shrunk.right == start.right)
        let anchored = titled.anchored(start, content: Vec2(260, 140), anchor: .bottomRight)
        #expect(anchored.right == start.right && anchored.bottom == start.bottom)
        let a = InCanvas.cascadeOrigin(bounds.size, canvas: canvas, index: 0, titled: true)
        let b = InCanvas.cascadeOrigin(bounds.size, canvas: canvas, index: 1, titled: true)
        #expect(b.x > a.x && b.y > a.y)
    }

    @Test func draggingClosingAndCancelling() {
        var state = InCanvas.Interaction.idle
        let frame = MotionRect.fromXYWH(100, 80, 320, 240)
        let constraints = InCanvas.MoveConstraints(canvas: canvas, minimum: Vec2(160, 100), maximum: Vec2(500, 400),
            titled: true, closeRect: .fromXYWH(396, 85, 18, 18))
        let down = state.step(.pointerDown(slot: 0, hit: .titleBar, position: Vec2(150, 90), frame: frame))
        #expect(down.contains(.focus(0)) && down.contains(.setCursor(.grabbing)))
        let move = state.step(.pointerMove(position: Vec2(200, -40), constraints: constraints))
        #expect(move.contains(.setFrame(0, .fromXYWH(150, 0, 320, 240))))
        _ = state.step(.pointerUp(position: Vec2(200, -40), closeRect: nil))
        #expect(state == .idle)
        let button = InCanvas.InteractionEvent.pointerDown(slot: 1, hit: .closeButton, position: Vec2(405, 92), frame: frame)
        _ = state.step(button)
        #expect(state.closePressedSlot == 1)
        _ = state.step(.pointerMove(position: Vec2(200, 92), constraints: constraints))
        #expect(state.closePressedSlot == nil)
        let outside = state.step(.pointerUp(position: Vec2(200, 92), closeRect: constraints.closeRect))
        #expect(!outside.contains(.requestClose(1)))
        _ = state.step(button)
        let inside = state.step(.pointerUp(position: Vec2(405, 92), closeRect: constraints.closeRect))
        #expect(inside.contains(.requestClose(1)))
        _ = state.step(.pointerDown(slot: 2, hit: .resize(.southEast), position: Vec2(419, 319), frame: frame))
        _ = state.step(.windowRemoved(9))
        #expect(state.slot == 2)
        _ = state.step(.windowRemoved(2))
        #expect(state == .idle)
    }

    private var style: InCanvas.ChromeStyle {
        InCanvas.ChromeStyle(outer: .fromXYWH(100, 50, 200, 128), content: .fromXYWH(100, 78, 200, 100),
            scale: 2, titled: true, shadow: true, transparent: false, focused: true, dark: true, srgbBlend: true,
            closeHovered: false, closePressed: false, clearColor: SIMD4(0.1, 0.1, 0.1, 1))
    }

    @Test func translatedClientPreservesRoundedEdgesSegmentsAndLayerEnd() {
        let rect = RenderInstance(rect: SIMD4(10, 20, 50, 40), fill: SIMD4(1, 0, 0, 1),
                                  params: SIMD4(0, KIND_RECT, 0, 1))
        var rounded = rect
        rounded.clip = SIMD4(5, 5, 40, 40)
        rounded.roundClip(4)
        var output = [RenderInstance]()
        let start = style.append([rect, rounded, .endLayer()], to: &output)
        #expect(output.contains { $0.params.y == KIND_SHADOW })
        #expect(output.filter { $0.params.y == KIND_SEGMENT }.count == 2)
        #expect(output[start].rect == SIMD4(210, 176, 50, 40))
        #expect(output[start].clip == SIMD4(200, 156, 600, 356))
        #expect(output[start + 1].clip == SIMD4(205, 161, 240, 196))
        #expect(output[start + 1].fade == rounded.fade)
        #expect(output[start + 2] == RenderInstance.endLayer())
        #expect(output.last?.radii == SIMD4(repeating: 20))
        #expect(style.shadowBounds(canvas: SIMD2(1600, 1200)) == SIMD4(156, 56, 644, 420))
    }

    @Test func compositionRebasesChildPagesAndInvalidatesStandaloneReceipts() throws {
        let glyph = RenderInstance(rect: SIMD4(0, 0, 10, 10), params: SIMD4(0, KIND_GLYPH, 0, 1))
        let image = RenderInstance(rect: SIMD4(0, 10, 10, 10), params: SIMD4(0, KIND_IMAGE, 0, 1))
        let child = RenderFrame(width: 400, height: 200, instances: [glyph, image], marks: [77, 78])
        var root = RenderFrame(width: 1600, height: 1200, instances: [glyph, image], marks: [21, 22])
        let tracker = ResidentLayerTracker()
        root.residentTracker = tracker
        style.appendFrame(child, to: &root)
        let offset = try #require(root.marks.firstIndex(of: 77))
        #expect(root.glyphPages.count == 2)
        #expect(root.imagePages.count == 2)
        #expect(root.instances[0].params.z == 0 && root.instances[offset].params.z == 1)
        #expect(root.instances[1].params.x == 0 && root.instances[offset + 1].params.x == 1)
        #expect(root.instances.count == root.marks.count)
        #expect(root.residentTracker == nil)
    }

    @Test func sourceOverIncludesTheClippedLastPixelAndRejectsMalformedInputs() {
        var bytes: [UInt8] = [10, 20, 30, 255, 100, 100, 100, 255, 0, 0, 200, 255]
        let src: [UInt8] = [0, 0, 0, 0, 40, 50, 60, 255, 0, 128, 0, 128]
        InCanvas.compositeBGRAOver(src, size: SIMD2(3, 1), onto: &bytes, targetSize: SIMD2(3, 1), origin: .zero)
        #expect(bytes == [10, 20, 30, 255, 40, 50, 60, 255, 0, 128, 100, 255])
        let before = bytes
        InCanvas.compositeBGRAOver(src, size: SIMD2(.max, 1), onto: &bytes, targetSize: SIMD2(3, 1), origin: .zero)
        #expect(bytes == before)
        InCanvas.compositeBGRAOver(src, size: SIMD2(3, 1), onto: &bytes, targetSize: SIMD2(3, 1), origin: SIMD2(1, 0))
        #expect(Array(bytes.suffix(4)) == [40, 50, 60, 255])
    }
}
