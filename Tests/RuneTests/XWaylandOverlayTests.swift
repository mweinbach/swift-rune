// SPDX-License-Identifier: MIT
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("XWayland overlay ownership and coordinate spaces")
struct XWaylandOverlayTests {
    @Test func fractionalLayerBackingPreservesLogicalInputAtEveryScale() {
        for raw: UInt32 in [120, 150, 180, 210, 240] {
            let units = XWaylandOverlayScale(gtkScale: 2, desktop: nil, fractional120: raw)
            #expect(units.scale == Float(raw) / 120)
            #expect(units.size(180, 100) == Vec2(180, 100))
            #expect(units.point(119.5, 67.5) == Vec2(119.5, 67.5))
        }
        #expect(XWaylandOverlayScale(gtkScale: 2, desktop: nil, fractional120: 0).scale == 2)
    }

    @Test func prewarmAndInputChangesStayInertBeforeMapping() {
        for mode in [OverlayInput.none, .all, .regions] {
            var state = XWaylandOverlayInput(input: mode, hasWake: true)
            #expect(!state.shown && !state.watching && !state.acceptsRegions)
            #expect(state.active == .none)
            let shown = state.show()
            #expect(shown)
            #expect(state.active == mode)
            #expect(state.watching == (mode != .none))
            #expect(state.acceptsRegions == (mode == .regions))
            let repeated = state.show()
            #expect(!repeated)
            state.hide()
            #expect(!state.shown && !state.watching && !state.acceptsRegions)
            #expect(state.active == .none)
        }

        var interactive = XWaylandOverlayInput(input: .regions, hasWake: true)
        interactive.setInput(.all)
        #expect(interactive.active == .none)
        let opened = interactive.show()
        #expect(opened)
        #expect(interactive.watching && interactive.active == .all)
        interactive.hide()
        interactive.setInput(.none)
        let reopened = interactive.show()
        #expect(reopened)
        #expect(!interactive.watching)
        interactive.setInput(.regions)
        #expect(interactive.watching && interactive.acceptsRegions)
        interactive.setInput(.none)
        #expect(interactive.watching && !interactive.acceptsRegions)
    }

    @Test func aClickThroughSurfaceCannotAcquireASourceAfterCreation() {
        for (input, wake) in [(OverlayInput.none, true), (.all, false), (.regions, false)] {
            var state = XWaylandOverlayInput(input: input, hasWake: wake)
            state.setInput(.all)
            let shown = state.show()
            #expect(shown)
            state.setInput(.regions)
            #expect(!state.watching && !state.acceptsRegions && state.active == .none)
        }
        for mode in [OverlayInput.none, .all, .regions] {
            #expect(OverlayKeys.xwaylandAllowed(input: mode, keyPolicy: .none, optIn: true))
            #expect(OverlayKeys.xwaylandAllowed(input: mode, keyPolicy: .none, optIn: false) == (mode == .none))
            for policy in [OverlayKeyPolicy.nonActivating, .activating, .exclusive] {
                #expect(!OverlayKeys.xwaylandAllowed(input: mode, keyPolicy: policy, optIn: true))
            }
        }
    }

    @Test func actualXWindowSizeControlsBothHitTestingAndDrawableExtent() {
        let scaled = XWaylandOverlayScale(gtkScale: 1, desktop: 2)
        let actual = scaled.size(3072, 1920)
        #expect(actual == Vec2(1536, 960))
        #expect(XWaylandOverlaySizing.needsRescale(
            configuredPx: (1920, 1200), viewport: Vec2(960, 600), liveScale: 2,
            actual: actual, scale: 2, maxDim: 8192))

        struct State { var moves = [Vec2](); var presses = 0 }
        let rt = Runtime(state: State(), viewport: Vec2(960, 600)) { state, _ in
            el().key("canvas").sizeFull().hit()
                .onPointerMove { value, move, _ in value.moves.append(move.window) }
                .onClick { value, _ in value.presses += 1 }
        }
        rt.nativeOverlay = true
        rt.setViewport(actual, pixelScale: 2)
        _ = rt.frame(at: 0)
        #expect(rt.hitRegions() == [SIMD4(0, 0, 1536, 960)])
        #expect(!XWaylandOverlaySizing.needsRescale(
            configuredPx: (3072, 1920), viewport: rt.windowViewport(), liveScale: 2,
            actual: actual, scale: 2, maxDim: 8192))
        let point = scaled.point(3000, 1880)
        rt.pointerMove(to: point, at: 0.01)
        rt.pointerDown(at: point, at: 0.02)
        rt.pointerUp(at: point, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.moves.contains(Vec2(1500, 940)))
        #expect(rt.state.presses == 1)
    }

    @Test func fractionalDesktopDpiIsAppliedOnce() {
        let xft = XWaylandMonitorSelection.parseXftScale("Xft.dpi: 120")
        #expect(xft == 1.25)
        let gtk1 = XWaylandOverlayScale(gtkScale: 1, desktop: xft)
        let gtk2 = XWaylandOverlayScale(gtkScale: 2, desktop: xft)
        #expect(gtk1.size(1920, 1200) == gtk2.size(960, 600))
        #expect(gtk1.size(1920, 1200) == Vec2(1536, 960))
        #expect(XWaylandOverlayScale(gtkScale: 1, desktop: .nan).size(1920, 1200) == Vec2(1920, 1200))
    }
}
