import Testing
@testable import Rune
import RuneMotion
import RuneRef

@Suite("Retained viewport coverage and virtual row bounds")
struct RetainedCoverageTests {
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static func scroll(_ extent: Float) -> RetainedLayerSpec {
        RetainedLayerSpec(id: 4, scroll: .vertical(.vertical(0, extent), initialY: 0))
    }

    @Test func fixedBackgroundAndWheelAreaAreExcludedFromRetainedChildren() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(320, 240), pixelScale: 1) { _, _ in
            let rows: [El<Int>] = (0..<24).map { i in
                el().key("r\(i)").size(180, 32).shrink(0).bg(Self.blue)
            }
            return col().sizeFull().bg(.white).child(
                col().key("scroll").absolute(x: 20, y: 40).size(200, 160)
                    .bg(Self.red).border(2, .black).scrollY().gap(4)
                    .children(rows).retainedLayer(Self.scroll(900)))
        }
        let first = rt.renderFrame(at: 0)
        let content = try #require(rt.presentLayerContent(4))
        let bridge = try #require(rt.presentBridge)
        let cov = content.paintedCoverage
        #expect(cov.fixedViewportBox)
        #expect(cov.paintedInterval.maxY >= 890)
        #expect(content.instances.count == 24)
        #expect(bridge.baseInstances.count >= 2)
        #expect(content.zSlot == bridge.baseInstances.count)
        #expect(!content.wheelTargets.contains { $0.0 == content.rootNode })
        #expect(content.instances.allSatisfy { $0.fill.z > 0.8 && $0.fill.x < 0.1 })
        #expect(bridge.baseInstances.contains { $0.fill.z < 0.1 && $0.fill.x > 0.8 })
        #expect(first.instances.count == first.marks.count)
        let size = SIMD2<UInt32>(320, 240)
        let plan = try rt.presentArmPoseHeadless(size)
        #expect(plan.layerId == 4)
        rt.update(at: 0.05) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 400) }
        let next = rt.renderFrame(at: 0.05)
        let moved = try #require(rt.presentLayerContent(4))
        #expect(moved.baseScrollOffset.y == 400)
        #expect(next.instances.first?.rect == first.instances.first?.rect)
        #expect(rt.presentLatestFrame()?.layer(4)?.scrollOffset.y == 400)
    }

    @Test func longParagraphDoesNotCertifyUnpaintedGlyphs() throws {
        let lines = (0..<500).map { "Retained row \($0)" }.joined(separator: "\n")
        let rt = Runtime<Int>(state: 0, viewport: Vec2(280, 200), pixelScale: 1) { _, _ in
            col().sizeFull().child(
                col().key("scroll").size(220, 120).scrollY()
                    .child(text(lines).size(190, 8_000).shrink(0))
                    .retainedLayer(Self.scroll(8_000)))
        }
        _ = rt.renderFrame(at: 0)
        let content = try #require(rt.presentLayerContent(4))
        let cov = content.paintedCoverage
        #expect(cov.paintedInterval.maxY >= 120)
        #expect(cov.paintedInterval.maxY <= 120 + max(120 * POSE_MAX_CAPTURE_OVERSCAN_VP, POSE_MIN_CAPTURE_OVERSCAN_PT) + 1)
        #expect(!content.instances.isEmpty)
        #expect(cov.culledAny)
        #expect(!cov.paintedInterval.containsOffset(Vec2(0, 7_500), viewport: Vec2(220, 120)))
    }

    @Test(arguments: [false, true])
    func cachedOrFadedScrollportFallsBackWithoutRemovingContent(_ cached: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(260, 200), pixelScale: 1) { _, _ in
            var box: El<Int> = col().key("scroll").size(220, 120).scrollY()
                .child(el().size(180, 500).shrink(0).bg(Self.blue))
            box = cached ? box.cache() : box.scrollFade(.feather(20))
            return col().sizeFull().child(box.retainedLayer(Self.scroll(500)))
        }
        let output = rt.renderFrame(at: 0)
        #expect(rt.presentLayerContent(4) == nil)
        #expect(output.instances.contains { $0.fill.z > 0.8 })
        #expect(output.instances.count == output.marks.count)
    }

    private func list(count: Int = 400, retained: Bool = true) -> Runtime<Int> {
        Runtime<Int>(state: 0, viewport: Vec2(260, 200), pixelScale: 1) { _, _ in
            let rows: El<Int> = col().key("rows").wFull().growth().virtualRows(
                count, 30, key: { _, i in "vr-\(i)" }
            ) { _, i in
                el().key("row-\(i)").size(180, 30).bg(i % 2 == 0 ? Self.blue : Self.red)
            }
            let box: El<Int> = col().key("scroll").absolute(x: 10, y: 10).size(200, 150).scrollY().child(rows)
            return col().sizeFull().child(retained ? box.retainedLayer(Self.scroll(Float(count) * 30)) : box)
        }
    }

    @Test func virtualSpacerPaddingCannotCertifyUnpaintedRows() throws {
        let rt = list()
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 6_000) }
        for i in 1...8 { _ = rt.renderFrame(at: Double(i) / 30) }
        let content = try #require(rt.presentLayerContent(4))
        let coverage = content.paintedCoverage
        #expect(coverage.paintedInterval.minY > 0)
        #expect(coverage.paintedInterval.maxY < 12_000)
        #expect(coverage.paintedInterval.containsOffset(Vec2(0, 6_000), viewport: Vec2(200, 150)))
        #expect(coverage.culledAny)
        let certificate = try #require(content.virtualWindow)
        #expect(certificate.totalRows == 400)
        #expect(certificate.mountedStart > 0)
        #expect(certificate.mountedEnd < certificate.totalRows)
        #expect(!coverage.hasPoseBlockingDescendants)
        let plan = try rt.presentArmPoseHeadless(SIMD2(260, 200))
        #expect(plan.layerId == 4)
        #expect(rt.presentBridge?.armedPoseLayer?.virtualWindow != nil)
    }

    @Test func highOffsetVirtualViewportUsesLocalPaintCoordinates() throws {
        let left = list(count: 100_000)
        let right = list(count: 100_000, retained: false)
        for rt in [left, right] {
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0.01) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 2_100_012) }
            for i in 1...8 { _ = rt.renderFrame(at: Double(i) / 30) }
        }
        // A rebased viewport paints through the ordinary local-coordinate path.
        #expect(left.presentLayerContent(4) == nil)
        #expect(left.presentBridge?.lastFallbackPoses[4] == FallbackPose())
        #expect(throws: PoseRejectReason.unsupportedSubtree) {
            try left.presentArmPoseHeadless(SIMD2(260, 200))
        }
        func visible(_ rt: Runtime<Int>, at t: Double) -> [SIMD4<Float>] {
            rt.renderFrame(at: t).instances.compactMap { i in
                guard i.rect.z == 180, i.rect.w == 30, i.rect.y < 160, i.rect.y + i.rect.w > 10 else { return nil }
                return i.rect
            }
        }
        let initial = visible(right, at: 0.3)
        #expect(initial.count >= 5)
        #expect(visible(left, at: 0.3) == initial)
        for rt in [left, right] {
            rt.wheel(WheelEvent(dx: 0, dy: -32), at: Vec2(80, 80), now: 0.31)
        }
        for n in 1...3 {
            let t = 0.31 + Double(n) / 60
            #expect(visible(left, at: t) == visible(right, at: t))
        }
    }
}

extension RetainedCoverageTests {
    @Test func horizontalInnerScrollerDoesNotBlockVerticalPose() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(260, 200), pixelScale: 1) { _, _ in
            let rows: El<Int> = col().key("rows").wFull().growth().virtualRows(
                40, 32, key: { _, i in "vr-\(i)" }
            ) { _, i in
                let inner: El<Int> = col().key("inner-\(i)").size(180, 24).scrollX().scrollEdgeFade(24)
                    .child(el().size(480, 24).shrink(0).bg(.black))
                return col().key("r-\(i)").size(180, 32).child(inner)
            }
            let spec = RetainedLayerSpec(id: 4, scroll: .vertical(.vertical(0, 1280), initialY: 0))
            return col().sizeFull().bg(.white).child(
                col().key("scroll").absolute(x: 10, y: 10).size(200, 150).scrollY()
                    .child(rows).retainedLayer(spec))
        }
        for i in 0...8 { _ = runtime.renderFrame(at: Double(i) / 30) }
        let content = try #require(runtime.presentLayerContent(4))
        #expect(!content.paintedCoverage.hasPoseBlockingDescendants)
        let plan = try runtime.presentArmPoseHeadless(SIMD2(260, 200))
        #expect(plan.layerId == 4)
    }
}
