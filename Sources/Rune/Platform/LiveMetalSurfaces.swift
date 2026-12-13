#if os(macOS)
import AppKit
@preconcurrency import Metal

/// Popup panels share their owning window's device and queue. Each child
/// keeps independent atlases, layer caches, damage history and render passes.
@MainActor
enum LiveMetalSurfaces {
    private struct Entry {
        weak var view: NSView?
        weak var renderer: MetalRenderer?

        @MainActor var available: Bool {
            guard let renderer, let handle = renderer.gpuHandle() else { return false }
            return view?.window != nil && !handle.isLost && !renderer.gpuTracker.isLost
        }
    }

    private static var entries: [Entry] = []

    static func attach(_ renderer: MetalRenderer?, to view: NSView) {
        entries.removeAll { $0.view === view || !$0.available }
        if let renderer, view.window != nil {
            entries.append(Entry(view: view, renderer: renderer))
        }
    }

    static func parent(of window: NSWindow) -> MetalRenderer? {
        entries.removeAll { !$0.available }
        return entries.last(where: { $0.view?.window === window })?.renderer
    }

    static func overlay(on preferredDevice: MTLDevice?) throws -> MetalRenderer {
        entries.removeAll { !$0.available }
        if let renderer = entries.last(where: {
            preferredDevice == nil || $0.renderer?.device.registryID == preferredDevice?.registryID
        })?.renderer {
            return try renderer.makeSurfaceRenderer()
        }
        return try MetalRenderer.adoptPrewarmedOrCreate(for: preferredDevice)
    }
}
#endif
