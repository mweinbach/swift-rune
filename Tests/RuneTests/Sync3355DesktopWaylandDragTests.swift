import XCTest
@testable import Rune

/// `99f808675` DragOperation.ask, `31c37f43d` layer-shell overlay DnD policy, `28d905ac6` interior
/// resize bands, and `52f087ad5` XWayland overlay sizing.
final class Sync3355DesktopWaylandDragTests: XCTestCase {

    // MARK: - DragOperation.ask (`drag_out/tests.rs`, `wayland/drag_source/machine_tests.rs`)

    func testDragOffersCopyUnlessToldOtherwiseAndAskIsOptIn() {
        let item = DragItem()
        XCTAssertTrue(item.offers(.copy))
        XCTAssertFalse(item.offers(.move) || item.offers(.link) || item.offers(.ask))
        let askToo = DragItem().allowMove().allow(.ask)
        XCTAssertTrue(askToo.offers(.ask))
        XCTAssertEqual(askToo.operations, [.copy, .move, .ask])
        let askOnly = DragItem().operation(.ask)
        XCTAssertEqual(askOnly.operations, .ask)
        XCTAssertTrue(askOnly.offers(.ask) && !askOnly.offers(.copy))
        XCTAssertFalse(DragOperation.ask.isEmpty)
        XCTAssertFalse(DragOperation([.copy, .move, .link]).contains(.ask))
        XCTAssertNotEqual(DragOperation.ask, .generic)
        XCTAssertEqual(DragOperation([.copy, .ask]).intersection(.ask), .ask)
    }

    func testWaylandDndActionMaskMapsCopyMoveAskAndDropsLink() {
        typealias M = WaylandDragMime
        XCTAssertEqual(M.dndActionMask(.copy), M.dndActionCopy)
        XCTAssertEqual(M.dndActionMask([.copy, .move]), M.dndActionCopy | M.dndActionMove)
        XCTAssertEqual(M.dndActionMask([.copy, .ask]), M.dndActionCopy | M.dndActionAsk)
        XCTAssertEqual(M.dndActionMask(.ask), M.dndActionAsk)
        XCTAssertEqual(M.dndActionMask(.link), M.dndActionNone)
    }

    func testSourceActionAskResolvesOrFallsBackLikeNone() {
        typealias A = WaylandDragSourceMachine.SourceAction
        typealias M = WaylandDragMime
        XCTAssertEqual(A.fromWaylandMask(M.dndActionAsk), .ask)
        XCTAssertEqual(A.fromWaylandMask(M.dndActionAsk | M.dndActionCopy), .copy)
        XCTAssertEqual(A.fromWaylandMask(M.dndActionAsk | M.dndActionMove), .move)
        XCTAssertEqual(A.fromWaylandMask(0), A.none)
        // A compositor that resolves Ask post-drop reports Copy/Move; unresolved Ask falls back.
        XCTAssertEqual(A.ask.finishedOutcome(offeredActions: M.dndActionCopy | M.dndActionMove | M.dndActionAsk), .copied)
        XCTAssertEqual(A.ask.finishedOutcome(offeredActions: M.dndActionMove | M.dndActionAsk), .moved)
        XCTAssertEqual(A.ask.finishedOutcome(offeredActions: M.dndActionAsk), .cancelled)
        XCTAssertEqual(A.move.finishedOutcome(offeredActions: M.dndActionAsk), .moved)
    }

    func testOnImageGetsTheItemsOwnPictureElseTheSnapshot() {
        final class Seen: @unchecked Sendable { var sizes: [UInt32] = [] }
        let seen = Seen()
        let custom = DragImage(width: 2, height: 2, rgba: Data(repeating: 255, count: 16))
        let withCustom = DragItem().text("row").image(custom).onImage { seen.sizes.append($0.width) }
        withCustom.notifyImageShown(nil)
        XCTAssertEqual(seen.sizes, [2])
        let noImage = DragItem().text("row").onImage { seen.sizes.append($0.width) }
        noImage.notifyImageShown(nil)
        XCTAssertEqual(seen.sizes, [2], "without snapshot or custom image, onImage is not called")
        noImage.notifyImageShown(DragImage(width: 8, height: 8, rgba: Data(count: 256)))
        XCTAssertEqual(seen.sizes, [2, 8])
    }

    // MARK: - Layer-shell DnD policy (`layer_shell_machine/dnd_tests.rs`, `drag_out/tests.rs`)

    func testDragSerialRecordsOnlyPressAndTouchDownOnOverlaySurface() {
        var serial = LayerShellDnd.DragSerial()
        XCTAssertNil(serial.serial)
        serial.step(.pointerButton(serial: 10, insideOverlay: false, pressed: true))
        XCTAssertNil(serial.serial)
        serial.step(.pointerButton(serial: 11, insideOverlay: true, pressed: false))
        XCTAssertNil(serial.serial)
        serial.step(.pointerButton(serial: 42, insideOverlay: true, pressed: true))
        XCTAssertEqual(serial.serial, 42)
        serial.step(.pointerButton(serial: 43, insideOverlay: true, pressed: false))
        XCTAssertEqual(serial.serial, 42)
        serial.step(.touchDown(serial: 50, insideOverlay: false))
        XCTAssertEqual(serial.serial, 42)
        serial.step(.touchDown(serial: 77, insideOverlay: true))
        XCTAssertEqual(serial.serial, 77)
        serial.step(.reset)
        XCTAssertNil(serial.serial)
    }

    func testDataDeviceReleaseEnterRoutingAndSync() {
        XCTAssertFalse(LayerShellDnd.usesDataDeviceRelease(version: 0))
        XCTAssertFalse(LayerShellDnd.usesDataDeviceRelease(version: 1))
        XCTAssertTrue(LayerShellDnd.usesDataDeviceRelease(version: 2))
        XCTAssertTrue(LayerShellDnd.usesDataDeviceRelease(version: 3))

        typealias D = LayerShellDnd
        XCTAssertEqual(D.classifyEnter(isOwnSurface: false, wantOverlayPointer: true, mutedSelfDrag: false), .foreignSurface)
        XCTAssertEqual(D.classifyEnter(isOwnSurface: false, wantOverlayPointer: false, mutedSelfDrag: false), .foreignSurface)
        XCTAssertEqual(D.classifyEnter(isOwnSurface: false, wantOverlayPointer: true, mutedSelfDrag: true), .foreignSurface)
        XCTAssertEqual(D.classifyEnter(isOwnSurface: true, wantOverlayPointer: false, mutedSelfDrag: false), .rejectOwnSurface)
        XCTAssertEqual(D.classifyEnter(isOwnSurface: true, wantOverlayPointer: true, mutedSelfDrag: true), .rejectOwnSurface)
        XCTAssertEqual(D.classifyEnter(isOwnSurface: true, wantOverlayPointer: true, mutedSelfDrag: false), .acceptOwnSurface)

        func sync(_ a: Bool, _ b: Bool, _ c: Bool, _ d: Bool, _ e: Bool) -> D.DataDeviceSync {
            D.syncDataDevice(hasDevice: a, wantOverlayPointer: b, hasSeat: c, hasManager: d, surfaceLive: e)
        }
        XCTAssertEqual(sync(false, true, true, true, true), .create)
        XCTAssertEqual(sync(true, true, true, true, true), .keep)
        XCTAssertEqual(sync(false, false, true, true, true), .keep)
        XCTAssertEqual(sync(false, true, false, true, true), .keep)
        XCTAssertEqual(sync(false, true, true, false, true), .keep)
        XCTAssertEqual(sync(false, true, true, true, false), .keep)
        XCTAssertEqual(sync(true, false, true, true, true), .destroy)
        XCTAssertEqual(sync(true, true, false, true, true), .destroy)
        XCTAssertEqual(sync(true, true, true, true, false), .destroy)
    }

    func testSupportedOverlayReflectsDesktopPlatformsAndBackingCapabilities() {
        #if os(macOS) || os(Windows) || os(Linux)
        let expected = true
        #else
        let expected = false
        #endif
        XCTAssertEqual(LayerShellDnd.supportedOverlay, expected)
        XCTAssertFalse(LayerShellDnd.supportedOverlayBacking(waylandLayer: false, xwayland: true, waylandToplevel: false))
        XCTAssertFalse(LayerShellDnd.supportedOverlayBacking(waylandLayer: false, xwayland: false, waylandToplevel: true))
        XCTAssertEqual(LayerShellDnd.supportedOverlayBacking(waylandLayer: true, xwayland: false, waylandToplevel: false), expected)
    }

    // MARK: - Interior resize bands (`resize_edges_tests.rs`, `titlebar/linux_tests.rs`)

    func testResizeEdgesDefaultsToAutoAndAppAndWindowSpecApplyIt() {
        XCTAssertEqual(ResizeEdges.default, .auto)
        let app = App(size: Vec2(800, 600), state: 0) { _, _ in el() }
        XCTAssertEqual(app.resizeEdgesValue, .auto)
        XCTAssertEqual(app.resizeEdges(.never).resizeEdgesValue, .never)
        XCTAssertEqual(app.resizeEdges(.always).resizeEdges(.never).resizeEdgesValue, .never)
    }

    func testNoGrabCompositorDetectsNiriFromSocketOrDesktop() {
        typealias R = ResizeBands
        XCTAssertTrue(R.isNoGrabCompositor(niriSocket: "/run/user/1000/niri.sock", xdgCurrentDesktop: nil))
        XCTAssertFalse(R.isNoGrabCompositor(niriSocket: "  ", xdgCurrentDesktop: nil))
        XCTAssertTrue(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "niri"))
        XCTAssertTrue(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "GNOME: NiRi"))
        XCTAssertFalse(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "KDE"))
        XCTAssertFalse(R.isNoGrabCompositor(niriSocket: nil, xdgCurrentDesktop: "niri-like"))
        XCTAssertFalse(R.isNoGrabCompositor(niriSocket: "", xdgCurrentDesktop: "labwc:wlroots"))
    }

    func testServerResizeEdgesPolicy() {
        typealias R = ResizeBands
        let floating = LinuxTitlebar.WindowState()
        func edges(_ policy: ResizeEdges, wayland: Bool = true, mode: DecorationMode = .server, noGrab: Bool = true,
                   borderless: Bool = false, ownFrame: Bool = false, window: LinuxTitlebar.WindowState = floating) -> LinuxTitlebar.Sides? {
            R.serverResizeEdges(policy: policy, wayland: wayland, decorationMode: mode, noGrabCompositor: noGrab,
                                borderless: borderless, ownFrame: ownFrame, window: window)
        }
        XCTAssertEqual(edges(.auto), .all)
        XCTAssertNil(edges(.auto, noGrab: false), "KWin/labwc keep their outer grab handles")
        XCTAssertEqual(edges(.always, noGrab: false), .all)
        XCTAssertNil(edges(.never))
        XCTAssertNil(edges(.always, wayland: false))
        XCTAssertNil(edges(.always, mode: .client))
        XCTAssertNil(edges(.always, mode: .unknown))
        XCTAssertNil(edges(.always, borderless: true))
        XCTAssertNil(edges(.always, ownFrame: true))
        // Full screen, maximized, or non-resizable keep the frame wrapper with no bands.
        XCTAssertEqual(edges(.always, window: LinuxTitlebar.WindowState(maximized: true)), LinuxTitlebar.Sides.none)
        XCTAssertEqual(edges(.always, window: LinuxTitlebar.WindowState(fullScreen: true)), LinuxTitlebar.Sides.none)
        XCTAssertEqual(edges(.always, window: LinuxTitlebar.WindowState(resizable: false)), LinuxTitlebar.Sides.none)
        // Tiled sides still get bands on niri.
        XCTAssertEqual(edges(.auto, window: LinuxTitlebar.WindowState(tiled: .all)), .all)
    }

    func testResizeBandsCoverSidesAndCornersAtZoom() {
        let all = ResizeBands.bands(zoom: 1, sides: .all)
        XCTAssertEqual(all.map(\.key), ["n", "s", "w", "e", "nw-x", "nw-y", "ne-x", "ne-y", "sw-x", "sw-y", "se-x", "se-y"])
        let north = all[0]
        XCTAssertEqual(north.edge, .north)
        XCTAssertEqual([north.left, north.top, north.right, north.bottom], [16, 0, 16, nil])
        XCTAssertEqual(north.height, 5)
        XCTAssertNil(north.width)
        let nwx = all[4]
        XCTAssertEqual(nwx.edge, .northWest)
        XCTAssertEqual(nwx.width, 16)
        XCTAssertEqual(nwx.height, 5)

        // At 2x zoom bands are drawn in the view's points.
        let zoomed = ResizeBands.bands(zoom: 2, sides: .all)
        XCTAssertEqual(zoomed[0].height, 2.5)
        XCTAssertEqual(zoomed[0].left, 8)

        // A side omitted has no band and the neighbours run to that end.
        let noTop = ResizeBands.bands(zoom: 1, sides: LinuxTitlebar.Sides(top: false, right: true, bottom: true, left: true))
        XCTAssertFalse(noTop.contains { $0.key == "n" || $0.key.hasPrefix("nw") || $0.key.hasPrefix("ne") })
        let west = noTop.first { $0.key == "w" }!
        XCTAssertEqual(west.top, 0)
        XCTAssertEqual(west.bottom, 16)
        XCTAssertTrue(ResizeBands.bands(zoom: 1, sides: .none).isEmpty)
        XCTAssertEqual(ResizeBands.serverEdgesKey, "rune-resize-edges")
        XCTAssertEqual(ResizeBands.frameKey, "rune-frame")
    }

    // MARK: - XWayland overlay sizing (`x11/xwayland_tests.rs`, `overlay/xwayland_tests.rs`, `overlay/placement_tests.rs`)

    func testXWaylandLogicalSizeAndMonitorWindowRectMatchGnome125AndDefaults() {
        typealias X = XWaylandOverlaySizing
        let base = OverlayGeometry.Placement(size: Vec2(960, 600), edge: .top, margin: 16, align: .center, inset: 0)
        let rect = X.monitorWindowRect(bounds: [0, 0, 3072, 1920], at: base, placement: .fullDisplay, sizing: .fixed, scale: 2)
        XCTAssertEqual([Int(rect.x), Int(rect.y), Int(rect.width), Int(rect.height)], [0, 0, 3072, 1920])
        let logical = X.logicalSize((rect.width, rect.height), scale: 2)
        XCTAssertEqual(logical, Vec2(1536, 960))
        XCTAssertTrue(X.rescaleSize(logical, scale: 2, maxDim: 8192) == (3072, 1920))

        let rect100 = X.monitorWindowRect(bounds: [0, 0, 1920, 1200], at: base, placement: .fullDisplay, sizing: .fixed, scale: 1)
        XCTAssertEqual([Int(rect100.width), Int(rect100.height)], [1920, 1200])
        XCTAssertEqual(X.logicalSize((rect100.width, rect100.height), scale: 1), Vec2(1920, 1200))

        var capsule = base
        capsule.size = Vec2(320, 64)
        let capsuleRect = X.monitorWindowRect(bounds: [0, 0, 3072, 1920], at: capsule, placement: nil, sizing: .fixed, scale: 2)
        XCTAssertEqual([Int(capsuleRect.width), Int(capsuleRect.height)], [640, 128])
        XCTAssertEqual(X.logicalSize((capsuleRect.width, capsuleRect.height), scale: 2), Vec2(320, 64))

        var fitted = base
        fitted.size = Vec2(200, 300)
        let placement = OverlayPlacement.rect(MotionRect.fromXYWH(10, 20, 200, 100))
        let fixed = X.monitorWindowRect(bounds: [0, 0, 3072, 1920], at: fitted, placement: placement, sizing: .fixed, scale: 2)
        XCTAssertEqual([Int(fixed.x), Int(fixed.y), Int(fixed.width), Int(fixed.height)], [20, 40, 400, 200])
        let fit = X.monitorWindowRect(bounds: [0, 0, 3072, 1920], at: fitted, placement: placement, sizing: .fitHeight, scale: 2)
        XCTAssertEqual([Int(fit.x), Int(fit.y), Int(fit.width), Int(fit.height)], [20, 40, 400, 600])

        // Fractional Xft.dpi and odd pixel widths round-trip to the exact X11 window pixel size.
        for (size, scale) in [((UInt16(1920), UInt16(1200)), Float(1.25)), ((2560, 1440), 1.5), ((1365, 768), 2.0)] {
            let l = X.logicalSize(size, scale: scale)
            XCTAssertTrue(X.rescaleSize(l, scale: scale, maxDim: 8192) == (UInt32(size.0), UInt32(size.1)))
        }
        for bad in [Float(0), -2, .nan, .infinity] {
            XCTAssertEqual(X.logicalSize((640, 480), scale: bad), Vec2(640, 480))
        }
    }

    func testXWaylandNeedsRescaleOnlyWhenSwapchainViewportOrScaleDiffer() {
        typealias X = XWaylandOverlaySizing
        let actual = X.logicalSize((3072, 1920), scale: 2)
        XCTAssertTrue(X.needsRescale(configuredPx: (1920, 1200), viewport: Vec2(960, 600), liveScale: 2, actual: actual, scale: 2, maxDim: 8192))
        XCTAssertFalse(X.needsRescale(configuredPx: (3072, 1920), viewport: actual, liveScale: 2, actual: actual, scale: 2, maxDim: 8192))
        XCTAssertTrue(X.needsRescale(configuredPx: (3072, 1920), viewport: actual, liveScale: 1, actual: actual, scale: 2, maxDim: 8192))
        let d100 = X.logicalSize((1920, 1200), scale: 1)
        XCTAssertFalse(X.needsRescale(configuredPx: (1920, 1200), viewport: Vec2(1920, 1200), liveScale: 1, actual: d100, scale: 1, maxDim: 8192))
        XCTAssertTrue(X.rescaleSize(Vec2(10000, 10), scale: 1, maxDim: 4096) == (4096, 10))
        XCTAssertEqual(X.logicalArea((1920, 1200), scale: 2), Vec2(960, 600))
        XCTAssertEqual(X.logicalArea((1920, 1200), scale: .nan), Vec2(1920, 1200))
    }
}
