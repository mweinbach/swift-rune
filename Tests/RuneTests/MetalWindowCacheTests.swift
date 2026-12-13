import Testing
@testable import Rune

@Suite("Metal drawable hosting window identity")
@MainActor
struct MetalWindowCacheTests {
    private final class Window {
        var supports = true
        var hidden = false
    }
    private final class View {
        weak var window: Window?
        var attached = true
        init(_ window: Window?) { self.window = window }
    }
    private final class Layer {
        weak var parent: Layer?
        weak var delegate: View?
    }
    private final class Host {
        let cache = MetalWindowCache<Layer, View, Window>()
        let layer = Layer()
        var probes = 0
        var invalidating = false
        @MainActor
        func occluded() -> Bool {
            cache.occluded(layer, parent: { $0.parent }, delegate: { $0.delegate },
                           hasWindow: { $0.attached }, window: { $0.window },
                           supportsOcclusion: {
                               probes += 1
                               if invalidating { cache.invalidate() }
                               return $0.supports
                           }, isOccluded: { $0.hidden })
        }
    }

    @Test
    func delegateSwapVisibilityAndUnsupportedWindows() {
        let host = Host(), a = Window(), b = Window()
        let first = View(a), second = View(b)
        defer { withExtendedLifetime((a, b, first, second)) {} }
        host.layer.delegate = first
        for index in 0..<50 {
            a.hidden = index.isMultiple(of: 2)
            #expect(host.occluded() == a.hidden)
        }
        #expect(host.probes == 1)
        b.hidden = true
        b.supports = false
        host.layer.delegate = second
        #expect(!host.occluded())
        #expect(!host.occluded())
        #expect(host.probes == 2)
        host.layer.delegate = nil
        #expect(!host.occluded())
        host.layer.delegate = first
        #expect(!host.occluded())
        #expect(host.probes == 3)
    }

    @Test
    func reparentingAndLayerReplacement() {
        let host = Host(), a = Window(), b = Window()
        let parent = Layer(), replacement = Layer(), grandparent = Layer()
        let view = View(a), detached = View(nil)
        defer { withExtendedLifetime((a, b, view, parent, replacement, grandparent, detached)) {} }
        a.hidden = true
        host.layer.parent = parent
        parent.delegate = view
        #expect(host.occluded())
        #expect(host.occluded())
        #expect(host.probes == 1)
        view.window = b
        #expect(!host.occluded())
        #expect(host.probes == 2)
        host.layer.parent = replacement
        replacement.delegate = view
        #expect(!host.occluded())
        #expect(host.probes == 3)
        host.layer.delegate = detached
        b.hidden = true
        #expect(!host.occluded())
        host.layer.delegate = nil
        replacement.delegate = nil
        replacement.parent = grandparent
        grandparent.delegate = view
        #expect(host.occluded())
        #expect(host.occluded())
        #expect(host.probes == 5)
        host.layer.parent = nil
        #expect(!host.occluded())
    }

    @Test
    func cacheDoesNotRetainWindowAndConfigureClearsIt() {
        let host = Host(), view = View(nil)
        host.layer.delegate = view
        var window: Window? = Window()
        window?.hidden = true
        view.window = window
        #expect(host.occluded())
        host.cache.invalidate()
        #expect(host.occluded())
        #expect(host.probes == 2)
        window = nil
        #expect(view.window == nil)
        #expect(!host.occluded())
        let next = Window()
        defer { withExtendedLifetime((view, next)) {} }
        view.window = next
        host.invalidating = true
        #expect(!host.occluded())
        host.invalidating = false
        #expect(!host.occluded())
        #expect(host.probes == 4)
    }
}

#if os(macOS)
import AppKit
@preconcurrency import Metal
@preconcurrency import QuartzCore

@MainActor
private final class CacheView: NSObject, CALayerDelegate {
    @objc dynamic weak var window: NSObject?
}

@MainActor
private final class CacheWindow: NSObject {
    @objc dynamic var occlusionState: UInt = 0
}

extension MetalWindowCacheTests {
    @Test
    func occlusionPrecedesDrawableRequest() throws {
        guard let native = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { return }
        let queue = MetalUploadQueue(native)
        let layer = CAMetalLayer(), parent = CALayer(), view = CacheView(), window = CacheWindow()
        defer { withExtendedLifetime((view, parent, window)) {} }
        view.window = window
        parent.delegate = view
        parent.addSublayer(layer)
        let surface = MetalSurface(layer: layer)
        try surface.configure(queue, .init(width: 32, height: 32, format: .bgra8Unorm))
        #expect(surface.isOccluded)
        #expect(surface.getCurrentTexture() == nil)
        #expect(surface.status == .occluded)
        window.occlusionState = NSWindow.OcclusionState.visible.rawValue
        #expect(!surface.isOccluded)
        view.window = nil
        #expect(!surface.isOccluded)
        view.window = window
        window.occlusionState = 0
        let detached = CacheView()
        layer.delegate = detached
        withExtendedLifetime(detached) { #expect(!surface.isOccluded) }
        layer.delegate = nil
        #expect(surface.isOccluded)
        parent.delegate = nil
        #expect(!surface.isOccluded)
    }
}
#endif
