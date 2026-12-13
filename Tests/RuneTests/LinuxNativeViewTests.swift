import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Native child windows on X11 and subsurfaces on Wayland")
struct LinuxNativeViewTests {
    typealias Plan = LinuxNativeViewPlan
    typealias Rect = NativePhysicalRect

    private func hole(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Occluder {
        Occluder(box: .fromXYWH(x, y, w, h), radii: [0, 0, 0, 0], alpha: 1, color: nil)
    }

    @Test func attachmentSeparatesHidingFromDetachmentAndRejectsStaleOwners() {
        var slot = LinuxNativeAttachment()
        #expect(slot.parent == nil)
        #expect(slot.attach(.x11, to: 1) == .create)
        slot.mapped = true; slot.children = true
        #expect(slot.attach(.x11, to: 1) == .reuse)
        #expect(slot.mapped)
        #expect(slot.attach(.x11, to: 2) == .reparent)
        #expect(!slot.mapped && slot.children)
        let stale = slot.detach(from: 1)
        #expect(!stale)
        #expect(slot.attach(.wayland, to: 3) == .replace)
        #expect(!slot.children)
        #expect(slot.attach(.wayland, to: 4) == .replace)
        let detached = slot.detach(from: 4)
        #expect(detached)
        #expect(slot.parent == nil && !slot.children)
    }

    @Test @MainActor func explicitAndDetectedOccupancyAreIndependent() {
        let view = NativeView()
        view.setOccupied(true)
        #expect(view.isOccupied && view.hasSubviews)
        view.setOccupied(false)
        #expect(!view.isOccupied)
        #if !os(WASI)
        view.updatePlacement(attached: true, occupied: true)
        #expect(view.hasSubviews)
        #endif
        #if os(Linux)
        view.setOccupied(true)
        view.updateLinuxPlacement(backed: true, wayland: true, children: false)
        #expect(view.hasSubviews && !view.takesTabFocus)
        view.updateLinuxPlacement(backed: false, wayland: false, children: false)
        #expect(view.takesTabFocus)
        #endif
    }

    @Test func clippedInnerRemainsFullSizeAndPhysicalEdgesRoundOnce() throws {
        let view = NativeView()
        let draw = NativeViewDraw(id: NodeId(1), view: view, rect: [10.4, 5.4, 100.2, 60.2],
                                  clip: [20.2, 12.1, 60, 30], radius: 12)
        let plan = try #require(Plan.x11(draw, shape: []))
        #expect(plan.clip == Rect(20, 12, 60, 30))
        #expect(plan.inner == Rect(-10, -7, 101, 61))
        #expect(plan.containerShape == nil)
        #expect(Rect([.nan, -.infinity, 2_000_000, 1]) == Rect(0, 0, 1_000_000, 1))
        #expect(Rect([.infinity, 0, -1, 1]).isEmpty)
        #expect(Plan.x11(draw, shape: .bounding)?.containerShape?.isEmpty == false)
    }

    @Test func x11MasksFailClosedWhenAnExtensionCannotEnforceThem() {
        let view = NativeView()
        var draw = NativeViewDraw(id: NodeId(1), view: view, rect: [10, 20, 50, 40], inert: true)
        let old = X11NativeViewShape(major: 1, minor: 0)
        let modern = X11NativeViewShape(major: 1, minor: 1)
        #expect(Plan.x11(draw, shape: old) == nil)
        #expect(Plan.x11(draw, shape: modern)?.hitEnabled == false)
        draw.inert = false
        draw.occluders = [hole(15, 21, 10, 10)]
        #expect(Plan.x11(draw, shape: []) == nil)
        #expect(Plan.x11(draw, shape: old)?.clipShape?.count == 4)
        draw.occluders = [hole(0, 0, 99, 99)]
        #expect(Plan.x11(draw, shape: modern) == nil)
        draw.occluders = [hole(60, 20, 4, 4)]
        #expect(Plan.x11(draw, shape: []) != nil)
    }

    @Test func nonOverlappingShapeBandsAndBoundedBooleanSubtraction() throws {
        let bands = try #require(Plan.bands(width: 120, height: 80, radius: 18))
        let first = try #require(bands.first)
        let last = try #require(bands.last)
        #expect(first.y == 0 && last.y + last.height == 80)
        #expect(first.x > 0 && first.width == last.width)
        #expect(bands.count < 37)
        for (a, b) in zip(bands, bands.dropFirst()) {
            #expect(a.y + a.height == b.y && a.x != b.x)
        }
        let clipped = try #require(Plan.subtract([hole(20, 10, 30, 20), hole(40, 10, 30, 20)],
                                                 from: Rect(10, 10, 100, 40)))
        #expect(clipped.reduce(0) { $0 + $1.width * $1.height } == 3_000)
        var grid: [Occluder] = []
        for n in 0..<40 {
            let coordinate = Float(2 * n + 1)
            grid.append(hole(coordinate, 0, 1, 100))
            grid.append(hole(0, coordinate, 100, 1))
        }
        #expect(Plan.subtract(grid, from: Rect(0, 0, 100, 100)) == [])
    }

    @Test func waylandUsesWindowCoordinatesAndHidesWhenOccluded() throws {
        let view = NativeView()
        var draw = NativeViewDraw(id: NodeId(1), view: view, rect: [-10, 20, 50, 40],
                                  clip: [-9.6, 20, 50, 40], inert: true)
        let plan = try #require(Plan.wayland(draw, scale: 2))
        #expect(plan.clip == Rect(-5, 10, 25, 20))
        #expect(!plan.hitEnabled)
        draw.clip = [-9.4, 20, 50, 40]
        #expect(Plan.wayland(draw, scale: 2) == nil)
        draw.clip = nil
        draw.occluders = [hole(40, 20, 5, 5)]
        #expect(Plan.wayland(draw, scale: 2) != nil)
        draw.occluders = [hole(39, 20, 1, 1)]
        #expect(Plan.wayland(draw, scale: 2) == nil)
        draw.occluders = []
        draw.rect.z = .nan
        #expect(Plan.wayland(draw, scale: 2) == nil)
    }

    #if os(Linux)
    @Test @MainActor func lazySlotAndKeyboardTraversal() {
        let view = NativeView()
        #expect(NativeView.isSupported && !view.inWindow && !view.isBacked)
        #expect(view.windowHandle() == nil && view.displayHandle() == nil)
        let rt = Runtime(state: 0, viewport: Vec2(350, 150)) { _, _ in
            row().sizeFull()
                .child(el().key("slot").size(100, 80).nativeView(view))
                .child(el().key("next").focusable().size(60, 20))
        }
        rt.tabVisitsControls = true
        _ = rt.renderFrame(at: 0)
        #expect(rt.advanceTabFocus(backward: false) && rt.focusedKey == "next")
        view.setOccupied(true)
        #expect(rt.advanceTabFocus(backward: true) && rt.focusedKey == "slot")
        view.updateLinuxPlacement(backed: true, wayland: true, children: false)
        #expect(rt.advanceTabFocus(backward: false) && rt.focusedKey == "next")
        _ = rt.advanceTabFocus(backward: false)
        #expect(rt.focusedKey != "slot")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    @MainActor func nativeChildLifetimeUnderTheDesktopLoop() throws {
        let view = NativeView()
        #expect(throws: WindowHandleError.closed) { try view.withRawHandle { _ in true } }
        #expect(throws: WindowHandleError.closed) { try view.withRawDisplayHandle { _ in true } }
        let wayland = ProcessInfo.processInfo.environment["SDL_VIDEODRIVER"] == "wayland"
        let app = App(title: "Rune NativeView", size: Vec2(430, 410), state: 0) { phase, _ in
            // Drive each phase through an actual present. A native-only
            // change can reuse the CPU pixels and skip onFrameDrawn.
            col().sizeFull().bg(phase == 1 ? .black : .white)
                .child(el().size(120, 90).nativeView(view).hidden(phase == 1))
        }
        let owner = app.handle()
        var raw: UnsafeMutableRawPointer?
        var phases = [Int]()
        var subscription: DesktopPointerSubscription?
        let spec = AppWindowSpec.fromApp("native", app).onReady { window in
            #expect(window.isMinimized == (wayland ? nil : false))
            #expect(owner.isMinimized == window.isMinimized)
            if wayland {
                #expect(!desktopPointerSupported())
                #expect(throws: DesktopPointerError.unsupported) { try owner.observeDesktopPointer { _ in } }
            } else if desktopPointerSupported() {
                subscription = try? owner.observeDesktopPointer { _ in }
                #expect(subscription != nil)
            }
        }.onFrameDrawn { runtime in
            guard view.isBacked, view.inWindow, let display = view.displayHandle(),
                  let handle = view.windowHandle() else { return }
            let matchesWindow = try? view.withRawHandle { borrowed in
                wayland ? borrowed == .wayland(surface: OpaquePointer(handle))
                        : borrowed == .xlib(window: UInt(bitPattern: handle))
            }
            let matchesDisplay = try? view.withRawDisplayHandle { borrowed in
                if wayland { return borrowed == .wayland(display: OpaquePointer(display)) }
                guard case .xlib(let raw, _) = borrowed else { return false }
                return raw == OpaquePointer(display)
            }
            #expect(matchesWindow == true && matchesDisplay == true)
            if raw == nil { raw = handle }
            #expect(handle == raw)
            let phase = runtime.state
            if phase == phases.last { return }
            phases.append(phase)
            if phase == 2 { owner.quit() }
            else { owner.update { value, _ in value += 1 } }
        }
        let watchdog = DispatchWorkItem { owner.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        subscription?.cancel()
        #expect(phases == [0, 1, 2])
        #expect(!view.isBacked && !view.inWindow && view.windowHandle() == nil)
        #expect(throws: WindowHandleError.closed) { try view.withRawHandle { _ in true } }
        #expect(throws: WindowHandleError.closed) { try view.withRawDisplayHandle { _ in true } }
        #expect(owner.isMinimized == nil)
    }
    #endif
}
