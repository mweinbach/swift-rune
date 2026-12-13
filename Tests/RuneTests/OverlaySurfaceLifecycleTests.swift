// SPDX-License-Identifier: MIT
import Testing
import RuneMotion
@testable import Rune

@Suite("Overlay surface lifetime and physical limits")
@MainActor
struct OverlaySurfaceLifecycleTests {
    @Test func initialAndRescaledDrawablesUseTheSameDeviceLimit() {
        for (size, scale, limit, expected): ((Float, Float), Float, UInt32, (UInt32, UInt32)) in [
            ((400, 300), 2, 2048, (800, 600)),
            ((2000, 3000), 2, 2048, (2048, 2048)),
            ((0, -5), 2, 2048, (1, 1)),
            ((300.5, 10.25), 1, 0, (1, 1)),
            ((300.5, 10.25), 1, 2048, (301, 10)),
            ((.nan, .infinity), 2, 1024, (1, 1024))
        ] {
            #expect(OverlaySizing.overlaySurfaceSize(size, scale: scale, maxDim: limit) == expected)
            #expect(OverlaySizing.overlayRescaleSize(size, scale: scale, maxDim: limit) == expected)
        }
    }

    #if os(Windows) || os(Linux)
    private func panel() -> OverlayHandle<Int> {
        let spec = OverlaySpec(name: "panel", size: Vec2(80, 40), makeState: { 0 }) { _, _ in
            el().sizeFull().bg(.white)
        }
        return OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
    }

    @Test func refusedSurfaceKeepsClipboardWritesButDropsUnsupportedWindowWork() {
        let handle = panel()
        defer { handle.close() }
        let runtime = handle.runtime
        let clipboard = Clipboard.memory()
        runtime.useClipboard(clipboard)
        handle.show()
        runtime.update(at: 0) { _, tx in
            tx.copyText("overlay-copy")
            tx.resizeWindow((180, 190))
            tx.setWindowSizeLimits(min: (60, 120), max: (800, 900))
            tx.setWindowOpacity(0.5)
            tx.closeWindow()
            tx.minimize()
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.closeWindowRequested)
        #expect(runtime.minimizeRequested)
        handle.desktopSurfaceRefused("configuration refused")
        #expect(runtime.takeCopyRequest() == nil)
        #expect(clipboard.readRich().content.text == "overlay-copy")
        #expect(!runtime.minimizeRequested && !runtime.closeWindowRequested)
        #expect(runtime.takeShellRequest() == nil)
        #expect(runtime.takeWindowFrameRequest() == nil)
        #expect(runtime.takeWindowSizeLimits() == nil)
        #expect(runtime.takeWindowOpacityRequest() == nil)
        #expect(!handle.desktopPresence().isDrawing)
        #expect(!handle.isClosed)
        #expect(handle.failure == "configuration refused")
        #expect(handle.availability == .unavailable)
        handle.show()
        handle.desktopCreated(windowNumber: nil, capabilities: .init(), description: "replacement")
        #expect(handle.availability == .available && handle.failure == nil)
        #expect(handle.desktopPresence().isShown)
    }

    #if canImport(CRuneOffscreenGL)
    @Test func hiddenPrewarmRegistersThePanelsOwnFrameWake() throws {
        let handle = panel()
        defer { handle.close() }
        try withTestGLTarget { renderer, _ in
            renderer.setFrameWake(nil)
            try handle.desktopPrewarm(at: 0, viewport: Vec2(80, 40), scale: 1, renderer: renderer)
            #expect(renderer.elementShaderWake === handle.runtime.waker)
            #expect(handle.runtime.offscreenExtentLimit == Int(renderer.gpuLimits.maxTextureDimension2D))
            #expect(!handle.isVisible)
            #expect(handle.surfaceStats.frameCount == 0)
        }
    }
    #endif
    #endif
}
