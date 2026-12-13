import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite struct WebOutlinePacketTests {
    private let id = UUID()
    private let texels: [SIMD4<UInt32>] = [
        SIMD4(11, 12, 13, 14), SIMD4(21, 22, 23, 24), SIMD4(31, 32, 33, 34), .zero,
    ]

    private func snapshot(_ used: Int, id other: UUID? = nil, generation: UInt64 = 0x100000002,
                          base: Int = 0) -> RenderOutlineAtlas {
        RenderOutlineAtlas(storeID: other ?? id, generation: generation,
                           texels: Array(texels.dropFirst(base)), usedTexels: used,
                           requestsLCD: false, base: base)
    }

    @Test func carriesAppendOnlyTexelsInSceneOrderWithoutRowPadding() throws {
        let initial = try #require(WebOutlinePacket(snapshot(2), previous: nil))
        #expect(initial.byteCount == 64)
        #expect(initial.first == 0)
        var scene = RenderFrame(width: 8, height: 8, glyphs: R8Atlas(width: 1, height: 1, texels: [99]))
        scene.outlines = snapshot(3, base: 2)
        let encoded = try WebScenePacket(scene: scene, glyphUpdate: .full, imageUpdate: .none,
                                         sequence: SIMD2(4, 5), previousOutlines: initial.resident)
        let packet = try #require(encoded)
        #expect(packet.outlines?.first == 2)
        #expect(packet.byteCount == 56 + 8 + 32 + 16 + 1)
        let data = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 16)
        defer { data.deallocate() }
        packet.write(to: data.baseAddress!)
        #expect(data.load(fromByteOffset: 12, as: UInt32.self) & 2048 != 0)
        #expect(data.load(fromByteOffset: 56, as: SIMD2<UInt32>.self) == SIMD2(4, 5))
        let identity = withUnsafeBytes(of: id.uuid) { Array($0) }
        #expect(Array(data[64..<80]) == identity)
        #expect(data.load(fromByteOffset: 80, as: UInt64.self) == 0x100000002)
        #expect(data.load(fromByteOffset: 88, as: SIMD2<UInt32>.self) == SIMD2(2, 3))
        #expect(data.load(fromByteOffset: 96, as: SIMD4<UInt32>.self) == texels[2])
        #expect(data.last == 99)
        let duplicate = try #require(WebOutlinePacket(snapshot(3), previous: packet.outlines?.resident))
        #expect(duplicate.first == 3)
        #expect(duplicate.byteCount == 32)
    }

    @Test func rejectsIncompleteUploadsAndReplaysAfterResetOrChangeOfStore() throws {
        let previous = WebOutlinePacket.Resident(snapshot(2))
        #expect(WebOutlinePacket(snapshot(3, id: UUID()), previous: previous)?.first == 0)
        #expect(WebOutlinePacket(snapshot(3, generation: 9), previous: previous)?.first == 0)
        #expect(WebOutlinePacket(snapshot(1), previous: previous)?.first == 0)
        #expect(WebOutlinePacket(snapshot(3), previous: nil)?.first == 0)
        #expect(WebOutlinePacket(snapshot(3, base: 2), previous: nil) == nil)
        #expect(WebOutlinePacket(snapshot(0), previous: previous) == nil)
        #expect(WebOutlinePacket(snapshot(5), previous: previous) == nil)
        let tooLarge = Int(OutlineStore.width * OutlineStore.maxRows) + 1
        #expect(WebOutlinePacket(snapshot(tooLarge), previous: previous) == nil)
    }

    @Test func coldDemandOnlyWarmsEligibleRenderersAndNeverClaimsLCD() {
        let support = WebOutlineSupport()
        #expect(!support.configure(.cold))
        #expect(!support.supports(true).outlines)
        #expect(support.configure(.cold))
        #expect(!support.configure(.ready))
        #expect(support.supports(false).outlines)
        #expect(!support.supports(true).lcd)
        #expect(support.switching(true))
        #expect(!support.switching(true))
        #expect(support.switching(false))
        #expect(!support.configure(.unsupported))
        #expect(!support.supports(false).outlines)
        #expect(!support.configure(.cold))
    }

    @MainActor @Test func driverSwitchInvalidatesPaintEvenWhenTheDiagramHasNotChanged() throws {
        let path = DiagramPathSpec.ellipse(center: Vec2(20, 20), rx: 18, ry: 18)
        let spec = AppSpec(title: "Outline", size: Vec2(40, 40), state: false) { _, _ in
            canvas(Shape().fillDiagramPath(path, color: .black)).sizeFull()
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        func direct(_ frame: RenderFrame) -> Bool {
            frame.instances.contains { $0.params.y == KIND_GLYPH && $0.radii.w > 0 }
        }
        #expect(!session.outlines.configure(.cold))
        let cold = try #require(try session.renderFrame(at: 0, force: true))
        #expect(!cold.instances.isEmpty)
        #expect(!direct(cold))
        #expect(session.outlines.configure(.cold))
        session.outlines.configure(.ready)
        session.requestPaint()
        let warm = try #require(try session.renderFrame(at: 0.1))
        #expect(direct(warm))
        #expect(warm.outlines != nil)
        let cpu = try session.cpuFrame(at: 0.2, force: true)
        #expect(cpu != nil)
        session.requestPaint()
        let restored = try #require(try session.renderFrame(at: 0.3))
        #expect(direct(restored))
        session.outlines.configure(.unsupported)
        session.requestPaint()
        let fallback = try #require(try session.renderFrame(at: 0.4))
        #expect(!direct(fallback))
        #expect(!fallback.instances.isEmpty)
    }
}
