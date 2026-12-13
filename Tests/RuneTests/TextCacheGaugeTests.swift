import Foundation
import Testing
@testable import Rune

@Suite("Window text memory accounting")
struct TextCacheGaugeTests {
    @Test func retainedCapacityAndPayloadAreChargedIndependently() {
        let system = TextSystem()
        let style = TextStyle(size: 16)
        func insert(_ label: String) -> TextLayoutBox {
            system.layoutKeyed(text: label, style: style, maxWidth: 400,
                               pixelScale: 1, emitGlyphs: false)
        }
        #expect(system.layoutLease.bytes == 0)
        let first = insert("constant width")
        let one = system.layoutLease.bytes
        #expect(one == Int(system.cachedLayoutBytes) + system.cachedLayoutMapBytes)
        #expect(one > first.cacheCost)
        _ = insert("constant width")
        #expect(system.layoutLease.bytes == one)
        for index in 0..<200 { _ = insert("old row \(index)") }
        let full = system.layoutLease.bytes
        #expect(full > one)
        #expect(full == Int(system.cachedLayoutBytes) + system.cachedLayoutMapBytes)
        system.clearLayoutCaches()
        let reserve = system.layoutLease.bytes
        #expect(reserve == system.cachedLayoutMapBytes)
        #expect(0 < reserve && reserve < full)
        _ = insert("next")
        system.endCommit()
        system.rest()
        #expect(system.layoutLease.bytes == Int(system.cachedLayoutBytes) + system.cachedLayoutMapBytes)
        #expect(system.layoutLease.bytes < reserve)
        system.releaseHidden()
        #expect(system.layoutLease.bytes == 0)
        #expect(system.cachedLayoutBytes == 0 && system.cachedLayoutMapBytes == 0)
        #expect(first.authText == "constant width")
    }

    @Test func separateWindowsAndSecondaryLayoutCachesReleaseTheirOwnLeases() {
        let system = TextSystem()
        let second = TextSystem()
        let style = TextStyle(size: 16)
        let label = TextRun("progress")
        _ = system.runLayout(label, style: style)
        _ = second.runLayout(label, style: style)
        let bytes = system.runCellLayouts.lease.bytes
        #expect(bytes > Int(system.runCellLayouts.bytes))
        let request = ParagraphRequest(field: 1, forced: .ltr, startFlow: .ltr)
        _ = system.layoutParagraphs(text: "line one\nline two", style: style, maxWidth: 200,
                                    pixelScale: 1, request: request)
        let paragraphs = system.paragraphState
        let payload = paragraphs.cache.values.reduce(0) { $0 + $1.cost }
        #expect(payload > 0)
        #expect(paragraphs.lease.bytes == payload + TextLayoutLease.mapBytes(paragraphs.cache))
        var truncated = style
        truncated.wrap = .ellipsis
        _ = system.shape(text: "Long truncated text", style: truncated, maxWidth: 36,
                         pixelScale: 1, emitGlyphs: false)
        #expect(system.cachedElisionBytes > 0)
        #expect(system.elisionLease.bytes == Int(system.cachedElisionBytes) + system.cachedElisionMapBytes)
        system.beginElisionCommit()
        system.pruneUnusedElisions()
        #expect(system.cachedElisionBytes == 0)
        #expect(system.elisionLease.bytes == system.cachedElisionMapBytes)
        system.releaseHidden()
        #expect(system.elisionLease.bytes == 0)
        #expect(system.runCellLayouts.lease.bytes == 0)
        #expect(paragraphs.lease.bytes == 0)
        #expect(second.runCellLayouts.lease.bytes == bytes)
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    @Test func colorMaskBytesLandInTheAtlasGauge() throws {
        let atlas = GlyphAtlas()
        let system = TextSystem(glyphAtlas: atlas)
        #expect(!system.hasMasks)
        let font = DesktopFont(style: TextStyle(size: 16), span: nil,
                               families: ("Sans", "Mono"), language: nil, scale: 1)
        let key = DesktopMaskKey(text: TextUTF8Key("f"), font: font, x: 0, y: 0)
        let data = Data(repeating: 0xFE, count: 12 * 20 * 4)
        let value = try #require(atlas.desktopColor(key: key, width: 12, height: 20) { data })
        #expect(system.hasMasks)
        #expect(atlas.trackedColorGlyphBytes == data.count)
        _ = atlas.desktopColor(key: key, width: 12, height: 20) { nil }
        #expect(atlas.trackedColorGlyphBytes == data.count)
        atlas.releaseMasks()
        #expect(!system.hasMasks)
        #expect(atlas.trackedColorGlyphBytes == 0)
        #expect(value.rgba == data)
    }
    #endif
}

extension TextCacheGaugeTests {
    @Test func activeSweepShrinksSparseLayoutStorageOnceAndChargesSurvivors() {
        let system = TextSystem()
        let style = TextStyle(size: 14)
        var held: [TextLayoutBox] = []
        for index in 0..<320 {
            let entry = system.layoutKeyed(text: "cache shrink entry \(index)", style: style,
                                           maxWidth: nil, pixelScale: 1, emitGlyphs: false)
            if index < 150 { held.append(entry) }
        }
        system.endCommit()
        let capacity = system.cachedLayoutCapacity
        let mapBytes = system.cachedLayoutMapBytes
        #expect(system.cachedLayoutCount == 320 && capacity >= 320)
        for _ in 0...ParagraphState.trimMaxAgeCommits { system.endCommit() }
        system.trimUnused()
        #expect(system.cachedLayoutCount == held.count)
        #expect(system.cachedLayoutCapacity < capacity)
        #expect(system.cachedLayoutMapBytes < mapBytes)
        let actual = system.cachedLayoutCapacity
        let charged = system.layoutLease.bytes
        #expect(charged == Int(system.cachedLayoutBytes) + system.cachedLayoutMapBytes)
        system.trimUnused()
        #expect(system.cachedLayoutCapacity == actual)
        #expect(system.layoutLease.bytes == charged)
        #expect(held.allSatisfy { system.cachedLayoutBox(for: $0.shapeKey) === $0 })
    }
}
