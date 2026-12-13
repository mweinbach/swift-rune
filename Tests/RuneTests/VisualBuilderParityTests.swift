import Testing
@testable import Rune

@Suite("Visual builders preserve one canonical overlay")
struct VisualBuilderParityTests {
    @Test func mutatingPaintSettersPreserveTheOriginalAndClearOverrides() {
        let original: El<Void> = el().borderSides(left: 5, color: .white).clipX()
        var changed = original
        changed.setFill(.black)
        changed.setRadius(-4)
        changed.setOpacity(2)
        changed.setBorder(2, .black)
        changed.setClipSoft(4)
        changed.setMaskLinear(0, [(0, 0), (1, 1)])
        let value = original.fill(.black).radius(-4).opacity(2).border(2, .black)
            .clipSoft(4).maskLinear(0, [(0, 0), (1, 1)])
        #expect(changed.background == value.background)
        #expect(changed.corners == .all(-4))
        #expect(changed.opacity == 1)
        #expect(changed.borderSides == nil)
        #expect(changed.borderWidth == 2)
        #expect(changed.borderColor == value.borderColor)
        #expect(changed.clipFade == value.clipFade)
        #expect(changed.mask == value.mask)
        #expect(original.borderSides?.left == 5)
        #expect(original.mask == nil)
    }

    private func background(_ element: El<Void>) -> String? {
        var declarations = [ExportNode.Declaration]()
        HTMLCSSExporter.paint(element, size: (200, 80), reducedTransparency: false, into: &declarations)
        return declarations.first { $0.property == "background" }?.value
    }

    @Test func sortedStopsAreBoundedStableAndDoNotKeepAWholeLargeInput() throws {
        var high = GradientStop(.black, at: 1)
        var low = GradientStop(.white, at: 0)
        high.offset = 4
        low.offset = -4
        let normalized = try #require(normalizeGradientStops([
            high, GradientStop(.black, at: .infinity), GradientStop(.white, at: .nan),
            GradientStop(.black, at: 0.3), low, GradientStop(.white, at: 0.3)
        ]))
        #expect(normalized.map(\.offset) == [0, 0.3, 0.3, 1])
        #expect(normalized.map(\.color) == [.white, .black, .white, .black])
        #expect(normalizeGradientStops([GradientStop(.black, at: -.infinity)]) == nil)
        let one = try #require(normalizeGradientStops([GradientStop(.black, at: 0.8)]))
        #expect(one.map(\.offset) == [0, 1])
        #expect(one[0].color == one[1].color)

        let raw = (0..<4_096).reversed().map { GradientStop(.black, at: Float($0) / 4_096) }
        let stops = try #require(normalizeGradientStops(raw))
        #expect(stops.count == 16)
        #expect(stops.last?.offset == 15 / Float(4_096))
        #expect(stops.capacity < 32)
        let mask = try #require(LinearMask(angle: 0, stops: raw.map { ($0.offset, $0.offset) }))
        #expect(mask.stops.map(\.0) == stops.map(\.offset))
        #expect(mask.stops.capacity < 32)
    }

    @Test func gradientKindsReplaceOneAnotherForPaintAndHTML() throws {
        let stops: [(Float, Color)] = [(1, .black), (0.43, .transparent), (0, .white)]
        let circle: El<Void> = el().radialGradient(center: Vec2(0.25, 0.75), radius: Vec2(100, 20), stops: stops)
        let css = try #require(background(circle))
        #expect(css.contains("radial-gradient(50% 25% at 25% 75%"))
        #expect(css.contains("43%"))
        #expect(circle.gradientOverlayStops?.count == 3)
        let linear = circle.linearGradient(angle: .pi, stops: stops)
        #expect(linear.runtimeExtra(RenderExtrasKey.radialGradient) == nil)
        #expect(background(linear)?.contains("linear-gradient(180deg,") == true)
        #expect(LayoutObserverTraits(linear).contains(.extraCommitColor))
        let conic = linear.conicGradient(fromAngle: 0, stops: stops)
        #expect(conic.runtimeExtra(RenderExtrasKey.linearGradient) == nil)
        #expect(background(conic)?.contains("conic-gradient(") == true)
        #expect(conic.radialGradient(center: .zero, radius: 0, stops: stops).gradientOverlayStops == nil)
        #expect(circle.linearGradient(angle: .nan, stops: stops).gradientOverlayStops == nil)
        #expect(linear.conicGradient(fromAngle: .infinity, stops: stops).gradientOverlayStops == nil)
    }

    @Test func switchingImagePlacementRemovesStaleWrappingAndWebSources() {
        let a = Pixels(), b = Pixels()
        let tiled: El<Void> = el().pixelsTile(a, tile: [60, 30])
        let fitted = tiled.pixelsFit(b, .fit)
        #expect(tiled._cold?.pixelsWrap != nil)
        #expect(fitted._cold?.pixelsWrap == nil)
        #expect(fitted.pixelsFitMode == .fit)
        let embedded = fitted.webImage("asset://icon")
        #expect(embedded.pixelsPayload == nil)
        #expect(embedded.pixels(a)._cold?.webImageUrl == nil)
        #expect(embedded.pixelsFit(a, .fill)._cold?.webImageUrl == nil)
        #expect(tiled.pixels(b)._cold?.pixelsWrap == nil)
        #expect(fitted.pixelsTile(a, tile: [12, 5]).pixelsFitMode == nil)
    }

    @Test func opacityCreatesASlotAndPackedNaNsCanCompareEqual() throws {
        let element: El<Void> = el().effectAppliesOpacity()
        let slot = try #require(element.runtimeExtra(RenderExtrasKey.effectSpec) as? RenderEffectSpec)
        #expect(slot.id == 0)
        #expect(element._cold?.effectAppliesOpacity == true)
        let payload = SIMD4<Float>(Float(bitPattern: 0x7FC00005), 1, 2, 3)
        let marked = element.effectData(payload).effect(32).effectBleed(-1)
        let first = try #require(marked.runtimeExtra(RenderExtrasKey.effectSpec) as? RenderEffectSpec)
        #expect(first.id == 32)
        #expect(first.bleed == 0)
        #expect(first == first)
        var other = first
        other.data[0] = Float(bitPattern: 0x7FC00006)
        #expect(first != other)
    }
}
