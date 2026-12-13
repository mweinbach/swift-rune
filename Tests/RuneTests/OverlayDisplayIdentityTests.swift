// SPDX-License-Identifier: MIT
import Foundation
import Testing
@testable import Rune
import RuneMotion

@MainActor
@Suite("Display identities and physical overlay placement")
struct OverlayDisplayIdentityTests {
    @Test func monitorWorkAreaClipsNegativeSpansWithoutNarrowingTheDesktop() {
        let full = DisplayInfo.rectToWorkArea(left: .min, top: .min, right: .max, bottom: .max)
        #expect(full.0.0 == Int32.min)
        #expect(full.0.1 == Int32.min)
        #expect(full.1.0 == UInt32.max)
        #expect(full.1.1 == UInt32.max)
        let empty = DisplayInfo.rectToWorkArea(left: 30, top: 80, right: 20, bottom: .min)
        #expect(empty.0.0 == 30 && empty.0.1 == 80)
        #expect(empty.1.0 == 0 && empty.1.1 == 0)
        let secondary = DisplayInfo.rectToWorkArea(left: -1920, top: -160, right: -20, bottom: 860)
        #expect(secondary.1.0 == 1900 && secondary.1.1 == 1020)
    }

    @Test func nativeAndSyntheticIdsStayDistinctAndOrdered() throws {
        let primary = DisplayId.fromRaw(1), secondary = DisplayId.fromRaw(7)
        let ids: [DisplayId] = [.fromRaw(.max), secondary, .fromRaw(0), primary]
        #expect(ids.sorted().compactMap(\.raw) == [0, 1, 7, UInt64.max])
        #expect(secondary.nativeId == nil)
        #expect(secondary.syntheticId == 7)
        #expect(secondary.virtualId == 7)
        #expect(DisplayId.fromRaw(.max).virtualId == nil)
        let routes = [primary: "left", secondary: "right"]
        #expect(routes[.fromRaw(1)] == "left")
        #expect(routes[.fromRaw(7)] == "right")
        #expect(routes[.fromRaw(99)] == nil)
        let targets: [NativeDisplayId] = [
            .macOS(7), .windows(7), .x11Crtc(7), .x11Output(7), .wayland(7), .other(7)
        ]
        #expect(targets.reversed().sorted() == targets)
        for native in targets {
            var id = secondary
            id.native = native
            #expect(id.nativeId == native)
            #expect(id.syntheticId == nil)
            #expect(id.raw == 7)
            #expect(id.virtualId == 7)
            #expect(id != secondary)
            #expect(routes[id] == nil)
            #expect(try JSONDecoder().decode(DisplayId.self, from: JSONEncoder().encode(id)) == id)
        }
        #expect(NativeDisplayId.windows(-1).raw == .max)
        #expect(NativeDisplayId.windows(-1).virtualId == -1)
        #expect(NativeDisplayId.wayland("DP-1").raw == nil)
        #expect(NativeDisplayId.wayland(2) < .wayland(10))
        #expect(NativeDisplayId.wayland("01") < .wayland(1))
        let legacy = try JSONDecoder().decode(DisplayId.self, from: Data(#"{"raw":7}"#.utf8))
        #expect(legacy == secondary)
        let synthetic = DisplayInfo(id: secondary, name: "DP-2", position: (1512, -100),
                                    size: (3840, 2160), scale: 2, primary: false)
        #expect(synthetic.nativeId == nil)
        #expect(synthetic.nativeBounds == [1512, -100, 3840, 2160])
        #expect(!synthetic.wideColor())
        let work = synthetic.workArea()
        #expect(work.0 == (1512, -100))
        #expect(work.1 == (3840, 2160))
    }

    @Test func virtualDesktopUsesNativeOrSyntheticProjection() {
        let desk = VirtualDesktop(displays: [
            VirtualDisplay(id: 2, frame: [0, 0, 400, 400], scale: 1, primary: true),
            VirtualDisplay(id: 7, frame: [400, 0, 400, 400], scale: 2),
        ])
        for native in [NativeDisplayId.x11Crtc(7), .x11Output(7), .wayland(7), .macOS(7), .windows(7)] {
            #expect(desk.resolveDisplayIndex(target: .native(native)) == 1)
            #expect(desk.resolveDisplayIndex(target: .id(DisplayId(native: native))) == 1)
        }
        #expect(desk.resolveDisplayIndex(target: .id(.fromRaw(7))) == 1)
        #expect(desk.resolveDisplayIndex(target: .id(.fromRaw(.max))) == 0)
        #expect(desk.resolveDisplayIndex(target: .native(.wayland("HDMI-1"))) == 0)
        #expect(desk.resolveDisplayIndex(target: .native(.windows(-1))) == 0)
    }

    @Test func sdlOrdinalAndConnectorsRouteToOneMonitorWithoutAliasingSyntheticKeys() {
        var display = DisplayInfo(id: DisplayId(native: .x11Crtc(9)), position: (100, 50),
                                  size: (1200, 900), scale: 1.5)
        display.alternateNativeIds = [.x11Output(5), .x11Output(6), .other(1)]
        #expect(display.matches(.x11Crtc(9)))
        #expect(display.matches(.x11Output(5)))
        #expect(display.matches(DisplayId(native: .x11Output(6))))
        #expect(display.matches(.other(1)))
        #expect(!display.matches(.fromRaw(1)))
        #expect(!display.matches(.wayland(9)))
        #expect(display.nativeBounds == [100, 50, 1200, 900])
        let wl = DisplayInfo(id: DisplayId(native: .wayland(9)), position: (100, 50),
                             size: (1200, 900), scale: 1.5)
        #expect(wl.nativeBounds == [100, 50, 800, 600])
        #expect(OverlayOptions().releaseKeysOnStall)
        #expect(OverlayOptions(keyPolicy: .exclusive).releaseKeysOnStall)
        #expect(!OverlayOptions(releaseKeysOnStall: false, keyPolicy: .exclusive).releaseKeysOnStall)
    }

    @Test func taskbarPlacementUsesAllFourSidesAndRespectsFractionalDPI() {
        typealias Area = ((Int32, Int32), (UInt32, UInt32))
        let display: Area = ((0, 0), (1920, 1080))
        let top: Area = ((0, 48), (1920, 1032)), bottom: Area = ((0, 0), (1920, 1032))
        let left: Area = ((64, 0), (1856, 1080)), right: Area = ((0, 0), (1856, 1080))
        for (align, lx, rx) in [(OverlayAlign.start, 76, 12), (.center, 842, 778), (.end, 1608, 1544)] {
            let at = OverlayGeometry.Placement(size: Vec2(300, 80), edge: .top, margin: 10, align: align, inset: 12)
            for explicit in [false, true] {
                let a = OverlayGeometry.physicalFrame(display: display, workArea: left, scale: 1, at: at,
                    placement: explicit ? .edge(.top, margin: 10, align: align, inset: 12) : nil, pointer: nil)
                #expect(a.x == Int32(lx) && a.y == 10)
                let b = OverlayGeometry.physicalFrame(display: display, workArea: right, scale: 1, at: at,
                    placement: explicit ? .edge(.bottom, margin: 10, align: align, inset: 12) : nil, pointer: nil)
                #expect(b.x == Int32(rx) && b.y == (explicit ? 990 : 10))
            }
        }
        let at = OverlayGeometry.Placement(size: Vec2(300, 80), edge: .bottom, margin: 16, align: .start, inset: 12)
        let a = OverlayGeometry.physicalFrame(display: display, workArea: top, scale: 1, at: at,
            placement: .edge(.top, margin: 16, align: .center), pointer: nil)
        #expect(a.x == 810 && a.y == 64)
        let b = OverlayGeometry.physicalFrame(display: display, workArea: bottom, scale: 1, at: at,
            placement: nil, pointer: nil)
        #expect(b.x == 12 && b.y == 936)
        let cursor = OverlayGeometry.physicalFrame(display: display, workArea: left, scale: 1, at: at,
            placement: .atPointer(offset: .zero), pointer: (32, 100))
        #expect(cursor.x == 64 && cursor.y == 100)

        let external: Area = ((-1920, -200), (1920, 1080)), work: Area = ((-1860, -200), (1860, 1032))
        let panel = OverlayGeometry.Placement(size: Vec2(200, 60), edge: .bottom, margin: 10, align: .end, inset: 8)
        let edge = OverlayGeometry.physicalFrame(display: external, workArea: work, scale: 1.5, at: panel,
            placement: nil, pointer: nil)
        #expect(edge.x == -312 && edge.y == 727 && edge.width == 300 && edge.height == 90)
        let full = OverlayGeometry.physicalFrame(display: external, workArea: work, scale: 1.5, at: panel,
            placement: .fullDisplay, pointer: nil)
        #expect(full.x == -1920 && full.y == -200 && full.width == 1920 && full.height == 1080)
        let rect = OverlayGeometry.physicalFrame(display: external, workArea: work, scale: 1.5, at: panel,
            placement: .rect(MotionRect(left: 10, top: 20, right: 210, bottom: 80)), pointer: nil)
        #expect(rect.x == -1905 && rect.y == -170 && rect.width == 300 && rect.height == 90)
    }
}
