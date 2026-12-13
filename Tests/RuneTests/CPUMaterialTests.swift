// crates/rune/src/system_material/cpu_tests.rs
#if os(Linux) || os(macOS)
import Foundation
import RuneMotion
import Testing
@testable import Rune
#if os(macOS)
import AppKit
import QuartzCore
#endif

@MainActor
@Suite("Native materials on a CPU-backed window")
struct CPUMaterialTests {
    private final class CaptureSink: MacCPUFrameSink {
        var uploads: [MacCPUUpload] = []
        func setScale(_ scale: Double) {}
        func setAnchor(_ anchor: ResizeAnchor) {}
        func present(_ upload: MacCPUUpload) -> Bool { uploads.append(upload); return true }
        func teardown() { uploads.removeAll() }
    }

    @Test func onlyActivationAndRestoringMountedFallbacksRequireAnotherPaint() {
        for mode: MaterialMode in [.native, .legacy, .auto, .unsynced, .fallback] {
            for transparent in [true, false] {
                for mounted in [true, false] {
                    for previous in [false, true] {
                        let step = CPUMaterialUpdate(wasActive: previous, transparent: transparent,
                                                     found: mounted, mode: mode)
                        let expected = transparent && mounted && mode != .fallback
                        #expect(step.active == expected)
                        #expect(step.rebuild == (mounted && expected != previous))
                    }
                }
            }
        }
    }

    @Test func aSingleCommitProducesTransparentGlassAndCanRestoreTheFallback() throws {
        let rt = Runtime(state: true, viewport: Vec2(120, 100), pixelScale: 1) { show, _ in
            var root: El<Bool> = el().size(120, 100)
            if show {
                root = root.child(el().key("glass").transition(.none).absolute(x: 20, y: 20).size(80, 60)
                    .rounded(12).bg(.white).shadow(y: 6, blur: 14, color: .black)
                    .systemMaterial(.glass))
            }
            return root
        }
        let sink = CaptureSink()
        let frames = MacCPUFrames(sink: sink, alpha: true, scale: 1, anchor: .topLeft)
        let cpu = MacCPUWindow(frames: frames, threads: 1)
        cpu.prepareFrame(rt)
        var frame = rt.renderFrame(at: 0)
        let committed = rt.viewCommitCount
        func upload() throws -> MacCPUUpload {
            frame.clearColor = .zero
            let ok = try cpu.paint(frame, smoothing: .classic, compositor: false, atlasResets: 0, force: true)
            #expect(ok)
            #expect(cpu.present())
            return try #require(sink.uploads.last)
        }
        func center(_ upload: MacCPUUpload) -> ArraySlice<UInt8> {
            let index = upload.target.stride * 50 + 60 * 4
            return upload.target.pixels[index..<(index + 4)]
        }
        #expect(frame.materials.count == 1)
        let fallback = try upload()
        #expect(center(fallback).last == 255)
        let activated = rt.resolveCPUMaterials(&frame, transparent: true, mode: .native)
        #expect(activated.active && activated.rebuild && rt.nativeMaterials)
        let glass = try upload()
        #expect(glass.alpha && glass.bitmapInfo == MacCPUFrameLayout.bitmapInfo(alpha: true))
        #expect(center(glass).allSatisfy { $0 == 0 })
        let stable = rt.resolveCPUMaterials(&frame, transparent: true, mode: .native)
        #expect(stable.active && !stable.rebuild)
        let inactive = rt.resolveCPUMaterials(&frame, transparent: true, mode: .fallback)
        #expect(!inactive.active && inactive.rebuild && !rt.nativeMaterials)
        let restored = try upload()
        #expect(center(restored) == center(fallback))
        #expect(rt.viewCommitCount == committed)
        rt.resolveCPUMaterials(&frame, transparent: true, mode: .native)
        rt.update { show, _ in show = false }
        frame = rt.renderFrame(at: 0.1)
        let removed = rt.resolveCPUMaterials(&frame, transparent: true, mode: .native)
        #expect(!removed.active && !removed.rebuild && frame.materials.isEmpty)
    }

    @Test func overflowKeepsThePaintedFill() throws {
        let rt = Runtime(state: 0, viewport: Vec2(160, 40), pixelScale: 1) { _, _ in
            var root: El<Int> = el().size(160, 40)
            for k in 0...MAX_NATIVE_MATERIALS {
                root = root.child(el().key("m-\(k)").absolute(x: Float(k * 28 + 4), y: 6)
                    .size(20, 20).bg(.white).systemMaterial(.glass))
            }
            return root
        }
        let sink = CaptureSink()
        let frames = MacCPUFrames(sink: sink, alpha: true, scale: 1, anchor: .topLeft)
        let cpu = MacCPUWindow(frames: frames, threads: 1)
        cpu.prepareFrame(rt)
        var frame = rt.renderFrame(at: 0)
        rt.resolveCPUMaterials(&frame, transparent: true, mode: .native)
        frame.clearColor = .zero
        #expect(frame.materials.count == MAX_NATIVE_MATERIALS)
        let ok = try cpu.paint(frame, smoothing: .classic, compositor: false, atlasResets: 0, force: true)
        #expect(ok && cpu.present())
        let target = try #require(sink.uploads.last?.target)
        for k in 0...MAX_NATIVE_MATERIALS {
            let index = target.stride * 16 + (14 + k * 28) * 4
            #expect(target.pixels[index + 3] == (k < MAX_NATIVE_MATERIALS ? 0 : 255))
        }
    }

    #if os(macOS)
    @Test func switchingLayerBackendsPreservesTheEffectViewAndItsOrder() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        defer { window.close() }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        view.wantsLayer = true
        let cpu = CALayer()
        view.layer = cpu
        RuneMaterialHost.install(view, in: window)
        var owner: RuneMaterialHost?
        let prepared = RuneMaterialHost.forCPU(&owner, active: true, in: view)
        let host = try #require(prepared)
        let material = MaterialDraw(id: 7, material: .popover,
                                    rect: .fromXYWH(40, 10, 80, 50), radius: 8, continuous: false)
        host.presentCPU(draws: [material], in: view, layer: cpu, scale: 2, mode: .legacy, limit: 1) {}
        let effect = try #require(host.subviews.first { $0.alphaValue > 0 })
        #expect(effect.frame.origin.x == 20)
        let content = try #require(window.contentView)
        #expect(content.subviews.first === host && content.subviews.last === view)
        host.presentCPU(draws: [], in: view, layer: cpu, scale: 2, mode: .fallback, limit: 1) {}
        #expect(effect.alphaValue == 0)
        let metal = CAMetalLayer()
        view.layer = metal
        RuneMaterialHost.present(host: &owner, draws: [material], in: view,
                                 layer: metal, scale: 2, mode: .legacy) { _ in }
        #expect(owner === host && host.syncWatcher.metalLayer === metal)
        #expect(host.subviews.first { $0.alphaValue > 0 } === effect)
        #expect(content.subviews.filter { $0 is RuneMaterialHost }.count == 1)
    }
    #endif
}
#endif
