import Testing
@testable import Rune
#if os(iOS) && canImport(Metal)
import UIKit
import Metal
import QuartzCore
#endif

@MainActor
@Suite("Embedded frame latency")
struct EmbeddedFrameLatencyTests {
    @Test func defaultsAndOverridesSurviveSpecConversionAndResize() throws {
        let sizes: [(UInt32?, Int)] = [(nil, 3), (0, 2), (1, 2), (2, 3), (.max, 3)]
        for (latency, expected) in sizes {
            var app = App(title: "Surface", state: 0) { _, _ in el() }
            if let latency { app = app.frameLatency(latency) }
            let spec = app.intoSpec()
            let host = LayerHost(app: app)
            #expect(WindowPresentMode.drawableCount(frameLatency: host.config.frameLatency) == expected)
            #expect(spec.frameLatency == host.config.frameLatency)
            #expect(AppWindowSpec(key: "second", app: spec).frameLatency == spec.frameLatency)
            let override = LayerHostOptions.default.transparent().frameLatency(expected == 2 ? .max : 0)
            #expect(override.requestedFrameLatency == (expected == 2 ? 2 : 1))
            let withOptions = LayerHost(app: app, options: override)
            withOptions.resize(viewport: Vec2(160, 240), scale: 2)
            #expect(withOptions.config.frameLatency == override.requestedFrameLatency)
            #expect(withOptions.isTransparent)
            let fromSpec = try LayerHost(spec: spec, options: override)
            #expect(fromSpec.config.frameLatency == override.requestedFrameLatency)
        }
    }

    #if os(iOS) && canImport(Metal)
    @Test func appLatencySurvivesDrawableReattachment() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let viewport = Vec2(240, 160)
        let inputs: [(UInt32?, Int)] = [(nil, 3), (0, 2), (1, 2), (2, 3), (.max, 3)]
        for (latency, expected) in inputs {
            var app = App(title: "Surface", size: viewport, state: 0) { _, _ in el() }
            if let latency { app = app.frameLatency(latency) }
            let controller = try IOSApp.makeViewController(app)
            let view = controller.runeView
            let layer = try #require(view.layer as? CAMetalLayer)
            #expect(layer.maximumDrawableCount == expected)
            view.frame = CGRect(x: 0, y: 0, width: 160, height: 240)
            view.setNeedsLayout()
            view.layoutIfNeeded()
            #expect(layer.maximumDrawableCount == expected)
            let a = CAMetalLayer()
            a.device = device
            a.maximumDrawableCount = expected == 2 ? 3 : 2
            let host = try LayerHost.fromCoreAnimationLayerApp(a, app: app, viewport: viewport, scale: 1)
            #expect(a.maximumDrawableCount == expected)
            host.resize(viewport: Vec2(160, 240), scale: 2)
            #expect(a.maximumDrawableCount == expected)
            host.detachSurface()
            let b = CAMetalLayer()
            b.device = device
            b.maximumDrawableCount = expected == 2 ? 3 : 2
            try host.attachCoreAnimationLayer(b, viewport: viewport, scale: 3)
            #expect(b.maximumDrawableCount == expected)
            host.detachSurface()
        }
    }
    #endif
}
