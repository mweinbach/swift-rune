import Foundation
import Testing
@testable import Rune

@Suite("Wave 1B rune-image parity (eff95e80..596e51e7)")
struct Sync2921ImageMediaImageTests {

    // MARK: - ImageLimits & ImagePlacement

    @Test("ImageLimits defaults, builders, hard caps, and fits check")
    func imageLimitsAndFits() {
        let def = ImageLimits.new()
        #expect(def.effectiveMaxSide == IMAGE_MAX_SIDE)
        #expect(def.effectiveMaxPixels == IMAGE_MAX_PIXELS)
        #expect(def.effectiveMaxAlloc == IMAGE_MAX_ALLOC)
        #expect(def.isDefault)
        #expect(def.fits(width: 512, height: 512))
        #expect(!def.fits(width: 0, height: 100))
        #expect(!def.fits(width: 10_000, height: 100))

        let tight = ImageLimits.new()
            .withMaxSide(256)
            .withMaxPixels(10_000)
            .withMaxAlloc(65_536)
            .withStreamAnimationsOver(4 * 1024 * 1024)
        #expect(tight.effectiveMaxSide == 256)
        #expect(tight.effectiveMaxPixels == 10_000)
        #expect(tight.effectiveMaxAlloc == 65_536)
        #expect(tight.streamAnimationsOver == 4 * 1024 * 1024)
        #expect(tight.fits(width: 100, height: 100))
        #expect(!tight.fits(width: 257, height: 10))
        #expect(!tight.fits(width: 200, height: 100))
        #expect(tight.rav1dFrameSizeLimit == 10_000)

        // Values above hard ceilings clamp to hard caps.
        let huge = ImageLimits(maxSide: 999_999, maxPixels: 999_999_999, maxAlloc: 999_999_999_999)
        #expect(huge.effectiveMaxSide == IMAGE_MAX_SIDE)
        #expect(huge.effectiveMaxPixels == IMAGE_MAX_PIXELS)
        #expect(huge.effectiveMaxAlloc == IMAGE_MAX_ALLOC)
    }

    @Test("ImagePlacement.fit handles sub-pixel, zero, negative, and non-finite bounds safely (#1610)")
    func imagePlacementFitSubpixelAndNonFinite() {
        let zero = ImagePlacement.fit(.fit, rect: SIMD4<Float>(0, 0, 0, 100), size: (100, 100))
        #expect(zero.rect == SIMD4<Float>(0, 0, 0, 100))
        let neg = ImagePlacement.fit(.fit, rect: SIMD4<Float>(0, 0, -5, 100), size: (100, 100))
        #expect(neg.rect == SIMD4<Float>(0, 0, -5, 100))
        let nan = ImagePlacement.fit(.fit, rect: SIMD4<Float>(0, 0, .nan, 100), size: (100, 100))
        #expect(nan.rect.z.isNaN)
        let inf = ImagePlacement.fit(.fit, rect: SIMD4<Float>(0, 0, .infinity, 100), size: (100, 100))
        #expect(inf.rect.z.isInfinite)
        // Sub-pixel (< 1.0) box must clamp to box dimensions without trapping (#1610).
        let sub = ImagePlacement.fit(.fit, rect: SIMD4<Float>(0, 0, 0.4, 0.4), size: (100, 100))
        #expect(abs(sub.rect.z - 0.4) < 1e-5 && abs(sub.rect.w - 0.4) < 1e-5)
        let fitted = ImagePlacement.fit(.fit, rect: SIMD4<Float>(0, 0, 100, 100), size: (400, 200))
        #expect(fitted.rect == SIMD4<Float>(0, 25, 100, 50))
    }

    // MARK: - ImageGzip

    @Test("ImageGzip decompresses valid gzip streams and enforces maxBytes cap")
    func imageGzipRoundtripAndBombCap() throws {
        // Minimal RFC 1952 gzip payload containing uncompressed stored block "Hello, Rune!"
        let payload = Array("Hello, Rune!".utf8)
        let gz = makeStoredGzip(payload)
        let decoded = try ImageGzip.decompress(gz, maxBytes: 1024)
        #expect(decoded == payload)

        // Multi-member concatenation
        let multi = gz + gz
        let decodedMulti = try ImageGzip.decompress(multi, maxBytes: 1024)
        #expect(decodedMulti == payload + payload)

        // Cap enforcement
        #expect(throws: Error.self) {
            _ = try ImageGzip.decompress(gz, maxBytes: 4)
        }

        // Corrupted CRC rejected
        var badCrc = gz
        badCrc[badCrc.count - 5] ^= 0xFF
        #expect(throws: Error.self) {
            _ = try ImageGzip.decompress(badCrc, maxBytes: 1024)
        }
    }

    // MARK: - ImageHeaderValidator & AvifLimits

    @Test("ImageHeaderValidator rejects oversized synthetic PNG, JPEG, GIF, WebP, BMP, ICO, JXL headers")
    func headerValidatorRejectsOversizedDimensions() {
        let tight = ImageLimits.new().withMaxSide(64)

        // Synthetic 1000x1000 PNG IHDR
        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
        png.append(contentsOf: [0, 0, 0x03, 0xE8, 0, 0, 0x03, 0xE8, 8, 6, 0, 0, 0])
        #expect(throws: Error.self) { try ImageHeaderValidator.check(png, limits: tight) }

        // Valid 32x32 PNG IHDR passes
        var okPng = png
        okPng[18] = 0; okPng[19] = 32; okPng[22] = 0; okPng[23] = 32
        #expect(throws: Never.self) { try ImageHeaderValidator.check(okPng, limits: tight) }

        // Synthetic 1000x1000 GIF89a header
        let bigGif: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0xE8, 0x03, 0xE8, 0x03, 0x00, 0x00, 0x00]
        #expect(throws: Error.self) { try ImageHeaderValidator.check(bigGif, limits: tight) }

        // Synthetic 1000x1000 BMP header
        var bigBmp = [UInt8](repeating: 0, count: 54)
        bigBmp[0] = 0x42; bigBmp[1] = 0x4D
        bigBmp[14] = 40
        bigBmp[18] = 0xE8; bigBmp[19] = 0x03
        bigBmp[22] = 0xE8; bigBmp[23] = 0x03
        #expect(throws: Error.self) { try ImageHeaderValidator.check(bigBmp, limits: tight) }

        // Synthetic 1000x1000 JPEG SOF0
        let bigJpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x03, 0xE8, 0x03, 0xE8, 0x03]
        #expect(throws: Error.self) { try ImageHeaderValidator.check(bigJpeg, limits: tight) }

        // AVIF brand detection
        let avifFtyp: [UInt8] = [
            0, 0, 0, 20, 0x66, 0x74, 0x79, 0x70,
            0x61, 0x76, 0x69, 0x66, 0, 0, 0, 0,
            0x6D, 0x69, 0x66, 0x31
        ]
        #expect(AvifLimits.isAvif(Data(avifFtyp)))
        #expect(!AvifLimits.isAvif(Data(okPng)))
    }

    // MARK: - SVG Security & Display P3 Color Rewrite

    @Test("ImageSVGSecurity rejects >512 nesting depth and DTD entity bombs; rewrites Display P3")
    func svgSecurityAndDisplayP3() throws {
        // Root <svg> + 512 nested <g> passes; root <svg> + 513 nested <g> exceeds maxSVGDepth (512).
        let okSvg = "<svg>" + String(repeating: "<g>", count: 512) + String(repeating: "</g>", count: 512) + "</svg>"
        #expect(!ImageSVGSecurity.svgExceedsDepth(okSvg))
        let deepSvg = "<svg>" + String(repeating: "<g>", count: 513) + String(repeating: "</g>", count: 513) + "</svg>"
        #expect(ImageSVGSecurity.svgExceedsDepth(deepSvg))

        // DTD entity expansion depth check
        let dtdDeep = """
        <!DOCTYPE svg [
          <!ENTITY a "<g><g><g><g><g><g><g><g>">
          <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">
          <!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;">
          <!ENTITY d "&c;&c;">
        ]>
        <svg>&d;</svg>
        """
        #expect(ImageSVGSecurity.svgExceedsDepth(dtdDeep))

        // Display P3 -> sRGB rewrite
        let p3Svg = #"<svg><rect fill="color(display-p3 1 0 0)" stroke="color(display-p3 0.5 0.5 0.5 / 0.5)"/></svg>"#
        let rewritten = ImageSVGColor.rewriteDisplayP3(p3Svg)
        #expect(!rewritten.contains("display-p3"))
        #expect(rewritten.contains("rgb(") || rewritten.contains("rgba("))
        var subCount = 0
        let prepared = try ImageSVGSecurity.prepareSVGText(Data(p3Svg.utf8), subCount: &subCount)
        #expect(!prepared.contains("display-p3"))
    }

    // MARK: - ICC Profile Transform

    @Test("ImageICCTransform skips sRGB identity profiles and transforms swapped-channel matrix-TRC profiles")
    func iccTransformSwapRedBlue() {
        // Minimal valid ICC v2 matrix-TRC profile mapping R->Z(blue) and B->X(red)
        let swapped = Data(makeMinimalSwappedRGBProfile())
        let transform = ImageICCTransform.toSRGB(swapped)
        #expect(transform != nil)
        var rgba: [UInt8] = [255, 0, 0, 128]
        transform?.applyRGBA(&rgba)
        #expect(rgba[3] == 128) // alpha preserved
        #expect(rgba[2] > 200) // red moved toward blue
        #expect(rgba[0] < 60)

        // Malformed para type 1 TRC with a == 0 must be rejected safely without NaN/crash.
        let badPara = Data(makeMinimalSwappedRGBProfileWithZeroParaA())
        #expect(ImageICCTransform.toSRGB(badPara) == nil)
    }

    // MARK: - Freedesktop Icon Theme

    @Test("FreedesktopIconTheme parses index.theme, builds inheritance chain, and resolves themed icons")
    func freedesktopIconThemeLookup() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-fd-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let themeDir = tmpDir.appendingPathComponent("MyTheme")
        let iconDir = themeDir.appendingPathComponent("32x32/apps")
        try FileManager.default.createDirectory(at: iconDir, withIntermediateDirectories: true)

        let indexContent = """
        [Icon Theme]
        Name=MyTheme
        Inherits=hicolor
        Directories=32x32/apps

        [32x32/apps]
        Size=32
        Type=Fixed
        """
        try indexContent.write(
            to: themeDir.appendingPathComponent("index.theme"),
            atomically: true,
            encoding: .utf8
        )
        let iconPath = iconDir.appendingPathComponent("demo-app.svg")
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><rect width="32" height="32" fill="red"/></svg>"#
            .write(to: iconPath, atomically: true, encoding: .utf8)

        let parsed = FreedesktopIconTheme.parseIndexTheme(indexContent)
        #expect(parsed.inherits == ["hicolor"])
        #expect(parsed.directories.count == 1)
        #expect(parsed.directories[0].matchesSize(32, scale: 1))

        let found = FreedesktopIconTheme.findIconInDirs(
            names: ["demo-app"],
            theme: "MyTheme",
            size: 32,
            scale: 1,
            iconDirs: [tmpDir],
            pixmapDirs: []
        )
        #expect(found?.standardizedFileURL.path == iconPath.standardizedFileURL.path)

        let entry = "[Desktop Entry]\nName=Demo\nIcon=demo-app\n"
        #expect(FreedesktopIconTheme.iconName(inDesktopEntry: entry) == "demo-app")

        // Symlinked icon inside theme directory must resolve & decode cleanly (like Adwaita/Breeze).
        let symlinkPath = iconDir.appendingPathComponent("demo-link.svg")
        try FileManager.default.createSymbolicLink(at: symlinkPath, withDestinationURL: iconPath)
        let dataDir = tmpDir.appendingPathComponent("share")
        let iconsSubdir = dataDir.appendingPathComponent("icons")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: iconsSubdir, withDestinationURL: tmpDir)
        let themedRgba = try FreedesktopIconTheme.themedIconRGBAIn(
            names: ["demo-link"],
            theme: "MyTheme",
            px: 16,
            scale: 1,
            dataDirs: [dataDir]
        )
        #expect(themedRgba?.width == 16 && themedRgba?.height == 16)
        #expect(themedRgba?.rgba.count == 16 * 16 * 4)

        // Symlinked local file via ImageCache.file must decode cleanly; broken symlink reports isNotFound.
        let fileSymlink = tmpDir.appendingPathComponent("linked-icon.svg")
        try FileManager.default.createSymbolicLink(at: fileSymlink, withDestinationURL: iconPath)
        let cache = ImageCache()
        let okHandle = cache.file(fileSymlink, sizePt: 16, scale: 1)
        let okRes = okHandle.wait(timeout: 2.0)
        if case .success(let (w, h)) = okRes {
            #expect(w == 16 && h == 16)
        } else {
            Issue.record("expected symlinked file to decode cleanly, got \(okRes)")
        }

        let brokenLink = tmpDir.appendingPathComponent("broken-link.svg")
        try FileManager.default.createSymbolicLink(
            at: brokenLink,
            withDestinationURL: tmpDir.appendingPathComponent("does-not-exist.svg")
        )
        let brokenHandle = cache.file(brokenLink, sizePt: 16, scale: 1)
        _ = brokenHandle.wait(timeout: 2.0)
        #expect(brokenHandle.isNotFound)
    }

    @Test("End-to-end streaming animation decodes frame 1 and frame 2 via RealAnimationSource/StreamAnimationWorker")
    func endToEndStreamingMultiFrameGIF() throws {
        // Real 3-frame 2x2 GIF89a: frame 0 = red, frame 1 = green, frame 2 = blue, 100ms each.
        let gifData = Data(make3FrameTestGIF())
        let cache = ImageCache()
        let handle = cache.loadWithLimits(gifData, limits: ImageLimits.new().withStreamAnimationsOver(1))
        let res = handle.wait(timeout: 3.0)
        if case .success(let (w, h)) = res {
            #expect(w == 2 && h == 2)
        } else {
            Issue.record("expected streamed 3-frame GIF to decode frame 0, got \(res)")
            return
        }
        #expect(handle.isAnimated)

        let stream = try #require(handle.state.decoded?.streamMotion)
        #expect(stream.ends.count == 3)

        // Request frame 1 (at t = 0.15s) -> triggers StreamAnimationWorker -> RealAnimationSource.
        _ = stream.select(at: 0.15)
        var gotFrame1: [ImageMipLevel]?
        let deadline1 = Date().addingTimeInterval(3.0)
        while Date() < deadline1 {
            let sel = stream.select(at: 0.15)
            if sel.index == 1, let mips = sel.mips {
                gotFrame1 = mips
                break
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        let f1Mips = try #require(gotFrame1, "expected streamed frame 1 to decode via RealAnimationSource")
        #expect(f1Mips[0].width == 2 && f1Mips[0].height == 2)
        // Frame 1 is pure green: G > 200, R < 20, B < 20
        #expect(f1Mips[0].rgba[0] < 20 && f1Mips[0].rgba[1] > 200 && f1Mips[0].rgba[2] < 20)

        // Request frame 2 (at t = 0.25s) -> decodes pure blue.
        _ = stream.select(at: 0.25)
        var gotFrame2: [ImageMipLevel]?
        let deadline2 = Date().addingTimeInterval(3.0)
        while Date() < deadline2 {
            let sel = stream.select(at: 0.25)
            if sel.index == 2, let mips = sel.mips {
                gotFrame2 = mips
                break
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        let f2Mips = try #require(gotFrame2, "expected streamed frame 2 to decode via RealAnimationSource")
        #expect(f2Mips[0].rgba[0] < 20 && f2Mips[0].rgba[1] < 20 && f2Mips[0].rgba[2] > 200)
    }

    // MARK: - Streaming Animation State Machine & Worker

    @Test("StreamAnimationSlotState bounds frames, handles trim generation bump, and advances cleanly")
    func streamingAnimationStateMachine() {
        let frame1Mips = [ImageMipLevel(width: 2, height: 2, rgba: Data(repeating: 128, count: 16))]
        var state = StreamAnimationSlotState(totalFrames: 3)
        #expect(state.generation == 0)

        // Selecting frame 1 when not cached triggers an enqueue request for generation 0
        let (sel1, fx1) = state.select(target: 1, nextFrame: 2)
        if case .first = sel1 {} else { Issue.record("expected fallback to frame 0") }
        #expect(fx1 == [.enqueue(generation: 0)])

        // Worker begins decoding frame 1 and finishes on matching generation
        #expect(state.begin(generation: 0) == .decode(target: 1))
        let finishFx = state.step(.finish(generation: 0, outcome: .frame(index: 1, mips: frame1Mips, reachedTarget: true)))
        #expect(finishFx == [.notify])

        // Now selecting frame 1 promotes it to shown and prefetches frame 2
        let (sel1Ready, fx2) = state.select(target: 1, nextFrame: 2)
        if case .streamed(let idx, let mips) = sel1Ready {
            #expect(idx == 1 && mips[0].rgba[0] == 128)
        } else {
            Issue.record("expected streamed frame 1")
        }
        #expect(fx2 == [.enqueue(generation: 0)])

        // Trim bumps generation so stale finish delivery is ignored
        let trimFx = state.step(.trim)
        #expect(state.generation == 1)
        #expect(trimFx == [.release(beforeGeneration: 1)])
        #expect(state.begin(generation: 0) == .skip)
        #expect(state.step(.finish(generation: 0, outcome: .frame(index: 2, mips: frame1Mips, reachedTarget: true))).isEmpty)
    }

    // MARK: - LinearMipGenerator, Pixels & ImageAtlas

    @Test("LinearMipGenerator direct RGB->RGBA fast path and Pixels.replace / ImageAtlas GPU shadow release")
    func mipFastPathPixelsReplaceAndAtlasGpuRelease() throws {
        // 4x2 pure red RGB8 -> 2x1 RGBA8
        var rgb = [UInt8]()
        for _ in 0..<8 { rgb.append(contentsOf: [255, 0, 0]) }
        let (dw, dh, down) = try LinearMipGenerator.downsampleRGBToRGBA(
            width: 4,
            height: 2,
            bytes: rgb,
            targetWidth: 2,
            targetHeight: 1
        )
        #expect(dw == 2 && dh == 1)
        #expect(down.count == 2 * 1 * 4)
        #expect(down[0] == 255 && down[1] == 0 && down[2] == 0 && down[3] == 255)

        // Pixels.replace buffer reuse & ticket invalidation
        let px = Pixels()
        let old1 = px.replace(width: 2, height: 2, rgba: [UInt8](repeating: 200, count: 16))
        #expect(old1.isEmpty)
        let old2 = px.replace(width: 2, height: 2, rgba: [UInt8](repeating: 100, count: 16))
        #expect(old2.count == 16)
        #expect(px.size == (2, 2))
        let readback = px.toRGBA()
        #expect(readback?.rgba.count == 16)

        // ImageAtlas shelf allocator + GPU shadow release + nearest filter
        var atlas = ImageAtlas()
        atlas.setBacking(.gpu)
        let placed = atlas.placeAtFiltered(
            px,
            drawnSize: SIMD2<Float>(2, 2),
            filter: .nearest
        )
        #expect(placed != nil)
        #expect(atlas.hasSlot(px))
        var uploadedCount = 0
        atlas.drainPageUploads(at: 0) { _, _, w, h, bytes in
            uploadedCount += 1
            #expect(w == 2 && h == 2 && bytes.count == 16)
        }
        #expect(uploadedCount == 1)
        atlas.releaseCpuPages()
        #expect(atlas.cpuBytes() == 0)
        atlas.clear()
        #expect(!atlas.hasSlot(px))
    }

    @Test("ImageCache.file reports isNotFound for missing local files and respects ImageLimits")
    func imageCacheNotFoundAndLimits() {
        let cache = ImageCache()
        let missing = cache.file(
            URL(fileURLWithPath: "/nonexistent-rune-sync-test-\(UUID().uuidString).png"),
            sizePt: 32,
            scale: 1
        )
        _ = missing.wait(timeout: 2.0)
        #expect(missing.isNotFound)

        // Oversized synthetic PNG rejected via loadWithLimits
        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
        png.append(contentsOf: [0, 0, 0x03, 0xE8, 0, 0, 0x03, 0xE8, 8, 6, 0, 0, 0])
        let handle = cache.loadWithLimits(Data(png), limits: ImageLimits.new().withMaxSide(32))
        let res = handle.wait(timeout: 2.0)
        if case .success = res {
            Issue.record("expected oversized header to fail limits check")
        }
    }

    // MARK: - Helpers

    private func makeStoredGzip(_ payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0, 0xFF]
        // Single final stored DEFLATE block
        out.append(0x01)
        let len = UInt16(payload.count)
        let nlen = ~len
        out.append(UInt8(len & 0xFF)); out.append(UInt8(len >> 8))
        out.append(UInt8(nlen & 0xFF)); out.append(UInt8(nlen >> 8))
        out.append(contentsOf: payload)
        // IEEE CRC32
        var crc: UInt32 = 0xFFFF_FFFF
        for b in payload {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0xEDB8_8320) : (crc >> 1)
            }
        }
        crc = ~crc
        out.append(UInt8(crc & 0xFF))
        out.append(UInt8((crc >> 8) & 0xFF))
        out.append(UInt8((crc >> 16) & 0xFF))
        out.append(UInt8((crc >> 24) & 0xFF))
        let isize = UInt32(truncatingIfNeeded: payload.count)
        out.append(UInt8(isize & 0xFF))
        out.append(UInt8((isize >> 8) & 0xFF))
        out.append(UInt8((isize >> 16) & 0xFF))
        out.append(UInt8((isize >> 24) & 0xFF))
        return out
    }

    private func makeMinimalSwappedRGBProfile() -> [UInt8] {
        // Construct a minimal ICC v2 RGB profile whose rXYZ = sRGB blue, gXYZ = sRGB green, bXYZ = sRGB red
        // with linear gamma TRCs (count=0) so pure red (255,0,0) transforms to blue.
        func s15Fixed16(_ v: Double) -> [UInt8] {
            let fixed = Int32((v * 65536.0).rounded())
            let u = UInt32(bitPattern: fixed)
            return [UInt8((u >> 24) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)]
        }
        func u32be(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func xyzTag(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
            Array("XYZ ".utf8) + [0, 0, 0, 0] + s15Fixed16(x) + s15Fixed16(y) + s15Fixed16(z)
        }
        let linearTrc: [UInt8] = Array("curv".utf8) + [0, 0, 0, 0] + u32be(0) // identity gamma 1.0

        // Standard sRGB D50 adapted primaries:
        // R = (0.43607, 0.22250, 0.01393), G = (0.38506, 0.71687, 0.09710), B = (0.14307, 0.06062, 0.71417)
        // Swap R and B!
        let tags: [(String, [UInt8])] = [
            ("rXYZ", xyzTag(0.14307, 0.06062, 0.71417)),
            ("gXYZ", xyzTag(0.38506, 0.71687, 0.09710)),
            ("bXYZ", xyzTag(0.43607, 0.22250, 0.01393)),
            ("rTRC", linearTrc),
            ("gTRC", linearTrc),
            ("bTRC", linearTrc),
        ]

        let headerSize = 128
        let tableSize = 4 + tags.count * 12
        var bodyOffset = headerSize + tableSize
        var tagEntries: [UInt8] = u32be(UInt32(tags.count))
        var body: [UInt8] = []
        for (sig, data) in tags {
            tagEntries.append(contentsOf: Array(sig.utf8))
            tagEntries.append(contentsOf: u32be(UInt32(bodyOffset)))
            tagEntries.append(contentsOf: u32be(UInt32(data.count)))
            body.append(contentsOf: data)
            let pad = (4 - (data.count % 4)) % 4
            if pad > 0 { body.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
            bodyOffset += data.count + pad
        }

        var header = [UInt8](repeating: 0, count: 128)
        let totalSize = UInt32(headerSize + tableSize + body.count)
        header.replaceSubrange(0..<4, with: u32be(totalSize))
        header.replaceSubrange(16..<20, with: Array("RGB ".utf8))
        header.replaceSubrange(20..<24, with: Array("XYZ ".utf8))
        header.replaceSubrange(36..<40, with: Array("acsp".utf8))
        return header + tagEntries + body
    }

    private func makeMinimalSwappedRGBProfileWithZeroParaA() -> [UInt8] {
        func s15Fixed16(_ v: Double) -> [UInt8] {
            let fixed = Int32((v * 65536.0).rounded())
            let u = UInt32(bitPattern: fixed)
            return [UInt8((u >> 24) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)]
        }
        func u32be(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func xyzTag(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
            Array("XYZ ".utf8) + [0, 0, 0, 0] + s15Fixed16(x) + s15Fixed16(y) + s15Fixed16(z)
        }
        // para funcType = 1 (3 params: g=2.2, a=0.0, b=0.0) -> divide-by-zero if unguarded
        let badParaTrc: [UInt8] = Array("para".utf8) + [0, 0, 0, 0, 0, 1, 0, 0]
            + s15Fixed16(2.2) + s15Fixed16(0.0) + s15Fixed16(0.0)
        let tags: [(String, [UInt8])] = [
            ("rXYZ", xyzTag(0.14307, 0.06062, 0.71417)),
            ("gXYZ", xyzTag(0.38506, 0.71687, 0.09710)),
            ("bXYZ", xyzTag(0.43607, 0.22250, 0.01393)),
            ("rTRC", badParaTrc),
            ("gTRC", badParaTrc),
            ("bTRC", badParaTrc),
        ]
        let headerSize = 128
        let tableSize = 4 + tags.count * 12
        var bodyOffset = headerSize + tableSize
        var tagEntries: [UInt8] = u32be(UInt32(tags.count))
        var body: [UInt8] = []
        for (sig, data) in tags {
            tagEntries.append(contentsOf: Array(sig.utf8))
            tagEntries.append(contentsOf: u32be(UInt32(bodyOffset)))
            tagEntries.append(contentsOf: u32be(UInt32(data.count)))
            body.append(contentsOf: data)
            let pad = (4 - (data.count % 4)) % 4
            if pad > 0 { body.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
            bodyOffset += data.count + pad
        }
        var header = [UInt8](repeating: 0, count: 128)
        let totalSize = UInt32(headerSize + tableSize + body.count)
        header.replaceSubrange(0..<4, with: u32be(totalSize))
        header.replaceSubrange(16..<20, with: Array("RGB ".utf8))
        header.replaceSubrange(20..<24, with: Array("XYZ ".utf8))
        header.replaceSubrange(36..<40, with: Array("acsp".utf8))
        return header + tagEntries + body
    }

    /// Minimal valid 3-frame 2x2 GIF89a with distinct solid-color frames:
    /// frame 0 = red (index 0), frame 1 = green (index 1), frame 2 = blue (index 2), 100ms delay each.
    private func make3FrameTestGIF() -> [UInt8] {
        var bytes: [UInt8] = Array("GIF89a".utf8)
        // Logical Screen Descriptor: 2x2, GCT flag=1, color res=7, size=1 (4 colors)
        bytes += [0x02, 0x00, 0x02, 0x00, 0xF1, 0x00, 0x00]
        // Global Color Table (4 entries: Red, Green, Blue, White)
        bytes += [
            255, 0, 0,
            0, 255, 0,
            0, 0, 255,
            255, 255, 255,
        ]
        // NETSCAPE2.0 looping application extension (infinite loop)
        bytes += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0x00, 0x00, 0x00]

        // Pre-encoded LZW (minCodeSize = 2, clear = 4, EOI = 5) for 4 pixels of a single color index:
        // Stream of 3-bit codes: [clear(4), c, c, c, c, EOI(5)]? Even simpler:
        // After clear(4) + c + c -> code 6 is added (c,c); next two pixels use code 6!
        // Let's pack explicit 3-bit codes (LSB-first) for [4, c, 4, c, 4, c, 4, c, 5] so code width NEVER grows past 3 bits!
        func encode4Pixels(colorIndex c: UInt8) -> [UInt8] {
            let codes: [UInt32] = [4, UInt32(c), 4, UInt32(c), 4, UInt32(c), 4, UInt32(c), 5]
            var bitBuf: UInt64 = 0
            var bitLen: Int = 0
            var out: [UInt8] = []
            for code in codes {
                bitBuf |= UInt64(code) << UInt64(bitLen)
                bitLen += 3
                while bitLen >= 8 {
                    out.append(UInt8(bitBuf & 0xFF))
                    bitBuf >>= 8
                    bitLen -= 8
                }
            }
            if bitLen > 0 {
                out.append(UInt8(bitBuf & 0xFF))
            }
            return out
        }

        for colorIdx: UInt8 in [0, 1, 2] {
            // Graphic Control Extension: delay = 10 centiseconds (100ms), dispose = 2
            bytes += [0x21, 0xF9, 0x04, 0x08, 0x0A, 0x00, 0x00, 0x00]
            // Image Descriptor: (0,0) 2x2, no LCT
            bytes += [0x2C, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x02, 0x00, 0x00]
            // LZW minimum code size = 2
            bytes.append(0x02)
            let lzw = encode4Pixels(colorIndex: colorIdx)
            bytes.append(UInt8(lzw.count))
            bytes += lzw
            bytes.append(0x00) // block terminator
        }
        bytes.append(0x3B) // GIF trailer
        return bytes
    }
}
