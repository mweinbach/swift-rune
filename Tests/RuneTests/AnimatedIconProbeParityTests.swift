import Testing
@testable import Rune

@Suite("Animated icon forward probes")
struct AnimatedIconProbeParityTests {
    private let fast = SVGIcon(viewBox: 24, body: """
        <svg viewBox="0 0 24 24">
          <rect x="10" y="2" width="4" height="10" rx="2" fill="currentColor">
            <animateTransform attributeName="transform" type="rotate" from="0 12 12" to="360 12 12"
                              dur="0.5s" repeatCount="indefinite"/>
          </rect>
        </svg>
        """)
    private let slow = SVGIcon(viewBox: 24, body: """
        <svg viewBox="0 0 24 24">
          <rect x="2" y="2" width="20" height="20" fill="currentColor">
            <animate attributeName="opacity" values="0.50;0.54" dur="10s" repeatCount="1" fill="freeze"/>
          </rect>
        </svg>
        """)

    private func coverage(_ system: TextSystem, _ icon: SVGIcon, px: Int, time: Double) throws -> [UInt8] {
        _ = system.iconKind(icon)
        return try #require(system.animatedIcons.renderCoverage(icon, pixelSize: px, at: time)).coverage
    }

    private func tile(_ atlas: GlyphAtlas, _ q: AnimatedIconQuad) throws -> [UInt8] {
        let entry = q.entry
        let page = Int(entry.page)
        let bytes = try #require(atlas.pageData(page))
        let width = atlas.atlases[page].width
        var result: [UInt8] = []
        result.reserveCapacity(entry.pixelSize.x * entry.pixelSize.y)
        for row in 0..<entry.pixelSize.y {
            let start = (row + entry.pixelOrigin.y) * width + entry.pixelOrigin.x
            result.append(contentsOf: bytes[start..<(start + entry.pixelSize.x)])
        }
        return result
    }

    private func wake(_ q: AnimatedIconQuad) -> Double? {
        if case .waitingUntil(let t) = q.state { return t }
        return nil
    }

    @Test(arguments: [false, true])
    func cachedCoverageSkipsRedundantDraws(_ inPlace: Bool) throws {
        let atlas = GlyphAtlas(width: 256, height: 256)
        let system = TextSystem(glyphAtlas: atlas)
        let reference = TextSystem()
        let start = try #require(system.animatedIconQuad(fast, pixelSize: 32, at: 0, scopeID: 1))
        #expect(system.animatedIconRasterizations == 2)
        #expect(system.animatedIcons.cachedProbeCount == 1)
        #expect(system.animatedIcons.cachedCoverageBytes == 2 * 32 * 32)
        var t = try #require(wake(start))
        for index in 0...10 {
            atlas.rowsUploaded(page: 0, rows: (0, 256))
            let before = system.animatedIconRasterizations
            let frame = inPlace
                ? system.animatedIconQuadInPlace(fast, pixelSize: 32, at: t, scopeID: 1)
                : system.animatedIconQuad(fast, pixelSize: 32, at: t, scopeID: 1)
            let q = try #require(frame)
            #expect(system.animatedIconRasterizations - before == (index == 0 ? 0 : 1))
            #expect(q.changed)
            #expect(try tile(atlas, q) == coverage(reference, fast, px: 32, time: t))
            t = try #require(wake(q))
        }
        for time in [9.7, 0.04, 5.0, 0.32] {
            let jump = try #require(system.animatedIconQuadInPlace(fast, pixelSize: 32, at: time, scopeID: 1))
            #expect(try tile(atlas, jump) == coverage(reference, fast, px: 32, time: time))
        }
    }

    @Test func slowRampReusesLastForwardProbe() throws {
        let atlas = GlyphAtlas(width: 256, height: 256)
        let system = TextSystem(glyphAtlas: atlas)
        let reference = TextSystem()
        let step = try #require(AnimRate.iconDefault.stepSecs)
        var current: Double = 0
        for _ in 0..<20 {
            let q = try #require(system.animatedIconQuad(slow, pixelSize: 24, at: current, scopeID: 1))
            let t = try #require(wake(q))
            atlas.rowsUploaded(page: 0, rows: (0, 256))
            if (2..<SVGAnimatedIcons.maxPixelProbes).contains(Int(((t - current) / step).rounded())) {
                #expect(system.animatedIcons.cachedProbeCount == 1)
                let before = system.animatedIconRasterizations
                let next = try #require(system.animatedIconQuad(slow, pixelSize: 24, at: t, scopeID: 1))
                let after = try #require(wake(next))
                #expect(system.animatedIconRasterizations - before == Int(((after - t) / step).rounded()))
                #expect(try tile(atlas, next) == coverage(reference, slow, px: 24, time: t))
                return
            }
            current = t
        }
        Issue.record("Expected the slowly changing opacity to need more than one probe")
    }

    @Test func currentSlotsAreProtectedUntilTheNextFrame() throws {
        let system = TextSystem(glyphAtlas: GlyphAtlas(width: 1024, height: 1024))
        let cache = system.animatedIcons
        for n in 1...SVGAnimatedIcons.maxSlots {
            let q = system.animatedIconQuad(slow, pixelSize: 8, rate: .displayRate, at: 0, scopeID: UInt64(n))
            #expect(q != nil)
        }
        #expect(cache.cachedSlotCount == SVGAnimatedIcons.maxSlots)
        #expect(cache.cachedCoverageBytes == SVGAnimatedIcons.maxSlots * 64)
        #expect(system.animatedIconQuad(slow, pixelSize: 8, rate: .displayRate, at: 0, scopeID: 1024) == nil)
        system.beginIconFrame()
        #expect(system.animatedIconQuad(slow, pixelSize: 8, rate: .displayRate, at: 0, scopeID: 1024) != nil)
        #expect(cache.cachedSlotCount == SVGAnimatedIcons.maxSlots)
        #expect(!system.iconAnimSlotsReady(slow, pixelSize: 8, rate: .displayRate, scopeID: 1))
        #expect(system.iconAnimSlotsReady(slow, pixelSize: 8, rate: .displayRate, scopeID: 2))
        cache.trimUnused()
        #expect(cache.cachedSlotCount == 1)
        #expect(cache.cachedCoverageBytes == 64)
    }

    @Test func nestedOpacityLayersKeepBuffersButResetTheirPixels() throws {
        let icon = SVGIcon(viewBox: 24, body: """
        <svg viewBox="0 0 24 24"><g opacity="0.7">
          <g opacity="0.5"><circle cx="9" cy="12" r="6" fill="currentColor">
            <animate attributeName="cx" values="6;18;6" dur="1s" repeatCount="indefinite"/>
          </circle></g>
          <g opacity="0.4"><rect x="6" y="6" width="12" height="12" fill="currentColor">
            <animate attributeName="opacity" values="0.2;0.9;0.2" dur="1s" repeatCount="indefinite"/>
          </rect></g>
        </g><g opacity="0.6"><circle cx="15" cy="12" r="5" fill="currentColor"/></g></svg>
        """)
        let system = TextSystem()
        var first: [Int]?
        for (px, time) in [(48, 0.0), (16, 0.25), (32, 0.5), (48, 0.75), (24, 0.9)] {
            let frame = try #require(system.animatedIconQuad(icon, pixelSize: px, at: time))
            #expect(try tile(system.glyphAtlas, frame) == coverage(TextSystem(), icon, px: px, time: time))
            let sizes = system.animatedIcons.opacityLayerCapacities
            #expect(sizes.count == 2)
            #expect(sizes.allSatisfy { $0 >= 48 * 48 })
            if let first { #expect(sizes == first) }
            else { first = sizes }
        }
        system.animatedIcons.trimUnused()
        #expect(system.animatedIcons.opacityLayerCapacities.isEmpty)
    }

    @Test func maskReleasePreservesPlansAndTrimmingKeepsActiveProbes() throws {
        let system = TextSystem()
        let cache = system.animatedIcons
        #expect(system.iconKind(fast) == .animatedMono)
        let planBytes = cache.gaugeBytes
        #expect(planBytes > 0)
        _ = try #require(system.animatedIconQuad(fast, pixelSize: 32, at: 0))
        #expect(cache.gaugeBytes >= planBytes + 2 * 32 * 32)
        system.trimUnused()
        #expect(cache.cachedProbeCount == 1)
        #expect(cache.gaugeBytes == planBytes + 2 * 32 * 32)
        system.rest()
        #expect(cache.cachedProbeCount == 0)
        #expect(cache.cachedSlotCount == 1)
        system.releaseMasks()
        #expect(cache.gaugeBytes == planBytes)
        #expect(cache.cachedSlotCount == 0)
        #expect(cache.hasPlan(fast))
        #expect(system.animatedIconQuad(fast, pixelSize: 32, at: 0.4) != nil)
    }

    @Test func trimDropsSpeculativeCoverageIndependently() throws {
        let system = TextSystem()
        let cache = system.animatedIcons
        _ = try #require(system.animatedIconQuad(fast, pixelSize: 32, at: 0))
        #expect(cache.cachedProbeCount == 1)
        cache.trimUnused()
        #expect(cache.cachedProbeCount == 0)
        #expect(cache.cachedSlotCount == 1)
        #expect(cache.cachedCoverageBytes == 32 * 32)
        system.beginIconFrame()
        cache.trimUnused()
        #expect(cache.cachedSlotCount == 0)
        #expect(cache.cachedCoverageBytes == 0)
    }
}
