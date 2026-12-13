import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

@Suite("External video textures")
struct ExternalTextureTests {
    private let orientations: [Orient] = [
        .up, .rotate90CW, .rotate180, .rotate270CW, .flipH, .flipV, .transpose, .transverse
    ]

    private func close(_ lhs: SIMD3<Float>, _ rhs: SIMD3<Float>, tolerance: Float = 0.000_01) -> Bool {
        (lhs - rhs).magnitudeSquaredForTest <= tolerance * tolerance
    }

    @Test func descriptorValidationAndPackedColorMetadata() throws {
        for size: (UInt32, UInt32) in [(0, 8), (8, 0)] {
            #expect(throws: NativeSurfaceError.zeroDimensions) {
                try externalTextureDescriptor(size: size, format: .bgra, color: .srgb)
            }
        }
        #expect(throws: NativeSurfaceError.oddNv12Dimensions(width: 7, height: 8)) {
            try externalTextureDescriptor(size: (7, 8), format: .nv12Video, color: .srgb)
        }
        #expect(throws: NativeSurfaceError.oddP010Dimensions(width: 8, height: 7)) {
            try externalTextureDescriptor(size: (8, 7), format: .p010Full, color: .srgb)
        }
        #expect(throws: FrameError.invalidOrient) {
            try externalTextureDescriptor(size: (8, 8), format: .bgra, color: .srgb,
                                          orient: Orient(m00: 2, m01: 0, m10: 0, m11: 1))
        }
        for format: SurfacePixelFormat in [.bgra, .rgba, .rgba16Float] {
            let desc = try externalTextureDescriptor(size: (7, 5), format: format, color: .srgb, label: "packed")
            #expect(desc.format == .rgba)
            #expect(desc.label == "packed")
            #expect(desc.width == 7 && desc.height == 5)
            #expect(desc.yuvConversionMatrix == [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
        }
        let p3 = SurfaceColorInfo(matrix: .bt709, transfer: .srgb, gamut: .displayP3)
        let linear = SurfaceColorInfo(matrix: .bt709, transfer: .linear)
        let linearP3 = SurfaceColorInfo(matrix: .bt709, transfer: .linear, gamut: .displayP3)
        #expect(!formatMatchesTargetColorSpace(.bgra, .srgb, .linearSRGB))
        #expect(formatMatchesTargetColorSpace(.bgra, .srgb, .srgb))
        #expect(formatMatchesTargetColorSpace(.bgra, .srgb, .sourceEncoded))
        #expect(formatMatchesTargetColorSpace(.bgra, p3, .displayP3))
        #expect(!formatMatchesTargetColorSpace(.bgra, p3, .srgb))
        #expect(formatMatchesTargetColorSpace(.rgba16Float, linear, .linearSRGB))
        #expect(formatMatchesTargetColorSpace(.rgba16Float, linearP3, .linearDisplayP3))
        #expect(!formatMatchesTargetColorSpace(.rgba16Float, linear, .srgb))
        #expect(formatMatchesTargetColorSpace(.nv12Video, .srgb, .linearSRGB))
        #expect(formatMatchesTargetColorSpace(.p010Video, p3, .linearSRGB))
    }

    @Test func linearDescriptorsMatchIndependentNV12AndP010References() throws {
        let bytes: [SIMD3<UInt8>] = [
            [16, 128, 128], [235, 128, 128], [128, 128, 128],
            [128, 96, 172], [160, 150, 90], [92, 168, 140]
        ]
        let words: [SIMD3<UInt16>] = [
            [64, 512, 512], [940, 512, 512], [512, 512, 512],
            [512, 384, 680], [294, 387, 960], [658, 189, 100]
        ]
        for matrix: SurfaceMatrix in [.bt601, .bt709, .bt2020] {
            for transfer: SurfaceTransfer in [.linear, .srgb, .bt709] {
                for gamut: ColorGamut in [.srgb, .displayP3, .bt2020] {
                    let info = SurfaceColorInfo(matrix: matrix, transfer: transfer, gamut: gamut)
                    for format: SurfacePixelFormat in [.nv12Video, .nv12Full, .p010Video, .p010Full] {
                        let desc = try externalTextureDescriptor(size: (16, 8), format: format, color: info)
                        #expect(desc.format == .nv12)
                        #expect(desc.dstTransferFunction == .linear)
                        for i in words.indices {
                            let v = SIMD3<Float>(format.isP010 ? words[i] &<< 6 : SIMD3<UInt16>(clamping: bytes[i]))
                            let rgb = info.ycbcr(y: v.x, cb: v.y, cr: v.z, format: format)
                            // The external shader preserves excursions. Compare in-gamut samples
                            // against the display path, which clamps before transfer decoding.
                            guard rgb.min() >= 0, rgb.max() <= 1 else { continue }
                            let got = desc.convertYCbCr(v / (format.isP010 ? 65_535 : 255))
                            let want: SIMD3<Float>
                            if format.isP010 {
                                let w = words[i] &<< 6
                                want = ByteFrame.p010Reference(y: w.x, cb: w.y, cr: w.z, format: format, color: info)
                            } else {
                                let b = bytes[i]
                                want = ByteFrame.nv12Reference(y: b.x, cb: b.y, cr: b.z, format: format, color: info)
                            }
                            #expect(close(got, want), "\(format) \(info) \(i) \(got) \(want)")
                        }
                    }
                }
            }
        }
    }

    @Test func referenceMatricesAndD65White() throws {
        let matrices: [(SurfaceMatrix, [Float])] = [
            (.bt709, [
                1.1643836, 1.1643836, 1.1643836, 0,
                0, -0.2132486, 2.1124018, 0,
                1.7927411, -0.5329093, 0, 0,
                -0.9729451, 0.3014827, -1.1334022, 1
            ]),
            (.bt601, [
                1.1643836, 1.1643836, 1.1643836, 0,
                0, -0.3917623, 2.0172321, 0,
                1.5960268, -0.8129676, 0, 0,
                -0.8742022, 0.5316678, -1.0856308, 1
            ])
        ]
        for (matrix, expected) in matrices {
            let color = SurfaceColorInfo(matrix: matrix, transfer: .bt709)
            let desc = try externalTextureDescriptor(size: (4, 4), format: .nv12Video, color: color)
            for (actual, wanted) in zip(desc.yuvConversionMatrix, expected) {
                #expect(abs(actual - wanted) < 0.000_001)
            }
        }
        func encode(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
            func channel(_ c: Float) -> Float {
                c < 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
            }
            return SIMD3(channel(rgb.x), channel(rgb.y), channel(rgb.z))
        }
        for gamut: ColorGamut in [.srgb, .displayP3, .bt2020] {
            let color = SurfaceColorInfo(matrix: .bt709, transfer: .bt709, gamut: gamut)
            let rgb = ByteFrame.nv12Reference(y: 140, cb: 108, cr: 162, format: .nv12Video, color: color)
            let p3 = linearSrgbToP3(rgb)
            let targets: [(ExternalTextureColorSpace, SIMD3<Float>)] = [
                (.linearSRGB, rgb), (.srgb, encode(rgb)), (.linearDisplayP3, p3), (.displayP3, encode(p3))
            ]
            for (target, wanted) in targets {
                let desc = try externalTextureDescriptor(size: (8, 8), format: .nv12Video, color: color,
                                                        options: ExternalTextureOptions().withColorSpace(target))
                #expect(close(desc.convertYCbCr(SIMD3(235, 128, 128) / 255), SIMD3(repeating: 1)))
                #expect(close(desc.convertYCbCr(SIMD3(140, 108, 162) / 255), wanted))
            }
        }
    }

    @Test func hdrRequiresSourceEncodingAndPreservesNeutralSamples() throws {
        for transfer: SurfaceTransfer in [.pq, .hlg] {
            let info = SurfaceColorInfo(matrix: .bt2020, transfer: transfer, gamut: .bt2020)
            for target: ExternalTextureColorSpace in [.linearSRGB, .srgb, .linearDisplayP3, .displayP3] {
                do {
                    _ = try externalTextureDescriptor(size: (6, 4), format: .p010Video, color: info,
                                                       options: .init(colorSpace: target))
                    Issue.record("HDR external texture accepted a piecewise transfer target")
                } catch {
                    #expect(String(describing: error).contains(String(describing: transfer)))
                    #expect(String(describing: error).contains("sourceEncoded"))
                }
            }
            let raw = try externalTextureDescriptor(size: (6, 4), format: .p010Video, color: info,
                                                    options: .init(colorSpace: .sourceEncoded))
            #expect(raw.srcTransferFunction == .linear)
            #expect(raw.dstTransferFunction == .linear)
            #expect(raw.gamutConversionMatrix == [1, 0, 0, 0, 1, 0, 0, 0, 1])
            let sample = SIMD3<Float>(502, 512, 512) * 64 / 65535
            #expect(close(raw.convertYCbCr(sample), SIMD3(repeating: 0.5)))
        }
    }

    @Test func allSampleAndLoadTransforms() throws {
        for orient in orientations {
            for mirrored in [false, true] {
                let desc = try externalTextureDescriptor(size: (6, 4), format: .bgra, color: .srgb,
                                                         orient: orient, mirrored: mirrored)
                #expect((desc.width, desc.height) == orient.upright(width: 6, height: 4))
                let dims = SIMD2<Float>(Float(desc.width), Float(desc.height))
                for y in 0..<desc.height {
                    for x in 0..<desc.width {
                        let p = SIMD2(Float(x), Float(y))
                        let uv = (p + SIMD2(repeating: 0.5)) / dims
                        let dy = uv.y - 0.5
                        let dx = (mirrored ? 1 - uv.x : uv.x) - 0.5
                        let want = SIMD2(orient.m00 * dx + orient.m01 * dy + 0.5,
                                         orient.m10 * dx + orient.m11 * dy + 0.5)
                        let difference = desc.sampleCoordinates(uv) - want
                        #expect(abs(difference.x) + abs(difference.y) < 0.000_001)
                        #expect(desc.loadCoordinates(p) == (want * SIMD2(6, 4)).rounded(.down))
                    }
                }
                let raw = try externalTextureDescriptor(size: (6, 4), format: .bgra, color: .srgb,
                                                        orient: orient, mirrored: mirrored,
                                                        options: ExternalTextureOptions().withApplyOrient(false))
                #expect(raw.width == 6 && raw.height == 4)
                #expect(raw.sampleTransform == [1, 0, 0, 1, 0, 0])
                #expect(raw.loadTransform == raw.sampleTransform)
            }
        }
    }

    @Test func pendingDirectImportsBoundRevisionLifetimesInInsertionOrder() throws {
        func image(_ revision: UInt64) -> ImportedSurface {
            #if canImport(Metal)
            ImportedSurface(textures: [], frameId: 7, revision: revision, size: (1, 1),
                            format: .rgba, color: .srgb, orient: .up, mirrored: false)
            #else
            ImportedSurface(frameId: 7, revision: revision, size: (1, 1),
                            format: .rgba, color: .srgb, orient: .up, mirrored: false)
            #endif
        }
        var pending = PendingSurfaceImports()
        for revision: UInt64 in 100..<164 {
            #expect(pending.record(image(revision)) == nil)
        }
        #expect(pending.record(image(100)) == nil)
        #expect(pending.record(image(1))?.revision == 100)
        #expect(pending.remove(101)?.revision == 101)
        #expect(pending.remove(101) == nil)
        #expect(pending.record(image(101)) == nil)
        #expect(pending.record(image(2))?.revision == 102)
        let submitted = pending.takeAll()
        #expect(submitted.count == 64)
        #expect(submitted[100] == nil && submitted[101] != nil && submitted[102] == nil)
        #expect(submitted[1] != nil && submitted[2] != nil)
        #expect(pending.isEmpty)
        #expect(pending.record(image(1)) == nil)
        #expect(pending.takeAll().count == 1)
    }

    @Test func frozenRevisionsAndFrameAging() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let importer = try SurfaceImporter(device: device)
        #else
        let importer = SurfaceImporter()
        #endif
        let surface = NativeSurface()
        #expect(try importer.import(surface) == nil)
        let colors: [UInt8] = [0, 0, 255, 255, 0, 255, 0, 255]
        let frame = try ByteFrame(width: 2, height: 1, format: .bgra, color: .srgb, planes: [Data(colors)])
        try surface.pushBytesOriented(frame, orient: .rotate90CW, frameId: 73)
        let ext = try #require(try surface.externalTexture(using: importer))
        #expect(ext.frameId == 73)
        #expect(ext.dimensions == (1, 2))
        #expect(ext.size == (2, 1))
        #expect(ext.orientApplied)
        #expect(!ext.colorConvertedInShader)
        #expect(!ext.matchesTargetColorSpace)
        #expect(try ext.externalTexture.load(x: 0, y: 0) == SIMD4(1, 0, 0, 1))
        #expect(try ext.externalTexture.load(x: 0, y: 1) == SIMD4(0, 1, 0, 1))
        #expect(try ext.externalTexture.load(x: 1, y: 1) == .zero)
        #expect(try ext.externalTexture.sample([0.5, 0.5]) == SIMD4(0.5, 0.5, 0, 1))
        #expect(importer.residency().pinnedBytes == 8)
        surface.setMirrored(true)
        let raw = try #require(try importer.importExternal(surface, options: .init(colorSpace: .srgb, applyOrient: false)))
        #expect(raw.mirrored && !ext.mirrored)
        #expect(raw.revision == ext.revision)
        #expect(raw.dimensions == (2, 1))
        #expect(raw.matchesTargetColorSpace)
        let yuv = try ByteFrame(width: 2, height: 2, format: .nv12Video, color: .srgb,
                                planes: [Data([16, 235, 16, 235]), Data([128, 128])])
        try surface.pushBytes(yuv, frameId: 73)
        let next = try #require(try importer.importExternal(surface))
        #expect(next.revision != ext.revision)
        #expect(next.colorConvertedInShader && next.matchesTargetColorSpace)
        #expect(next.externalFormat == .nv12)
        #expect(next.imported.planes.count == 2)
        #expect(importer.residency().usedBytes == 6)
        #expect(importer.residency().allocations == 2)
        let white = try next.externalTexture.load(x: 0, y: 0)
        #expect(close([white.x, white.y, white.z], SIMD3(repeating: 1)))
        importer.noteFrameSubmitted()
        importer.pruneStale()
        #expect(importer.residency().evictableBytes == 6)
        importer.noteFrameSubmitted()
        importer.pruneStale()
        #expect(importer.residency() == ImportResidency())
        surface.clear()
        #expect(try importer.import(surface) == nil)
        #expect(try ext.externalTexture.load(x: 0, y: 0) == SIMD4(1, 0, 0, 1))
        ext.destroy()
        #expect(ext.bindingResource == nil)
        #expect(throws: NativeSurfaceError.self) { try ext.externalTexture.load(x: 0, y: 0) }
        importer.clear()
    }
}

private extension SIMD3 where Scalar == Float {
    var magnitudeSquaredForTest: Float { x * x + y * y + z * z }
}

#if canImport(CRuneOffscreenGL) && canImport(CRuneGL) && !canImport(Metal)
@MainActor
@Suite("Direct OpenGL surface imports")
struct ExternalGLTextureTests {
    /// Read a texture independently through a framebuffer so a test cannot
    /// accidentally pass by accessing the CPU copy of a submitted plane.
    private func pixel(_ texture: UInt32, x: Int32 = 0, y: Int32 = 0) throws -> SIMD4<UInt8> {
        typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Void
        typealias Generate = @convention(c) (Int32, UnsafeMutablePointer<UInt32>) -> Void
        typealias Delete = @convention(c) (Int32, UnsafePointer<UInt32>) -> Void
        typealias Bind = @convention(c) (UInt32, UInt32) -> Void
        typealias Attach = @convention(c) (UInt32, UInt32, UInt32, UInt32, Int32) -> Void
        typealias Read = @convention(c) (Int32, Int32, Int32, Int32, UInt32, UInt32, UnsafeMutableRawPointer) -> Void
        let get = try testGLFunction("glGetIntegerv", as: Get.self)
        let create = try testGLFunction("glGenFramebuffers", as: Generate.self)
        let drop = try testGLFunction("glDeleteFramebuffers", as: Delete.self)
        let bind = try testGLFunction("glBindFramebuffer", as: Bind.self)
        let attach = try testGLFunction("glFramebufferTexture2D", as: Attach.self)
        let read = try testGLFunction("glReadPixels", as: Read.self)
        var old: Int32 = 0, fbo: UInt32 = 0
        get(0x8CAA, &old)
        create(1, &fbo)
        defer {
            bind(0x8CA8, UInt32(bitPattern: old))
            drop(1, &fbo)
        }
        bind(0x8CA8, fbo)
        attach(0x8CA8, 0x8CE0, 0x0DE1, texture, 0)
        var result = SIMD4<UInt8>.zero
        read(x, y, 1, 1, 0x1908, 0x1401, &result)
        return result
    }

    @Test func delayedSubmitBoundsTheQueueAndKeepsExportedTexturesReadable() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let importer = try SurfaceImporter(glResolver: OffscreenGLContext.resolve)
        let source = NativeSurface()
        var retained: OpenGLSurfacePlanes?
        for i: UInt8 in 0..<80 {
            let frame = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb,
                                      planes: [Data([i, 9, 17, 255])])
            try source.pushBytes(frame, frameId: 7)
            let view = try #require(try importer.import(source)?.glTextures)
            if i == 0 { retained = view }
            #expect(try importer.import(source)?.glTextures === view)
            #expect(importer.residency().inFlightBytes == UInt64(min(Int(i) + 1, 64) * 4))
        }
        // A completed fence can leave an idle slot in the three-texture
        // byte ring. It contributes to allocations, not pending revisions.
        let queued = importer.residency()
        #expect(queued.usedBytes == 64 * 4 && queued.inFlightBytes == queued.usedBytes)
        #expect(queued.allocatedBytes == queued.usedBytes + queued.evictableBytes)
        #expect(queued.allocatedBytes == UInt64(queued.allocations) * 4)
        #expect(queued.evictableBytes <= 2 * 4)
        let first = try #require(retained?.texture)
        #expect(try pixel(first) == [0, 9, 17, 255])
        importer.submit()
        #expect(!importer.hasPendingSubmit)
        let submitted = importer.residency()
        #expect(submitted.inFlightBytes == 0 && submitted.usedBytes == 4)
        #expect(submitted.allocatedBytes == submitted.evictableBytes)
        let timeout = ContinuousClock.now.advanced(by: .seconds(3))
        while importer.pollCompletions() && ContinuousClock.now < timeout {
            Thread.sleep(forTimeInterval: 0.001)
        }
        #expect(!importer.hasPendingCompletions)
        importer.trimUnused()
        #expect(importer.residency().allocations == 1)
        importer.clear()
        #expect(!importer.hasPendingCompletions)
        #expect(importer.residency() == ImportResidency())
        #expect(try pixel(first) == [0, 9, 17, 255])
        withExtendedLifetime(retained) {}
    }

    @Test func immutablePackedAndBiPlanarTextureBindings() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        var retained: OpenGLSurfacePlanes?
        do {
            let importer = try SurfaceImporter(glResolver: OffscreenGLContext.resolve)
            let source = NativeSurface()
            let bytes = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb,
                                      planes: [Data([40, 80, 160, 255])])
            try source.pushBytes(bytes, frameId: 101)
            let ext = try #require(try importer.importExternal(source))
            let planes = try #require(ext.imported.glTextures)
            retained = planes
            let packed = try #require(planes.texture)
            #expect(planes.chroma == nil)
            #expect(planes.storageFormat == .rgba)
            #expect(try pixel(packed) == [40, 80, 160, 255])
            #expect(importer.residency().inFlightBytes == 4)
            #expect(importer.hasPendingSubmit)
            source.setMirrored(true)
            let again = try #require(try importer.import(source))
            #expect(again.glTextures === planes)
            #expect(again.mirrored && !ext.mirrored)
            importer.submit()
            #expect(!importer.hasPendingSubmit)
            #expect(importer.residency().evictableBytes == 4)
            let yuv = try ByteFrame(width: 2, height: 2, format: .nv12Video, color: .srgb,
                                    planes: [Data([16, 35, 220, 210]), Data([118, 132])])
            try source.pushBytes(yuv, frameId: 101)
            let nv12 = try #require(try importer.import(source)?.glTextures)
            let y = try #require(nv12.texture)
            let uv = try #require(nv12.chroma)
            #expect(try pixel(y, x: 1, y: 1).x == 210)
            #expect(try pixel(uv) == [118, 132, 0, 255])
            #expect(try pixel(packed) == [40, 80, 160, 255])
            let p010 = try ByteFrame(width: 2, height: 2, format: .p010Full, color: .srgb,
                                     planes: [Data([192, 63, 0, 0, 0, 0, 0, 0]), Data([64, 128, 128, 144])])
            try source.pushBytes(p010, frameId: 102)
            let tenBit = try #require(try importer.import(source)?.glTextures)
            let tenY = try #require(tenBit.texture)
            let tenUV = try #require(tenBit.chroma)
            #expect(try pixel(tenY) == [192, 63, 0, 255])
            #expect(try pixel(tenUV) == [64, 128, 128, 144])
            #expect(importer.residency().inFlightBytes == 18)
            importer.submit()
            importer.pollCompletions()
            importer.clear()
            #expect(!importer.hasPendingCompletions)
            #expect(importer.residency() == ImportResidency())
            #expect(try pixel(packed) == [40, 80, 160, 255])
            #expect(try importer.import(source)?.glTextures === tenBit)
        }
        #expect(retained?.texture == nil)
        #expect(retained?.names == [])
    }
}
#endif
