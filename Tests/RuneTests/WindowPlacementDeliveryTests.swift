import Testing
@testable import Rune

@Suite("Desktop placement observation and restoration")
struct WindowPlacementDeliveryTests {
    @Test func restoringOnMixedScaleOutputs() {
        var saved = WindowPlacement(position: (-600, 120), contentSize: (1920, 1080), scale: 2,
                                    restore: ((-500, 90), (1280, 720)))
        let mac = saved.reopenBounds(macos: true, wayland: false)
        #expect(mac.position == .logical(-300, 60))
        #expect(mac.size == .logical(960, 540))
        let wayland = saved.reopenBounds(macos: false, wayland: true)
        #expect(wayland.position == nil && wayland.size == .logical(640, 360))
        let native = saved.reopenBounds(macos: false, wayland: false)
        #expect(native.position == .physical(-500, 90))
        #expect(native.size == .physical(1280, 720))
        saved.scale = .nan
        #expect(saved.reopenBounds(macos: true, wayland: false).size == .physical(1920, 1080))
        saved.restore = nil
        saved.contentSize = (1920, 0)
        #expect(saved.reopenBounds(macos: false, wayland: false).size == nil)
    }

    @Test func optInDedupAndCoalescing() {
        var placements: [WindowPlacement] = []
        var geometry: [WindowGeometry] = []
        let app = App(title: "Placement", size: Vec2(300, 200), state: 0) { _, _ in el() }
        let rt = Runtime(state: 0, viewport: app.size) { _, _ in el() }
        let watch = WindowPlacementDelivery()
        var nativeReads = 0
        var value = WindowPlacement(position: (10, 20), contentSize: (600, 400), scale: 2)
        func sample() -> WindowPlacement? {
            nativeReads += 1
            return value
        }
        watch.flush(app: app, runtime: rt, sample: sample)
        #expect(nativeReads == 0)
        let observing = app.onWindowGeometry { geometry.append($0) }
            .onPlacement { count, saved, _ in
                placements.append(saved)
                count += 1
                return false
            }
        for _ in 0..<2 {
            watch.markDirty()
            watch.markDirty()
            watch.flush(app: observing, runtime: rt, sample: sample)
            watch.flush(app: observing, runtime: rt, sample: sample)
        }
        #expect(nativeReads == 2 && geometry.count == 1 && placements.count == 1)
        value.position.0 += 12
        watch.markDirty()
        watch.flush(app: observing, runtime: rt, sample: sample)
        #expect(geometry.count == 1 && placements.count == 2)
        value.contentSize.1 += 20
        watch.markDirty()
        watch.flush(app: observing, runtime: rt, sample: sample)
        #expect(geometry.count == 2 && placements.count == 3)
        #expect(geometry.last?.physicalSize.height == 420)
        #expect(rt.state == 3)
    }

    @Test func macOSPlacementOverrideOrder() {
        let saved = WindowPlacement(position: (-640, 50), contentSize: (1800, 1200), scale: 2)
        var config = AppWindowPlacementConfig(initialPlacement: saved)
        var options = WindowOptions()
        #expect(config.macOSBounds(options: options).position == .logical(-320, 25))
        #expect(config.macOSBounds(options: options).size == .logical(900, 600))
        config.setLogicalPosition((42.5, 67))
        #expect(config.macOSBounds(options: options).position == .logical(42.5, 67))
        options.position = (80, 40)
        #expect(config.macOSBounds(options: options).position == .physical(80, 40))
        options.position = nil
        config.setCentered()
        #expect(config.macOSBounds(options: options).position == nil)
        #expect(config.macOSBounds(options: options).size == .logical(900, 600))
        options.physicalSize = (1000, 700)
        #expect(config.macOSBounds(options: options).size == .physical(1000, 700))
    }
}
