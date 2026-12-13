import Testing
@testable import Rune

@Suite("Outside catchers in output and overlay coordinates")
struct LayerShellOutsideFrameTests {
    typealias O = LayerShellOutside
    typealias P = LayerShellPlacement

    private func layout(_ anchor: P.Anchor, _ width: UInt32 = 180, _ height: UInt32 = 100,
                        margins: P.Margins = .init(7, 11, 13, 17)) -> OverlayFrameLayout {
        var result = OverlayFrameLayout()
        result.recordPlace(.init(width: width, height: height, anchor: anchor, margins: margins,
                                 exclusiveZone: 0, origin: nil))
        return result
    }

    @Test func anchorOriginsUseTheActualConfiguredAxisAndKeepHalfPoints() {
        for mask in 0..<16 {
            let anchor = P.Anchor(top: mask & 1 != 0, bottom: mask & 2 != 0,
                                  left: mask & 4 != 0, right: mask & 8 != 0)
            let p = layout(anchor).originInCatcher((881, 401))
            #expect(p.x == (anchor.left ? 17 : anchor.right ? 690 : 350.5))
            #expect(p.y == (anchor.top ? 7 : anchor.bottom ? 288 : 150.5))
        }

        let centered = layout(.none).originInCatcher((881, 401))
        #expect(O.growHoleAt([0, 0, 10, 8], origin: centered, bounds: (881, 401)) == [350, 150, 11, 9])
        #expect(O.growHoleAt([0, 0, 1, 1], origin: SIMD2(.infinity, 0), bounds: (50, 50)) == nil)
        var stretched = layout(.init(top: false, bottom: true, left: true, right: true), 0, 40)
        stretched.recordConfigure(width: 520, height: 77)
        #expect(stretched.originInCatcher((800, 600)) == SIMD2(17, 510))
        stretched.recordPlace(.init(width: 0, height: 42, anchor: stretched.anchor, margins: stretched.margins,
                                     exclusiveZone: 0, origin: nil))
        #expect(stretched.effectiveSize == SIMD2(520, 42))
        #expect(stretched.originInCatcher((800, 600)) == SIMD2(17, 545))
    }

    @Test func signedSpanMarginsFollowAllEdgesWithoutUsingStaleSize() {
        for edge in [ScreenEdge.top, .right, .bottom, .left] {
            var frame = OverlayFrameLayout()
            let at = OverlayGeometry.Placement(size: Vec2(82, 53), edge: edge, margin: 3, inset: 5)
            let layer = WaylandLayerConfig(spanEdge: true, spanInsets: (-9, 27))
            let geometry = P.computeWith(at: at, placement: nil, layer: layer, outputArea: (200, 150), pointerAnchor: nil)
            frame.recordPlace(geometry)
            let hole = OutsideArea(holes: [[4, 4, 15, 15]])
            let active = CatcherHoleContext(frame: .overlay, layout: frame, overlayOutput: 3)
            let area = O.areaForCatcher(hole, context: active, targetOutput: 3, catcherSize: (200, 150))
            let expected: O.IRect
            switch edge {
            case .top: expected = [0, 7, 10, 15]
            case .bottom: expected = [0, 98, 10, 15]
            case .left: expected = [7, 0, 15, 10]
            case .right: expected = [119, 0, 15, 10]
            }
            #expect(O.normalizeArea(bounds: (200, 150), area: area) == [expected])
        }
    }

    @Test func negativeAndExtendedHolesClipToCatcherRatherThanOverlay() {
        let anchored = P.Anchor(top: false, bottom: true, left: false, right: true)
        let frame = layout(anchored, 180, 100, margins: .init(0, 20, 10, 0))
        let area = OutsideArea(holes: [[-70, -20, 400, 220]], bands: [0, 0, 4.1, 0])
        var context = CatcherHoleContext(frame: .overlay, layout: frame, overlayExclusiveZone: -1, overlayOutput: 5)
        func normalized(_ output: UInt32) -> [O.IRect] {
            let input = O.areaForCatcher(area, context: context, targetOutput: output, catcherSize: (1000, 600))
            return O.normalizeArea(bounds: (1000, 600), area: input)
        }
        let bottom: O.IRect = [0, 595, 1000, 5]
        #expect(normalized(5) == [bottom, [730, 470, 270, 130]])
        #expect(normalized(2) == [bottom])
        #expect(O.catcherExclusiveZone(-1) == -1)
        #expect(O.catcherExclusiveZone(0) == 0)
        #expect(O.catcherExclusiveZone(32) == 0)
        var warned = false
        #expect(!context.takeReserveWarning(&warned, holes: area.holes))
        context.overlayExclusiveZone = 19
        #expect(normalized(5) == [bottom])
        #expect(!context.takeReserveWarning(&warned, holes: []))
        #expect(context.takeReserveWarning(&warned, holes: area.holes))
        #expect(!context.takeReserveWarning(&warned, holes: area.holes))
        context.frame = .catcher
        #expect(normalized(5) == [bottom, [0, 0, 330, 200]])
    }

    @Test func cssBandsRoundTowardTheInteriorAndCoverExactlyTheExclusions() {
        #expect(O.growBands([1.1, 2.3, 10.2, 0.01], bounds: (1000, 600)) == [
            [0, 0, 1000, 2], [997, 0, 3, 600], [0, 589, 1000, 11], [0, 0, 1, 600],
        ])
        #expect(O.growBands([.infinity, -.infinity, -0.1, .nan], bounds: (1000, 600)) == [nil, nil, nil, nil])
        #expect(O.growBands([.leastNormalMagnitude, 0, 0, 0], bounds: (1000, 600))[0] == [0, 0, 1000, 1])
        #expect(O.growBands([0, 10, 20, 0], bounds: (.max, .max))[1] == [Int32.max - 10, 0, 10, .max])
        let bounds: (UInt32, UInt32) = (28, 19)
        for bands: SIMD4<Float> in [.zero, [1.1, 4, 2.3, 3.5], [.greatestFiniteMagnitude, 1, 0, 0]] {
            let area = O.AreaRef(holes: [[-4, 2, 14, 10], [9, 10, 5, 6], [14, 0, 14, 12], [.nan, 1, 5, 4]],
                                 bands: bands, holeOrigin: SIMD2(0.5, -0.5))
            let holes = O.normalizeArea(bounds: bounds, area: area)
            let pieces = O.subtractArea(bounds: bounds, area: area)
            var errors = 0
            for y in Int32(0)..<19 {
                for x in Int32(0)..<28 {
                    let wanted = O.pointOutsideHoles(bounds: bounds, grownHoles: holes, x: Float(x), y: Float(y))
                    let matches = pieces.filter { x >= $0[0] && x < $0[0] + $0[2] && y >= $0[1] && y < $0[1] + $0[3] }
                    if matches.count != (wanted ? 1 : 0) { errors += 1 }
                }
            }
            #expect(errors == 0)
        }
    }

    @Test func outputsSortedDeduplicatedAndLayerPinSurvivesOwnerChanges() {
        #expect(O.targetOutputs(allOutputs: true, overlayOutput: nil, connectedOutputs: [3, 1, 3, 5]) == [1, 3, 5])
        #expect(O.targetOutputs(allOutputs: false, overlayOutput: 7, connectedOutputs: [3, 5]) == [7])
        #expect(O.targetOutputs(allOutputs: false, overlayOutput: nil, connectedOutputs: [3]).isEmpty)
        let menu = OverlaySpec(name: "menu", size: Vec2(40, 20), makeState: { 0 }) { _, _ in el() }
            .outsideAllOutputs().outsideHoleFrame(.overlay).outsideLayer(.bottom)
            .outside("menu-catcher") { _, _, tx in tx.closeWindow() }.waylandLayer(.top)
        #expect(menu.options.outsideNamespace == "menu-catcher")
        #expect(menu.options.outsideHoleFrame == .overlay && menu.options.outsideAllOutputs)
        #expect(O.catcherLayer(menu.options.waylandLayer.layer, override: menu.options.outsideLayer) == .bottom)
        #expect(O.catcherLayer(.top, override: menu.outsideLayer(nil).options.outsideLayer) == .top)
    }

    private struct Wire: LayerShellOutsideWire {
        var creates = 0, maps = 0, updates = 0, destroys = 0
        mutating func createCatcher(output: UInt32, namespace: String) -> Bool { creates += 1; return true }
        mutating func mapCatcher(width: UInt32, height: UInt32, inputRects: [O.IRect]) -> Bool { maps += 1; return true }
        mutating func updateCatcherRegion(_ inputRects: [O.IRect]) { updates += 1 }
        mutating func destroyCatcher() { destroys += 1 }
    }

    @Test func onlyAffectedCatcherRegionsChangeAndContactsSurviveAwayFromHoles() {
        var wire = Wire()
        var catcher = LayerShellOutsideCatcher(namespace: "outside", area: .init(holes: [[0, 0, 18, 12]]))
        var frame = layout(.init(top: false, bottom: true, left: false, right: true))
        func sync() -> Bool {
            catcher.holeContext = .init(frame: .overlay, layout: frame, overlayOutput: 4)
            return catcher.reconcile(overlayReady: true, closing: false, output: 4, protocolsAvailable: true, wire: &wire)
        }
        #expect(sync())
        #expect(catcher.configured(width: 1000, height: 600, wire: &wire))
        #expect(catcher.grownHoles == [[809, 487, 18, 12]])
        #expect(!sync())
        #expect(catcher.configured(width: 900, height: 520, wire: &wire))
        #expect(catcher.grownHoles == [[709, 407, 18, 12]])
        #expect(catcher.stepGesture(.touchDown(id: 1, x: 160, y: 260)).isEmpty)
        frame.recordConfigure(width: 195, height: 117)
        #expect(sync())
        #expect(catcher.grownHoles == [[694, 390, 18, 12]])
        #expect(catcher.stepGesture(.touchUp(id: 1)) == [.primary])
        #expect(catcher.stepGesture(.touchDown(id: 2, x: 150, y: 505)).isEmpty)
        catcher.setOutside(OutsideArea(bands: [0, 0, 20, 0]))
        #expect(sync())
        #expect(catcher.stepGesture(.touchUp(id: 2)).isEmpty)
        #expect(catcher.stepGesture(.touchDown(id: 3, x: 150, y: 440)).isEmpty)
        #expect(catcher.configured(width: 900, height: 450, wire: &wire))
        #expect(catcher.stepGesture(.touchUp(id: 3)).isEmpty)
        #expect(wire.creates == 1 && wire.maps == 3 && wire.updates == 2)
        let ended = catcher.end(wire: &wire)
        #expect(ended)
        #expect(wire.destroys == 1)
    }
}

extension LayerShellOutsideFrameTests {
    @Test func inputRegionSpansTheSignedProtocolRange() {
        let input: [SIMD4<Float>] = [
            [-2e9, -1.5e9, 2e9, 1.5e9], [-.infinity, -10.2, .infinity, 20.4],
            [10.2, 4.8, 30.1, 14.2], [10, 10, 10, 20], [20, 10, 10, 20], [.nan, 0, 10, 10],
        ]
        #expect(input.compactMap(P.inputRect) == [
            [-2_000_000_000, -1_500_000_000, .max, .max], [.min, -11, .max, 32], [10, 4, 21, 11],
        ])
    }
}
