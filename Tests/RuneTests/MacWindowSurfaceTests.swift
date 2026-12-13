#if os(macOS)
import AppKit
import RuneMotion
import CoreGraphics
@preconcurrency import Metal
@preconcurrency import QuartzCore
import Testing
@testable import Rune

@MainActor
@Suite("AppKit Metal layer and native panel policies", .serialized)
struct MacWindowSurfaceTests {
    @Test func allAnchorsUseTheSurfaceFlipAndDisableImplicitChanges() {
        let parent = CALayer()
        let child = CAMetalLayer()
        parent.addSublayer(child)
        let anchors: [ResizeAnchor] = [.topLeft, .top, .topRight, .left, .center, .right,
                                       .bottomLeft, .bottom, .bottomRight]
        let gravities: [CALayerContentsGravity] = [.topLeft, .top, .topRight, .left, .center, .right,
                                                  .bottomLeft, .bottom, .bottomRight]
        for flipped in [true, false] {
            parent.isGeometryFlipped = flipped
            for (index, anchor) in anchors.enumerated() {
                MacOSMetalLayerSurface.pinContents(child, anchor: anchor)
                let row = index / 3, column = index % 3
                let targetRow = child.contentsAreFlipped() ? 2 - row : row
                #expect(child.contentsGravity == gravities[targetRow * 3 + column])
            }
        }
        for name in ["contentsScale", "bounds", "position", "contents", "contentsGravity", "drawableSize"] {
            #expect(child.actions?[name] is NSNull)
        }
    }

    @Test func unmanagedClearsTheTagAndHiddenWakeRestoresTheExactExtent() {
        let layer = CAMetalLayer()
        let extent = CGSize(width: 512, height: 256)
        layer.drawableSize = extent
        var hidden = HiddenDrawableState.full
        MacOSMetalLayerSurface.pinContents(layer, colorSpace: .srgb)
        #expect(layer.colorspace?.name == CGColorSpace.sRGB)
        MacOSMetalLayerSurface.pinContents(layer, colorSpace: .unmanaged)
        #expect(layer.colorspace == nil)
        MacOSMetalLayerSurface.shrinkForHide(layer: layer, state: &hidden)
        #expect(layer.drawableSize == CGSize(width: 1, height: 1))
        let restored = MacOSMetalLayerSurface.restoreOnWake(layer: layer, state: &hidden, size: extent)
        #expect(restored && layer.drawableSize == extent)
        let duplicate = MacOSMetalLayerSurface.restoreOnWake(layer: layer, state: &hidden, size: .zero)
        #expect(!duplicate && layer.drawableSize == extent)
        #expect(layer.colorspace == nil)
    }

    @Test func unattachedAndNonviewDelegatesDoNotImplyOcclusion() {
        let layer = CAMetalLayer()
        let root = CALayer()
        root.addSublayer(layer)
        let surface = MetalSurface(layer: layer)
        #expect(!surface.isOccluded)
        final class Delegate: NSObject, CALayerDelegate {}
        let delegate = Delegate()
        root.delegate = delegate
        withExtendedLifetime(delegate) { #expect(!surface.isOccluded) }
        root.delegate = nil
    }

    @Test func presentationAppliesBothLatencyAndVsync() {
        let layer = CAMetalLayer()
        MacOSMetalLayerSurface.configurePresent(layer, vsync: false, frameLatency: 1)
        #expect(!layer.displaySyncEnabled && layer.maximumDrawableCount == 2)
        MacOSMetalLayerSurface.configurePresent(layer, vsync: true, frameLatency: 2)
        #expect(layer.displaySyncEnabled && layer.maximumDrawableCount == 3)
    }

    @Test(.enabled(ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func nativePanelUsesSanitizedCollectionBehaviorAndContentSurvivesDetachment() throws {
        _ = NSApplication.shared
        let options = OverlayOptions(keyPolicy: .onDemand, input: .regions)
        let host = RuneOverlayMacOSHost<Int>(
            size: Vec2(200, 100),
            placement: .init(size: Vec2(200, 100), edge: .top, margin: 0, align: .center, inset: 0),
            options: options, releaseWhenHidden: false
        )
        defer { host.releasePanel() }
        let (panel, view) = try #require(host.ensurePanel())
        let prior = try #require(panel.contentView)
        #expect(panel.collectionBehavior.rawValue == MacCollectionBehavior.overlayPanel)
        panel.contentView = nil
        let (same, restored) = try #require(host.ensurePanel())
        #expect(panel === same && prior === panel.contentView && view === restored)
        MacOSMetalLayerSurface.applyWindowColorSpace(window: panel, colorSpace: .srgb, wideColor: false)
        #expect(panel.colorSpace == .sRGB)
        MacOSMetalLayerSurface.applyWindowColorSpace(window: panel, colorSpace: .unmanaged, wideColor: false)
        #expect(panel.colorSpace == nil)
    }
}
#endif
