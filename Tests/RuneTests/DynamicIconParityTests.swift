import Testing
@testable import Rune
import RuneMotion

@Suite("Runtime icon registration and cache lifetimes")
struct DynamicIconParityTests {
    private let path = #"<path d="M2 8l4 4 8-8" stroke="currentColor" fill="none"/>"#
    private let doc = #"<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="5" fill="currentColor"/></svg>"#
    private let animation = #"<svg viewBox="0 0 16 16"><rect x="2" y="2" width="12" height="12"><animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="indefinite"/></rect></svg>"#

    @Test func staticAndOwnedSourcesShareCoverageWithoutSharingIdentity() throws {
        let check = SVGIcon(name: "check", view: 16, body: path)
        let original = IconSource(check)
        let owned = OwnedIcon.fromParts("check", view: 16, body: path)
        let dynamic = IconSource(owned)
        let twin = IconSource(OwnedIcon.fromParts("check", view: 16, body: path))
        #expect(original.isStatic && original.asDynamic == nil)
        #expect(original.asStatic == check)
        #expect(dynamic.isDynamic && dynamic.asStatic == nil)
        #expect(dynamic.asDynamic === owned)
        #expect(dynamic.sameIdentity(IconSource(owned)))
        #expect(!dynamic.sameIdentity(twin))
        #expect(dynamic.cacheKey == .dynamic(owned.id))
        #expect(original.cacheKey != dynamic.cacheKey)
        let coverage = iconCoverage(check, pixelSize: 16)
        #expect(coverage.contains { $0 > 0 })
        #expect(coverage == iconCoverage(original, pixelSize: 16))
        #expect(coverage == owned.coverage(16))
        #expect(owned.coverage(16, strokeScale: 2) != coverage)
        #expect(owned.viewBox?.array == [0, 0, 16, 16])
        let embedded = OwnedIcon.svg("document", doc)
        #expect(embedded.viewBox?.array == [0, 0, 16, 16])
        var detached = dynamic.icon
        detached.viewBox = 24
        #expect(detached.source.isStatic)
        #expect(dynamic.view == 16)
    }

    @Test func admissionRejectsHostileXMLWithoutEviction() throws {
        let cache = DynamicIconCache(limits: .init(maxEntries: 1))
        let id = try cache.registerSVG("circle", doc)
        let valid = try Icon.fromRestrictedSVG("check", #"<svg viewBox="0 0 16 16">"# + path + "</svg>")
        #expect(valid.coverage(16).contains { $0 > 0 })
        let rejected: [(String, SVGDiagnosticKind)] = [
            (#"<!DOCTYPE svg [<!ENTITY lol "lol">]><svg viewBox="0 0 16 16"><path d="M0 0"/></svg>"#, .disallowedProlog),
            (#"<?xml-stylesheet type="text/xsl" href="https://example.invalid/x.xsl"?><svg viewBox="0 0 16 16"/>"#, .disallowedProlog),
            (#"<svg viewBox="0 0 16 16"><g><svg:script>alert(1)</svg:script></g></svg>"#, .disallowedElement),
            (#"<svg viewBox="0 0 16 16"><path d="M0 0" xlink:href="https://example.invalid/x"/></svg>"#, .disallowedAttribute),
            (#"<svg viewBox="0 0 16 16"><path a">b"/></svg>"#, .malformedXML)
        ]
        for (raw, expected) in rejected {
            do {
                _ = try cache.registerSVG("invalid", raw)
                Issue.record("Accepted hostile document \(raw)")
            } catch DynamicIconError.invalidSVG(let diagnostic) {
                #expect(diagnostic.kind == expected)
            }
        }
        #expect(cache.contains(id))
        #expect(cache.evictions == 0)
    }

    @Test func evictionAndStaleSlotsAcrossWindows() throws {
        let cache = DynamicIconCache(limits: .init(maxEntries: 3))
        let a = try cache.registerSVG("a", doc)
        let b = try cache.registerSVG("b", doc)
        let c = try cache.registerSVG("c", doc)
        let mounted = try #require(cache.peek(b))
        #expect(cache.get(a)?.name == "a")
        let d = try cache.registerSVG("d", doc)
        #expect(cache.count == 3 && cache.evictions == 1)
        #expect(!cache.contains(b))
        #expect(cache.contains(a) && cache.contains(c) && cache.contains(d))
        #expect(b.slot == d.slot && b.generation < d.generation)
        #expect(mounted.coverage(16).contains { $0 != 0 })
        let other = DynamicIconCache()
        let peer = try other.registerSVG("a", doc)
        #expect(peer.slot == a.slot && peer.generation > a.generation)
        #expect(other.remove(a) == nil)
        #expect(other.contains(peer) && cache.contains(a))
    }

    @Test func byteLimitsAndCanonicalContent() throws {
        let cache = DynamicIconCache()
        let positive = try cache.registerParts("zero", view: 0, body: path)
        let negative = try cache.registerParts("zero", view: -0.0, body: path)
        #expect(positive == negative)
        let nan = try cache.registerParts("nan", view: .nan, body: path)
        let otherNan = try cache.registerParts("nan", view: Float(bitPattern: 0x7fc01234), body: path)
        #expect(nan == otherNan)
        let plain = try cache.registerParts("café", view: 16, body: path)
        let combining = try cache.registerParts("cafe\u{301}", view: 16, body: path)
        #expect(plain != combining)
        let sample = OwnedIcon(name: "1", view: 16, body: path)
        let limit = sample.approxBytes * 2
        let tight = DynamicIconCache(limits: .init(maxEntries: 20, maxBytes: limit))
        let a = try tight.registerOwned(sample)
        let again = try tight.registerParts("1", view: 16, body: path)
        #expect(a == again && tight.count == 1)
        let b = try tight.registerParts("2", view: 16, body: path)
        let huge = OwnedIcon(name: "large", view: 16, body: String(repeating: "x", count: limit))
        #expect(throws: DynamicIconError.exceedsByteBudget(bytes: huge.approxBytes, maxBytes: limit)) {
            try tight.registerOwned(huge)
        }
        #expect(tight.contains(a) && tight.contains(b))
        let c = try tight.registerParts("3", view: 16, body: path)
        #expect(!tight.contains(a) && tight.contains(b) && tight.contains(c))
        #expect(tight.bytes == limit)
        tight.setLimits(.init(maxEntries: 0))
        #expect(tight.isEmpty)
        #expect(throws: DynamicIconError.zeroCapacity) { try tight.registerOwned(sample) }
    }

    @Test func unloadClearAndTrim() throws {
        let cache = DynamicIconCache(limits: .init(maxEntries: 256, shrinkMinCapacity: 8))
        let ids = try (0..<128).map { try cache.registerParts("plugin/\($0)", view: 16, body: path) }
        let high = cache.slotCapacity
        #expect(high >= 128)
        #expect(cache.gaugeBytes >= cache.bytes)
        cache.retain { id, icon in
            #expect(cache.peek(id) === icon)
            return id.slot.isMultiple(of: 2)
        }
        #expect(cache.count == 64)
        cache.clear()
        #expect(cache.slotCapacity < high && cache.bytes == 0)
        let current = try cache.registerParts("plugin/0", view: 16, body: path)
        #expect(current.slot == 0)
        #expect(current.generation > ids[0].generation)
        #expect(cache.get(ids[0]) == nil && cache.get(current) != nil)
    }

    @Test func textSystemPurgesDerivedEntriesAndBoundsAnimationPlans() throws {
        let text = TextSystem()
        text.setDynamicIconLimits(.init(maxEntries: 1))
        let key = try text.registerDynamicIconSVG("mono", doc)
        let owned = try #require(text.dynamicIcon(key))
        let source = IconSource(owned)
        #expect(text.iconKind(source) == .mono)
        #expect(text.iconQuad(source, pixelSize: 16) != nil)
        #expect(text.glyphAtlas.hasIconKey(source.cacheKey))
        #expect(text.colorIcons.hasDynamicKind(owned.id))
        let colorDoc = ##"<svg viewBox="0 0 16 16"><rect x="2" y="2" width="12" height="12" fill="#336699"/></svg>"##
        let colorID = try text.registerDynamicIconSVG("color", colorDoc)
        #expect(text.dynamicIcon(key) == nil)
        #expect(!text.glyphAtlas.hasIconKey(source.cacheKey))
        #expect(!text.colorIcons.hasDynamicKind(owned.id))
        let color = IconSource(try #require(text.dynamicIcon(colorID)))
        #expect(text.iconKind(color) == .color)
        let image = try #require(text.colorIcon(color, pixelSize: 16))
        #expect(image.width == 16 && image.height == 16)
        #expect(text.removeDynamicIcon(colorID) != nil)

        let first = IconSource(try OwnedIcon.fromRestrictedSVG("spin", animation))
        #expect(text.iconKind(first) == .animatedMono)
        for i in 0..<270 {
            let source = IconSource(try OwnedIcon.fromRestrictedSVG("spin/\(i)", animation))
            #expect(text.iconKind(source) == .animatedMono)
        }
        #expect(text.animatedIconQuad(first, pixelSize: 16, at: 0) != nil)
        for i in 0..<1400 {
            let source = IconSource(OwnedIcon(name: "churn/\(i)", view: 16, body: path))
            _ = text.iconKind(source)
            if i.isMultiple(of: 300) { text.beginIconFrame() }
        }
        #expect(text.colorIcons.dynamicKindCount <= 1024)
    }

    @Test func animatedStrokeScalingKeepsCoverageAndSlotsSeparate() throws {
        let system = TextSystem()
        func line(_ fixed: Bool) -> IconSource {
            let effect = fixed ? #"vector-effect="non-scaling-stroke""# : ""
            let body = """
            <g stroke="currentColor" stroke-width="2" fill="none">
              <line x1="2" y1="8" x2="14" y2="8" \(effect)>
                <animate attributeName="stroke-width" from="2" to="4" dur="1s" repeatCount="indefinite"/>
              </line>
            </g>
            """
            return IconSource(OwnedIcon(name: "line", view: 16, body: body))
        }
        let changing = line(false)
        let fixed = line(true)
        // Classification admits the compiled SMIL plans before sampling the internal evaluator.
        #expect(system.iconKind(changing) == .animatedMono)
        #expect(system.iconKind(fixed) == .animatedMono)
        let normal = iconCoverage(changing, pixelSize: 16)
        let doubled = iconCoverage(changing, pixelSize: 16, strokeScale: 2)
        #expect(normal != doubled)
        #expect(doubled == iconCoverage(changing, pixelSize: 16, strokeScale: 2.001))
        #expect(normal == iconCoverage(fixed, pixelSize: 16, strokeScale: 2))
        let live = try #require(system.animatedIcons.renderCoverage(
            changing.icon, pixelSize: 16, strokeScale: 2, at: 0))
        #expect(live.coverage == doubled)
        let later = try #require(system.animatedIcons.renderCoverage(
            changing.icon, pixelSize: 16, strokeScale: 2, at: 0.5))
        #expect(later.coverage != live.coverage)
        let fixedLater = try #require(system.animatedIcons.renderCoverage(
            fixed.icon, pixelSize: 16, strokeScale: 2, at: 0.5))
        #expect(fixedLater.coverage != later.coverage)
        let first = try #require(system.animatedIconQuad(changing, pixelSize: 16, at: 0))
        #expect(system.iconAnimSlotsReady(changing, pixelSize: 16))
        #expect(!system.iconAnimSlotsReady(changing, pixelSize: 16, strokeScale: 2))
        #expect(system.animatedIconQuadInPlace(changing, pixelSize: 16, strokeScale: 2, at: 0) == nil)
        let second = try #require(system.animatedIconQuad(changing, pixelSize: 16, strokeScale: 2, at: 0))
        #expect(second.entry != first.entry)
        #expect(system.iconAnimSlotsReady(changing, pixelSize: 16, strokeScale: 2.001))
        #expect(system.animatedIconQuadInPlace(changing, pixelSize: 16, strokeScale: 2, at: 0.5) != nil)
    }

    @Test func mountedViewSurvivesRemovalWithoutLeakingSource() throws {
        let system = TextSystem()
        weak var observer: OwnedIcon?
        do {
            let key = try system.registerDynamicIconSVG("temporary", doc)
            let value = try #require(system.dynamicIcon(key))
            observer = value
            let tree: El<Void> = row()
                .child(icon(value, size: 18).key("owned"))
                .child(icon(IconSource(value), size: 20).key("source"))
            system.clearDynamicIcons()
            #expect(system.dynamicIcon(key) == nil)
            let rt = Runtime<Void>(state: (), viewport: Vec2(80, 40)) { _, _ in tree }
            _ = rt.frame(at: 0)
            #expect(rt.element(byKey: "owned")?.rect[2] == 18)
            #expect(rt.element(byKey: "source")?.rect[2] == 20)
            #expect(system.iconQuad(IconSource(value), pixelSize: 16) != nil)
        }
        #expect(observer == nil)
    }
}
