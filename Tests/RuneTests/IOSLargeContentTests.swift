import Foundation
import Testing
@testable import Rune

@Suite("iOS Large Content Viewer policy")
struct IOSLargeContentTests {
    @Test func finitePointsAndClampedIconScales() {
        for invalid: Float in [.nan, .infinity, -.infinity, 0, -1] {
            let size = IOSLargeContent.rasterSize(invalid)
            #expect(size.pixels == 72 && size.scale == 1)
        }
        #expect(IOSLargeContent.rasterSize(2).pixels == 144)
        #expect(IOSLargeContent.rasterSize(5).pixels == 216)
        #expect(IOSLargeContent.point(12.5, 44) == Vec2(12.5, 44))
        #expect(IOSLargeContent.point(.nan, 44) == nil)
        #expect(IOSLargeContent.point(12.5, .infinity) == nil)
    }

    @Test func cacheIncludesTitleScaleAndIconAndDisabledInteractionSkipsHitTesting() throws {
        let rt = Runtime(state: "Home", viewport: Vec2(60, 60), pixelScale: 1) { title, _ in
            el().key("tab").size(50, 50).largeContent(title)
        }
        _ = rt.frame(at: 0)
        var queries = 0
        func hit() -> LargeContentItem? {
            queries += 1
            return rt.largeContentAt(10, 10)
        }
        #expect(IOSLargeContent.resolve(enabled: false, hit: hit()) == nil)
        #expect(queries == 0)
        let initial = try #require(IOSLargeContent.resolve(enabled: true, hit: hit()))
        let key = IOSLargeContent.CacheKey(initial, scale: 2)
        #expect(key == IOSLargeContent.CacheKey(initial, scale: 2))
        #expect(key != IOSLargeContent.CacheKey(initial, scale: 3))
        rt.update(at: 1) { title, _ in title = "Inbox" }
        _ = rt.frame(at: 1)
        let changed = try #require(hit())
        #expect(changed.nodeID == initial.nodeID)
        #expect(changed.title == "Inbox")
        #expect(key != IOSLargeContent.CacheKey(changed, scale: 2))
        let owned = OwnedIcon(name: "dot", view: 16, body: #"<circle cx="8" cy="8" r="4"/>"#)
        let image = LargeContentItem(nodeID: initial.nodeID, path: initial.path, key: initial.key,
                                     spec: LargeContentSpec("Home", icon: IconSource(owned)))
        #expect(key != IOSLargeContent.CacheKey(image, scale: 2))
    }

    @Test func templatePNGsKeepCoverageForStaticAndOwnedIcons() throws {
        let dot = #"<circle cx="8" cy="8" r="4" fill="currentColor"/>"#
        let icons = [IconSource(SVGIcon(name: "dot", view: 16, body: dot)),
                     IconSource(OwnedIcon(name: "dot", view: 16, body: dot))]
        for (index, icon) in icons.enumerated() {
            let scale = Float(index + 2)
            let png = try #require(IOSLargeContent.iconPNG(icon, scale: scale))
            #expect(png.scale == scale)
            #expect(png.pixels == 72 * Int(scale))
            #expect(Array(png.data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
            let decoded = try pngRGBA8(png.data)
            #expect(decoded.width == png.pixels && decoded.height == png.pixels)
            let center = 4 * ((png.pixels / 2) * png.pixels + png.pixels / 2)
            #expect(Array(decoded.rgba[center ..< center + 4]) == [255, 255, 255, 255])
            #expect(decoded.rgba[3] == 0)
        }
        let empty = IconSource(SVGIcon(name: "empty", view: 16, body: ""))
        #expect(IOSLargeContent.iconPNG(empty, scale: 2) == nil)
    }
}
