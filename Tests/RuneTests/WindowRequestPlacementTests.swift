import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Application window placement requests")
struct WindowRequestPlacementTests {
    @Test func compactPlacementHonorsTheConfiguredDesktopMinimum() {
        func clamped(_ options: WindowOptions) -> (Float, Float) {
            let limits = options.sizeLimits(appMin: nil)
            return WindowFrame.clampSizeWithAspect((218, 117), min: limits.0, max: limits.1, aspectRatio: nil)
        }
        let ordinary = clamped(WindowOptions(borderless: true))
        #expect(ordinary.0 == 420 && ordinary.1 == 400)
        let compact = clamped(WindowOptions(minSize: Vec2(160, 90), borderless: true))
        #expect(compact.0 == 218 && compact.1 == 117)
    }

    @Test func latestPositionWinsAndLogicalCoordinatesScaleJustOnce() throws {
        let app = AppHandle<Int>()
        app.setPosition(Vec2(1, 2))
        app.place(PlaceRequest(position: Vec2(3, 4)))
        app.setLogicalPosition((-1.25, 2.75))
        let logical = app.shared.take()
        let xy = try #require(logical.physicalPosition(scale: 2))
        #expect(xy.0 == -3 && xy.1 == 6)
        #expect(logical.position == nil && logical.place == nil && !logical.onlyUpdates)
        let handle = WindowHandle(key: "logical")
        logical.applyPlacement(to: handle)
        #expect(handle.takeExtendedHeadless() == [.setLogicalPosition(x: -1.25, y: 2.75)])
        app.setLogicalPosition((10, 20))
        app.setPosition(Vec2(-87, 91))
        let physical = app.shared.take()
        let point = try #require(physical.physicalPosition(scale: 3))
        #expect(physical.logicalPosition == nil && point.0 == -87 && point.1 == 91)
        app.setLogicalPosition((10, 20))
        app.place(PlaceRequest(position: Vec2(-15, 4)))
        let placed = app.shared.take()
        let pos = try #require(placed.physicalPosition(scale: 3))
        #expect(pos.0 == -15 && pos.1 == 4)
    }

    @Test func conversionRejectsNonfiniteValuesAndSaturatesAtNativeLimits() throws {
        let clamped = try #require(WindowPlacementPolicy.physicalPosition(
            (.greatestFiniteMagnitude, -.greatestFiniteMagnitude), scale: 3))
        #expect(clamped.0 == .max && clamped.1 == .min)
        let unit = try #require(WindowPlacementPolicy.physicalPosition((2.2, -4.9), scale: .nan))
        #expect(unit.0 == 2 && unit.1 == -5)
        #expect(WindowPlacementPolicy.physicalPosition((.nan, 0), scale: 2) == nil)
        #expect(WindowPlacementPolicy.physicalPosition((0, .infinity), scale: 2) == nil)
    }

    @Test func displayLocalRequestsReachTheNativeHandleWithTheirAnchor() {
        let app = AppHandle<Int>()
        let placement = OverlayPlacement.edge(.bottom, margin: 8)
        app.setPosition(Vec2(20, 30))
        app.place(.named("left"), placement: placement)
        let requests = app.shared.take()
        #expect(requests.physicalPosition(scale: 1) == nil && !requests.onlyUpdates)
        let handle = WindowHandle(key: "display")
        requests.applyPlacement(to: handle)
        #expect(handle.takeExtendedHeadless() == [.placeDisplay(.named("left"), placement)])
    }

    @Test func nativePlacementRetainsCallerSampleAndHeadlessKeepsRequestedTarget() {
        final class Drain: @unchecked Sendable {
            private let lock = NSLock()
            private var received: [WindowPlacementSample] = []
            func note(_ request: PlaceRequest) {
                guard let sample = request.pointerSample else { return }
                lock.withLock { received.append(sample) }
            }
            var samples: [WindowPlacementSample] { lock.withLock { received } }
        }
        let placement = OverlayPlacement.edge(.top, margin: 10)
        var request = PlaceRequest(display: .underPointer, placement: placement)
        request.pointerSample = .point(-1400, 80)
        let native = WindowHandle(key: "native")
        let headless = WindowHandle(key: "headless")
        let app = AppHandle<Int>()
        app.place(request)
        let initial = app.shared.take()
        initial.applyPlacement(to: native)
        initial.applyPlacement(to: headless)
        #expect(headless.takeExtendedHeadless() == [.placeDisplay(.underPointer, placement)])
        let drain = Drain()
        WindowHandleExtensionStore.shared.bind(handle: native, place: { drain.note($0) }) { _ in
            Issue.record("Sampled placements must follow the native placement path")
        }
        defer { native.unbindExtended() }
        request.pointerSample = .display(.native(.macOS(77)))
        native.place(request)
        #expect(request.display == .underPointer && request.nativeTarget == .native(.macOS(77)))
        #expect(drain.samples == [.point(-1400, 80), .display(.native(.macOS(77)))])
        request.display = .index(2)
        #expect(request.pointerSample == nil && request.nativeTarget == .index(2))
    }

    @Test func sampledMonitorUsesItsOwnScaleAndPhysicalOrigin() throws {
        let left = DisplayInfo(name: "left", position: (-2000, -400), size: (2000, 1000), scale: 2, primary: false)
        let main = DisplayInfo(name: "right", position: (0, 0), size: (1920, 1080), scale: 1)
        let monitors = [left, main]
        let physical: (Int32, Int32) = (-1600, -200)
        let found = try #require(WindowPlacementPolicy.monitor(.underPointer, among: monitors, pointer: physical))
        #expect(found == left)
        let frame = try #require(WindowPlacementPolicy.displayFrame(.atPointer(offset: Vec2(10, -5)),
            size: Vec2(120, 60), display: found, pointer: physical))
        #expect(frame.origin.0 == -1580 && frame.origin.1 == -210)
        #expect(frame.size.0 == 120 && frame.size.1 == 60)
        let edge = try #require(WindowPlacementPolicy.displayFrame(.atPointer(offset: Vec2(10, 10)),
            size: Vec2(120, 60), display: found, pointer: (-1, 599)))
        #expect(edge.origin.0 == -240 && edge.origin.1 == 480)
        #expect(WindowPlacementPolicy.monitor(.underPointer, among: [main], pointer: physical) == main)
        #expect(WindowPlacementPolicy.monitor(.underPointer, among: monitors, pointer: (0, 0)) == main)
        #expect(WindowPlacementPolicy.monitor(.underPointer, among: [], pointer: physical) == nil)
        let centered = try #require(WindowPlacementPolicy.displayFrame(.atPointer(offset: .zero),
            size: Vec2(120, 60), display: main, pointer: physical))
        #expect(centered.origin.0 == 900 && centered.origin.1 == 510)
    }

    @Test func enormousDesktopBoundsAndInvalidLogicalDimensionsAreSaturated() {
        let clipped = WindowSizeSpec.logical(.greatestFiniteMagnitude, .nan).toPhysical(scale: 2)
        #expect(clipped.0 == .max && clipped.1 == 0)
        let origin = WindowPlacementPolicy.centeredPhysicalPosition(
            innerSize: .physical(1, 1), workOrigin: (.max, .max), workSize: (.max, .max), scale: 1)
        #expect(origin.0 == .max && origin.1 == .max)
    }

    @Test func titledWindowsAndPanelsUseDistinctDragPolicies() {
        for enabled in [true, false] {
            for full in [true, false] {
                let chrome = Chrome(fullSizeContent: full, trafficLights: nil, dragRegions: enabled)
                #expect(Chrome.usesDragRegions(chrome: chrome, borderless: false, isPanel: false) == (enabled && full))
                #expect(Chrome.usesDragRegions(chrome: chrome, borderless: true, isPanel: false) == enabled)
                #expect(!Chrome.usesDragRegions(chrome: chrome, borderless: false, isPanel: true))
                #expect(!Chrome.usesDragRegions(chrome: chrome, borderless: true, isPanel: true))
            }
        }
    }

    @Test func dockVisibilityDoesNotOverwriteIconOrCountAsAPoll() {
        let app = AppHandle<Int>()
        app.setDockIconVisible(false)
        app.setDockIcon(true)
        let requests = app.shared.take()
        #expect(requests.dockIconVisible == true && requests.dockIcon == nil)
        #expect(!requests.pollOnly && !requests.isEmpty)
        #expect(app.shared.take().isEmpty)
    }
}
