import Foundation
import Testing
@testable import Rune

private final class ExternalSurfaceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    var values: [String] { lock.withLock { events } }
    func append(_ value: String) { lock.withLock { events.append(value) } }
}

@Suite("External browser images and native surface upload plans")
struct WebExternalSurfaceTests {
    @Test func browserSizeAndGpuLimits() throws {
        #expect(try validateWebExternalSize([8192, 8192]) == [8192, 8192])
        #expect(try validateWebGpuSize([640, 360], maxTextureDimension2D: 1024) == [640, 360])
        for size: SIMD2<UInt32> in [[0, 2], [1, 0], [8193, 1], [512, UInt32.max]] {
            #expect(throws: NativeSurfaceError.self) { try validateWebExternalSize(size) }
        }
        #expect(throws: NativeSurfaceError.self) {
            try validateWebGpuSize([1, 1], maxTextureDimension2D: 0)
        }
        #expect(throws: NativeSurfaceError.self) {
            try validateWebGpuSize([513, 128], maxTextureDimension2D: 512)
        }
        #expect(effectiveWebMaxDim(16384) == 8192)
        #expect(clampWebExternalSize([8193, 999], maxTextureDimension2D: 16384) == [8192, 999])
        #expect(clampWebExternalSize([400, 200], maxTextureDimension2D: 128) == [128, 128])
        #expect(clampWebExternalSize([0, 10], maxTextureDimension2D: 8192) == nil)
        #expect(clampWebExternalSize([1, 10], maxTextureDimension2D: 0) == nil)
    }

    @Test func sourceKindsUseLegalCopiesAndClosePolicies() {
        let kinds = WebExternalImageKind.allCases
        #expect(kinds.map(\.name) == ["VideoFrame", "ImageBitmap", "HTMLCanvasElement", "OffscreenCanvas", "HTMLVideoElement"])
        for kind in kinds {
            #expect(kind.defaultCloseOnDrop == (kind == .videoFrame))
            #expect(kind.supportsClose == (kind == .videoFrame || kind == .imageBitmap))
            #expect(kind.supportsWebGPUCopy && kind.supportsCPUCanvasDraw)
            for flip in [true, false] {
                for premul in [true, false] {
                    let gpu = planGpuUploadPath(kind: kind, isWebGPU: true, flipY: flip, premultipliedAlpha: premul)
                    #expect(gpu == .directCopy)
                    let gl = planGpuUploadPath(kind: kind, isWebGPU: false, flipY: flip, premultipliedAlpha: premul)
                    let direct = kind == .htmlCanvas || kind == .htmlVideo ||
                        (kind == .imageBitmap && !flip && !premul)
                    #expect(gl == (direct ? .directCopy : .stageVia2dCanvas))
                }
            }
        }
    }

    @Test func allocationPlanPreservesExportedSnapshotsAndRollsBackInvalidSizes() throws {
        var slot = WebTextureSlot()
        func transition(_ width: UInt32, exported: Bool = false, matches: Bool = true) throws -> TextureSlotAction {
            try slot.transition(nextSize: [width, 120], exported: exported, sourceMatches: matches,
                                maxTextureDimension2D: 4096)
        }
        let start = try transition(160)
        #expect(start == .allocate(size: [160, 120], reason: .initial))
        let reuse = try transition(160)
        #expect(reuse == .reuse(size: [160, 120]))
        let resize = try transition(320)
        #expect(resize == .allocate(size: [320, 120], reason: .sizeChanged(from: [160, 120], to: [320, 120])))
        let snapshot = try transition(320, exported: true)
        #expect(snapshot == .allocate(size: [320, 120], reason: .exportedSnapshot))
        let switched = try transition(320, matches: false)
        #expect(switched == .allocate(size: [320, 120], reason: .sourceKindChanged))
        let previous = slot
        #expect(throws: NativeSurfaceError.self) { try transition(4097) }
        #expect(slot == previous)
        #expect(slot.allocations == 4 && slot.reuses == 1)
        slot.reset()
        #expect(slot.currentSize == nil)
    }

    @Test func canvasFitFillClipRotationAndMirror() throws {
        func plan(
            _ fit: SurfaceFit, _ size: SIMD2<UInt32> = [200, 100], _ rect: SIMD4<Float> = [10, 20, 100, 100],
            clip: SIMD4<Float> = [0, 0, 200, 200], orient: Orient = .up, mirror: Bool = false, alpha: Float = 0.75
        ) -> WebExternalCpuDrawPlan? {
            planCpuDraw(frameSize: size, drawRect: rect, drawClip: clip, fit: fit, place: .centered,
                        opacity: alpha, filter: fit == .fit ? .nearest : .linear, orient: orient, mirrored: mirror)
        }
        let fit = try #require(plan(.fit))
        #expect(fit.clip == [10, 20, 100, 100])
        #expect(fit.srcSize == [200, 100] && fit.alpha == 0.75 && !fit.smoothing)
        #expect(fit.transform == [0.5, 0, 0, 0.5, 60, 70])
        let fill = try #require(plan(.fill, clip: [20, 20, 80, 120]))
        #expect(fill.clip == [20, 20, 60, 100] && fill.smoothing)
        #expect(fill.transform == [1, 0, 0, 1, 60, 70])
        let clockwise = Orient(m00: 0, m01: 1, m10: -1, m11: 0)
        let rotated = try #require(plan(.stretch, [100, 50], [0, 0, 50, 100], orient: clockwise))
        #expect(rotated.transform == [0, 1, -1, 0, 25, 50])
        let mirrored = try #require(plan(.stretch, [100, 50], [0, 0, 100, 50], mirror: true))
        #expect(mirrored.transform == [-1, 0, 0, 1, 50, 25])
        #expect(plan(.fit, [0, 10]) == nil)
        #expect(plan(.fit, [10, 10], [.nan, 0, 10, 10]) == nil)
        #expect(plan(.fit, alpha: 0) == nil)
        #expect(plan(.fit, clip: [500, 500, 600, 600]) == nil)
        #expect(plan(.fit, orient: .init(m00: 2, m01: 0, m10: 0, m11: 1)) == nil)
    }

    @Test func finalLeaseClosesOnceAndRejectsInvalidSizes() throws {
        let log = ExternalSurfaceLog()
        func make(_ id: UInt32, _ kind: WebExternalImageKind, width: UInt32 = 12) throws -> WebExternalImage {
            try WebExternalImage(id: id, size: [width, 7], kind: kind) { handle, shouldClose in
                log.append("\(handle):\(shouldClose)")
            }
        }
        var keeper: WebExternalImage?
        do {
            let frame = try make(11, .videoFrame).onRelease { log.append("released") }
            keeper = frame.withFlipY(true).withPremultipliedAlpha(true)
            #expect(!frame.flipY && keeper?.flipY == true)
            #expect(!frame.premultipliedAlpha && keeper?.premultipliedAlpha == true)
            frame.observeSize([4, 5])
            #expect(try keeper?.currentSize() == [4, 5])
            #expect(keeper?.size == [12, 7])
            frame.observeSize([0, 0])
            #expect(throws: NativeSurfaceError.self) { try frame.currentSize() }
        }
        #expect(log.values.isEmpty)
        keeper = nil
        #expect(log.values == ["11:true", "released"])
        do {
            let canvas = try make(12, .htmlCanvas).closeOnDrop(true)
            #expect(!canvas.isCloseOnDrop)
        }
        do {
            let bitmap = try make(13, .imageBitmap).closeOnDrop(true)
            #expect(bitmap.isCloseOnDrop)
        }
        #expect(throws: NativeSurfaceError.self) { try make(14, .videoFrame, width: 0) }
        #expect(log.values == ["11:true", "released", "12:false", "13:true", "14:true"])
    }

    @Test func pushAndClearWakeWithPublishedRevision() throws {
        let log = ExternalSurfaceLog()
        let surface = NativeSurface()
        let start = surface.revision
        surface.setWaker { log.append(String(surface.revision)) }
        defer { surface.setWaker(nil) }
        try surface.pushBytes(.synthetic(width: 4, height: 2, index: 0), frameId: 1)
        let first = surface.revision
        surface.clear()
        #expect(start != first && first != surface.revision)
        #expect(log.values == [String(first), String(surface.revision)])
    }
}
