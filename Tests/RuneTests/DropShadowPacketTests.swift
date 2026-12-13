import Testing
import RuneRef
@testable import Rune

@Suite("GPU alpha-cast record order and transfer")
struct DropShadowPacketTests {
    private func makeDraw(_ sigmas: [Float]) throws -> LayerDropShadowDraw {
        let shadows = sigmas.enumerated().map { i, sigma in
            DropShadowEntry(offsetPx: [Float(i), -Float(i)], sigmaPx: sigma,
                            color: [Float(i) / 32, 0, 0, 0.5])
        }
        return try #require(LayerDropShadowDraw(layerInstance: 0, boxRect: [2, 2, 4, 4], raw: shadows))
    }

    @Test func compactBatchesKeepPainterOrderAndReuseSigmas() throws {
        let sigmas: [Float] = [1, 2, 0, 3, 4, 4, 3, 2, 0, 5, 4, 3, 0, 6, 1, 2]
        let draw = try makeDraw(sigmas)
        let slots = draw.resolveSigmaSlots()
        #expect(slots.distinct == 6)
        let mapping = (0..<6).map { SIMD4<Float>(repeating: Float($0)) }
        let batches = DropShadowBatch.plan(draw, content: draw.boxRect, mapping: mapping, size: mapping,
                                            slots: slots.map)
        #expect(batches.map(\.indices) == [[0, 1, 2, 3], [4, 3, 2, 5], [0, 1]])
        var seen: [Float] = []
        for batch in batches {
            let u = batch.uniforms
            #expect(u.originMeta.w == 1)
            for row in 0..<Int(u.originMeta.z) {
                let geo = u.shadowGeo[row]
                #expect(geo.x == Float(seen.count) && geo.y == -geo.x)
                #expect(u.shadowColor[row].x == geo.x / 32)
                seen.append(geo.z < 0 ? 0 : u.blurMap[Int(geo.z)].x + 1)
            }
        }
        #expect(seen == sigmas)
    }

    @Test func sixteenEntriesRoundTripWithMoreFilterChunksThanInstances() throws {
        let draw = try makeDraw((0..<16).map(Float.init))
        let marker = RenderInstance(rect: draw.boxRect, fill: [1, 1, 1, 1],
            params: [0, KIND_LAYER, 0, layerDropShadowParam], uv: packU64ToFloat4(draw.stateHash))
        var frame = RenderFrame(width: 8, height: 8, glyphs: R8Atlas(texels: [7]),
                                images: RGBA8Atlas(texels: [33, 44, 55, 66]), instances: [
                                    marker, RenderInstance(rect: draw.boxRect, fill: [1, 1, 1, 1]),
                                    RenderInstance(params: [0, KIND_LAYER_END, 0, 0])])
        frame.layerDropShadows = [draw]
        let encoded = try WebScenePacket(scene: frame, sendGlyphs: true, sendImages: true)
        let packet = try #require(encoded)
        let data = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 4)
        defer { data.deallocate() }
        packet.write(to: data.baseAddress!)
        let records = WebScenePacket.headerSize + frame.instances.count * 128
        #expect(data.load(fromByteOffset: 12, as: UInt32.self) & 512 == 512)
        #expect(data.load(fromByteOffset: records, as: UInt32.self) == 4)
        for i in 0..<4 {
            let offset = records + 4 + i * 168
            #expect(data.load(fromByteOffset: offset, as: UInt32.self) == 0)
            #expect(data.load(fromByteOffset: offset + 4, as: UInt32.self) == 8)
            #expect(data.load(fromByteOffset: offset + 24, as: Float.self) == Float(i * 4))
            #expect(data.load(fromByteOffset: offset + 28, as: Float.self) == 4)
            #expect(data.load(fromByteOffset: offset + 32, as: Float.self) == 16)
            for j in 0..<4 {
                let row = offset + 40 + j * 32
                #expect(data.load(fromByteOffset: row, as: Float.self) == Float(i * 4 + j))
                #expect(data.load(fromByteOffset: row + 8, as: Float.self) == Float(i * 4 + j))
                #expect(data.load(fromByteOffset: row + 28, as: Float.self) == 0.5)
            }
        }
        #expect(Array(data.suffix(5)) == [7, 33, 44, 55, 66])
    }
}
