import Testing
@testable import Rune

@Suite("Outline store residency and uploads")
struct OutlineBackingTests {
    private typealias Texel = SIMD4<UInt32>
    private let width = Int(OutlineStore.width)

    private func key(_ index: UInt32) -> OutlineStore.Key { .init(font: 1, glyph: index) }

    private func built(_ tag: UInt32, count: Int = 4) -> BuiltOutline {
        var data = [Texel](repeating: .zero, count: count)
        data[0] = Texel(1, 1, 0, 0)
        data[1] = Texel(2, 1, 0, 0)
        data[2] = Texel(tag, 0, 0, 0)
        return BuiltOutline(texels: data, bbox: SIMD4(0, 0, 100, 100), upem: 1_000)
    }

    @discardableResult
    private func add(_ store: OutlineStore, _ id: UInt32, count: Int = 4) throws -> OutlineStore.Glyph {
        let found = store.glyph(key(id)) { built(id, count: count) }
        return try #require({ () -> OutlineStore.Glyph? in
            if case .outline(let glyph) = found { return glyph }
            return nil
        }())
    }

    @discardableResult
    private func drain(_ store: OutlineStore, into texture: inout [Texel]) -> [SIMD4<UInt32>] {
        var rectangles: [SIMD4<UInt32>] = []
        store.drainDirtyRects { x, y, w, h, bytes in
            let span = bytes.bindMemory(to: Texel.self)
            #expect(span.count == Int(w * h))
            #expect(x + w <= OutlineStore.width)
            #expect(y + h <= store.rows)
            rectangles.append(SIMD4(x, y, w, h))
            for row in 0..<Int(h) {
                let first = (Int(y) + row) * width + Int(x)
                let begin = Int(w) * row
                texture.replaceSubrange(first..<(first + Int(w)), with: span[begin..<(begin + Int(w))])
            }
        }
        return rectangles
    }

    @Test func hitMissAndOverflowRespectFramePinning() throws {
        let store = OutlineStore()
        #expect(store.rows == 0 && store.usedLen == 0 && store.cpuTexelBytes == 0)
        let first = try add(store, 1)
        var calls = 0
        #expect(store.glyph(key(1)) { calls += 1; return built(99) } == .outline(first))
        for _ in 0..<2 {
            #expect(store.glyph(key(2)) { calls += 1; return nil } == .empty)
        }
        #expect(calls == 1)
        store.setMaxTextureRows(1)
        let result = store.glyph(key(3)) { built(3, count: width) }
        #expect(result == .full)
        #expect(!store.beginFrame(pinned: true))
        #expect(store.hasRecords)
        #expect(store.beginFrame(pinned: false))
        #expect(!store.hasRecords)
        #expect(store.cachedGlyphCount == 0 && store.cachedEmptyGlyphCount == 0)
        let reloaded = try add(store, 1)
        #expect(reloaded.record == first.record && store.generation == 1)
    }

    @Test func boundedEmptyAndPositiveLookups() throws {
        let store = OutlineStore()
        #expect(OutlineStore.maxRows == 2_048)
        #expect(OutlineStore.maxEmptyGlyphs == 8_192)
        #expect(OutlineStore.maxGlyphs == 32_768)
        let live = try (0..<8).map { try add(store, UInt32($0)) }
        for i in 0..<(OutlineStore.maxEmptyGlyphs * 3 + 123) {
            let found = store.glyph(key(UInt32(100_000 + i))) { nil }
            if found != .empty || store.cachedEmptyGlyphCount > OutlineStore.maxEmptyGlyphs {
                Issue.record("Missing glyph cache exceeded its cap")
                return
            }
        }
        #expect(!store.beginFrame(pinned: false))
        for (i, glyph) in live.enumerated() {
            #expect(store.glyph(key(UInt32(i))) { nil } == .outline(glyph))
        }
        let fullStore = OutlineStore()
        let sample = built(42)
        for i in 0..<OutlineStore.maxGlyphs {
            guard case .outline = fullStore.glyph(key(UInt32(i)), build: { sample }) else {
                Issue.record("Glyph table filled early at \(i)")
                return
            }
        }
        let used = fullStore.usedLen
        #expect(fullStore.glyph(key(99_990)) { nil } == .empty)
        #expect(fullStore.cachedGlyphCount == OutlineStore.maxGlyphs)
        #expect(fullStore.glyph(key(99_991)) { sample } == .full)
        #expect(fullStore.usedLen == used)
        #expect(fullStore.beginFrame(pinned: false))
        #expect(fullStore.cachedGlyphCount == 0)
    }

    @Test func boundedGrowthGaugeAndTrim() throws {
        let store = OutlineStore()
        for i in 0..<65 { try add(store, UInt32(i), count: width) }
        #expect(store.rows == 66)
        let limit = (66 + 66 / 4 + 1) * width * 16
        #expect(store.cpuTexelBytes <= limit)
        #expect(store.trackedTexelBytes == Int64(store.cpuTexelBytes))
        let resident = store.cpuResidencyBytes()
        #expect(resident.allocatedBytes == UInt64(store.cpuTexelBytes))
        #expect(resident.usedBytes == UInt64(store.usedLen * 16))
        store.setMaxTextureRows(16)
        #expect(store.beginFrame(pinned: false))
        let (start, data) = try #require(store.takeDirty())
        #expect(start == 0 && data.count <= 16 * width * 16)
        let glyph = try add(store, 500)
        let header = store.texel(glyph.record)
        store.trimUnused()
        #expect(store.rows == 1)
        #expect(store.cpuTexelBytes <= 5 * width * 16)
        #expect(store.texel(glyph.record) == header)
        #expect(store.trackedTexelBytes == Int64(store.cpuTexelBytes))
        store.reset()
        store.clearDirty()
        store.trimUnused()
        #expect(store.usedLen == 0 && store.trackedTexelBytes == 0)
        try add(store, 1)
        store.release()
        #expect(store.trackedTexelBytes == 0 && store.cpuTexelBytes == 0)
    }

    @Test func exactRectanglesAcrossRowsAndFailedRetry() throws {
        struct Interrupted: Error {}
        let store = OutlineStore()
        var texture = [Texel](repeating: .zero, count: width * 5)
        let first = try add(store, 1)
        #expect(first.record == 1)
        #expect(drain(store, into: &texture) == [SIMD4(1, 0, 4, 1)])
        #expect(texture[1].x == 2 && texture[2].x == 3)
        try add(store, 2, count: 2 * width + 11)
        do {
            try store.drainDirtyRects { _, _, _, _, _ in throw Interrupted() }
            Issue.record("Expected a throwing upload")
        } catch is Interrupted {}
        let span = drain(store, into: &texture)
        #expect(span == [SIMD4(5, 0, 1_019, 1), SIMD4(0, 1, 1_024, 1), SIMD4(0, 2, 16, 1)])
        #expect(Array(store.usedTexels()) == Array(texture.prefix(store.usedLen)))
        #expect(drain(store, into: &texture).isEmpty)
        #expect(!store.invalidate())
        let full = drain(store, into: &texture)
        #expect(full == [SIMD4(0, 0, 1_024, 2), SIMD4(0, 2, 16, 1)])
    }

    @Test func tableAndTexelAccountingSurvivesACompleteGPUDrain() throws {
        let store = OutlineStore()
        #expect(store.trackedHeapBytes == 0)
        #expect(store.glyph(key(1)) { nil } == .empty)
        #expect(store.cpuTexelBytes == 0 && store.cpuTableBytes > 0)
        #expect(store.trackedHeapBytes == Int64(store.cpuHeapBytes))
        var texels: [Texel] = []
        texels.reserveCapacity(32)
        let buffer = texels.withUnsafeBufferPointer { $0.baseAddress }
        for id in UInt32(2)..<10 {
            let glyph = store.glyphWith(key(id), scratch: &texels) { buffer in
                buffer.removeAll(keepingCapacity: true)
                buffer.append(contentsOf: repeatElement(Texel(1, 0, 0, 0), count: 8))
                return ExtractedOutline(bbox: .zero, upem: 1000)
            }
            if case .outline = glyph {} else { Issue.record("Failed to pack an outline") }
            #expect(store.trackedHeapBytes == Int64(store.cpuHeapBytes))
        }
        #expect(texels.withUnsafeBufferPointer { $0.baseAddress } == buffer)
        let beforeHint = store.cpuTableBytes
        let hint = store.hint([Double](repeating: 2, count: 11))
        #expect(hint != 0 && store.cpuTableBytes > beforeHint)
        #expect(store.hint([Double](repeating: 2, count: 11)) == hint)
        #expect(!store.setBacking(.gpu))
        var texture = [Texel](repeating: .zero, count: width)
        drain(store, into: &texture)
        #expect(store.cpuTexelBytes == 0)
        #expect(store.trackedHeapBytes == Int64(store.cpuTableBytes))
        store.trimUnused()
        #expect(store.trackedHeapBytes == Int64(store.cpuHeapBytes))
        store.release()
        #expect(store.cpuTableBytes == 0 && store.trackedHeapBytes == 0)
    }

    @Test func extractionReusesBuffersAndReleasesThemOnRest() throws {
        OutlineExtractionScratch.trim(idleRest: true)
        defer { OutlineExtractionScratch.trim(idleRest: true) }
        let shape: [OutlinePathCommand] = [.moveTo(.zero), .lineTo(SIMD2(1, 0)), .lineTo(SIMD2(1, 1)), .close]
        let original = try #require(OutlineBuilder.build(commands: shape, upem: 1000))
        try OutlineExtractionScratch.borrow { commands, texels in
            commands.reserveCapacity(1024)
            texels.reserveCapacity(4096)
            commands.append(contentsOf: shape)
            let meta = try #require(OutlineBuilder.buildInto(commands: commands, upem: 1000, texels: &texels))
            #expect(texels == original.texels && meta.bbox == original.bbox && meta.upem == original.upem)
            OutlineExtractionScratch.borrow { nested, _ in
                #expect(nested.isEmpty)
                OutlineExtractionScratch.trim(idleRest: true)
                nested.append(.close)
            }
            #expect(commands == shape && texels == original.texels)
        }
        OutlineExtractionScratch.trim(idleRest: false)
        OutlineExtractionScratch.borrow { commands, texels in
            #expect(commands.capacity >= 256 && commands.capacity <= 512)
            #expect(texels.capacity >= 512 && texels.capacity <= 1024)
        }
        OutlineExtractionScratch.trim(idleRest: true)
        OutlineExtractionScratch.borrow { commands, texels in
            #expect(commands.capacity == 0 && texels.capacity == 0)
        }
    }

    @Test func gpuRetainsOnlyUnsentTail() throws {
        let store = OutlineStore()
        let first = try add(store, 1)
        let hint = store.hint((0..<11).map(Double.init))
        #expect(store.hasCPURecord(first.record, hint: hint))
        let firstPaddingWord = UInt32(store.usedLen)
        #expect(!store.hasCPURecord(firstPaddingWord))
        #expect(!store.hasCPURecord(first.record, hint: firstPaddingWord - 2))
        #expect(!store.hasCPURecord(.max, hint: .max))
        var texture = [Texel](repeating: .zero, count: width * 4)
        drain(store, into: &texture)
        #expect(!store.setBacking(.gpu))
        #expect(store.backing == .gpu)
        #expect(!store.hasFullCPUTexels)
        #expect(store.cpuTexelBytes == 0 && store.trackedTexelBytes == 0)
        #expect(store.gpuUploadedTexels == 8 && store.gpuUploadedRows == 1)
        #expect(store.usedTexels().isEmpty && store.texel(first.record) == .zero)
        #expect(!store.hasCPURecord(first.record, hint: hint))
        let next = try add(store, 2)
        #expect(next.record == 8)
        #expect(store.hasCPURecord(next.record))
        #expect(!store.hasCPURecord(next.record, hint: hint))
        #expect(store.texel(8).x == 9 && store.texel(9).x == 10)
        #expect(store.cpuTexelBytes < width * 16)
        #expect(store.trackedTexelBytes == Int64(store.cpuTexelBytes))
        #expect(store.takeDirty() == nil)
        store.trimUnused()
        #expect(drain(store, into: &texture) == [SIMD4(8, 0, 4, 1)])
        #expect(texture[10].x == 2)
        #expect(store.gpuUploadedTexels == 12 && store.cpuTexelBytes == 0)
        #expect(store.glyph(key(1)) { nil } == .outline(first))
        #expect(store.hint((0..<11).map(Double.init)) == hint)
        #expect(store.invalidate())
        #expect(!store.hasRecords && store.generation == 1)
        #expect(store.cachedGlyphCount == 0 && store.backing == .gpu)
        let replacement = try add(store, 3)
        #expect(replacement.record == 1)
        #expect(store.hasFullCPUTexels)
        #expect(!store.setBacking(.cpu))
        #expect(store.rows == 1 && store.hasRecords)
        #expect(!store.setBacking(.gpu))
        drain(store, into: &texture)
        #expect(store.setBacking(.cpu))
        #expect(store.usedLen == 0 && store.generation == 2)
        #expect(!store.setBacking(.cpu))
    }

    @Test func gpuGrowthCopiesExistingRowsAndAppendsBitExactly() throws {
        let cpu = OutlineStore(), gpu = OutlineStore()
        #expect(!gpu.setBacking(.gpu))
        var device: [Texel] = []
        for i in 0..<10 {
            let size = (i + 1) * 177 + 4
            let a = try add(cpu, UInt32(i), count: size)
            let b = try add(gpu, UInt32(i), count: size)
            #expect(a == b)
            let values = (0..<11).map { Double($0 + i) }
            #expect(cpu.hint(values) == gpu.hint(values))
            if Int(gpu.rows) * width > device.count {
                var grown = [Texel](repeating: .zero, count: Int(gpu.rows) * width)
                let copied = Int(gpu.gpuUploadedRows) * width
                #expect(copied <= device.count)
                grown.replaceSubrange(0..<copied, with: device.prefix(copied))
                device = grown
            }
            drain(gpu, into: &device)
            #expect(device.prefix(cpu.usedLen).elementsEqual(cpu.usedTexels()))
            #expect(gpu.gpuUploadedTexels == cpu.usedLen)
            #expect(gpu.rows == cpu.rows && gpu.cpuTexelBytes == 0)
        }
        gpu.releaseKeepingBacking()
        #expect(gpu.backing == .gpu)
        #expect(gpu.gpuUploadedTexels == 0)
        gpu.release()
        #expect(gpu.backing == .cpu)
    }

    @Test func importedTexelsAndPartialTransitions() throws {
        let original = (0..<(width + 7)).map { Texel(repeating: UInt32($0)) }
        let store = OutlineStore(texels: original)
        #expect(store.usedLen == original.count)
        #expect(!store.setBacking(.gpu))
        #expect(store.hasFullCPUTexels)
        #expect(store.usedTexels().elementsEqual(original))
        var device = [Texel](repeating: .zero, count: width * 3)
        #expect(drain(store, into: &device) == [SIMD4(0, 0, 1_024, 1), SIMD4(0, 1, 7, 1)])
        #expect(device.prefix(original.count).elementsEqual(original))
        #expect(store.cpuTexelBytes == 0)
        let cpu = OutlineStore()
        try add(cpu, 11)
        drain(cpu, into: &device)
        try add(cpu, 12)
        #expect(!cpu.setBacking(.gpu))
        #expect(cpu.gpuUploadedTexels == 5)
        #expect(cpu.takeDirty() == nil)
        #expect(drain(cpu, into: &device) == [SIMD4(5, 0, 4, 1)])
        #expect(device[3].x == 11 && device[7].x == 12)
    }

    @Test func hintingKeysRoundTrip() {
        let hints: [OutlineHinting] = [.none, .trueType(ppem: 12), .auto(ppem: 16.5), .vertical(ppem: 19)]
        for hint in hints { #expect(OutlineHinting.fromKey(hint.key()) == hint) }
        #expect(OutlineHinting.fromKey(.max) == .none)
    }
}
