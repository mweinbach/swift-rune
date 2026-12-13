import Foundation
import Testing
@testable import Rune

@Suite("Owned icons mounted across frames")
struct RuntimeDynamicIconTests {
    private let center = #"<circle cx="8" cy="8" r="4" fill="currentColor"/>"#
    private let left = #"<circle cx="4" cy="8" r="3" fill="currentColor"/>"#
    private let right = #"<circle cx="12" cy="8" r="3" fill="currentColor"/>"#

    private func glyphs(_ rt: Runtime<OwnedIcon>, native: Bool, time: Double) -> [SIMD4<Float>] {
        if native {
            return rt.renderFrame(at: time).instances.filter { $0.params.y == KIND_GLYPH }.map(\.uv)
        }
        return rt.frame(at: time).primitives.filter { $0.kind == .glyph }.map(\.uv)
    }

    @Test(arguments: [false, true])
    func evictedCatalogSourceSurvivesAndGenerationChangesTile(_ native: Bool) throws {
        let cache = DynamicIconCache(limits: .init(maxEntries: 1))
        let first = try cache.registerParts("plugin/badge", view: 16, body: left)
        let current = try #require(cache.get(first))
        let dot = SVGIcon(name: "static-dot", view: 16, body: center)
        let rt = Runtime<OwnedIcon>(state: current, viewport: Vec2(64, 32), pixelScale: 1) { owned, _ in
            row().size(64, 32).gap(8)
                .child(icon(dot, size: 16).key("dot"))
                .child(icon(owned, size: 16).key("badge"))
        }
        let initial = glyphs(rt, native: native, time: 0)
        try #require(initial.count == 2)
        let second = try cache.registerParts("plugin/badge", view: 16, body: right)
        #expect(cache.get(first) == nil)
        #expect(glyphs(rt, native: native, time: 0.016) == initial)
        let next = try #require(cache.get(second))
        rt.update { state, _ in state = next }
        let swapped = glyphs(rt, native: native, time: 0.032)
        try #require(swapped.count == 2)
        #expect(swapped[0] == initial[0])
        #expect(swapped[1] != initial[1])

        let snapshot = rt.frameSnapshot(at: 0.048).snapshot
        cache.clear()
        let icons: [PaintIcon] = snapshot.commands.compactMap {
            if case .icon(let icon) = $0 { icon } else { nil }
        }
        try #require(icons.count == 2)
        #expect(icons[0].name == "static-dot" && icons[0].svg.contains(center))
        #expect(icons[1].name == "plugin/badge" && icons[1].svg.contains(right))
        #expect(!icons[1].svg.contains(left))
    }

    @Test(arguments: [false, true])
    func ownedAnimationReusesTwoAtlasSlots(_ native: Bool) throws {
        let svg = #"<svg viewBox="0 0 16 16"><rect x="3" y="3" width="10" height="10" fill="currentColor"><animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="indefinite"/></rect></svg>"#
        let animated = try OwnedIcon.fromRestrictedSVG("plugin/pulse", svg)
        let rt = Runtime(state: animated, viewport: Vec2(32, 32), pixelScale: 1) { source, _ in
            icon(source, size: 16).key("pulse")
        }
        var tiles: Set<SIMD4<Float>> = []
        for tick in 0..<32 {
            let uvs = glyphs(rt, native: native, time: Double(tick) * 0.125)
            try #require(uvs.count == 1)
            tiles.insert(uvs[0])
            rt.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        }
        #expect(tiles.count == 2)
        #expect(rt.iconPlayback.clocks.isEmpty && rt.iconAnimMounts.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func replacingAnimatedSourcePrunesStaleClock(_ native: Bool, _ explicit: Bool) throws {
        func animated(_ index: Int) throws -> OwnedIcon {
            let svg = #"<svg viewBox="0 0 16 16"><rect x="\#(index % 10)" y="2" width="4" height="4" fill="currentColor"><animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="2"/></rect></svg>"#
            return try OwnedIcon.fromRestrictedSVG("pulse/\(index)", svg)
        }
        let rt = Runtime<OwnedIcon>(state: try animated(0), viewport: Vec2(32, 32), pixelScale: 1) { value, _ in
            let item: El<OwnedIcon> = icon(value, size: 16).key("pulse")
            return explicit ? item.iconPlayback(.paused()) : item
        }
        for index in 0..<20 {
            if index != 0 {
                let next = try animated(index)
                rt.update { state, _ in state = next }
            }
            let uvs = glyphs(rt, native: native, time: Double(index) * 0.05)
            #expect(uvs.count == 1)
            #expect(rt.iconAnimMounts.count + rt.iconPlayback.clocks.count == 1)
        }
    }
}
