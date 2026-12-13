import Foundation
import Testing
@testable import Rune

@Suite("Bounded image preflight")
struct ImagePreflightTests {
    private func png(_ w: UInt8, _ h: UInt8) -> [UInt8] {
        [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, w, 0, 0, 0, h]
    }

    @Test func dimensionsFromHeadersWithoutPixelData() throws {
        let jpeg: [UInt8] = [255, 216, 255, 192, 0, 8, 8, 0, 5, 0, 7]
        let bmp: [UInt8] = [66, 77] + Array(repeating: 0, count: 12) + [40, 0, 0, 0, 7, 0, 0, 0, 251, 255, 255, 255]
        let gif = Array("GIF89a".utf8) + [7, 0, 5, 0]
        for bytes in [png(7, 5), jpeg, bmp, gif] {
            let (w, h) = try ImageHeaderValidator.probeDimensions(bytes, limits: .new().withMaxPixels(35))
            #expect(w == 7 && h == 5)
            #expect(throws: ImageLoadError.self) {
                try ImageHeaderValidator.probeDimensions(bytes, limits: .new().withMaxAlloc(139))
            }
        }
        #expect(throws: ImageLoadError.self) {
            try ImageHeaderValidator.probeDimensions(png(0, 5), limits: .new())
        }
    }

    @Test func nestedFramesAndIconEntriesChargeLargestArea() throws {
        let gif = Array("GIF87a".utf8) + [1, 0, 1, 0, 0, 0, 0, 44, 0, 0, 0, 0, 7, 0, 5, 0, 0]
        let icon: [UInt8] = [0, 0, 1, 0, 2, 0,
                             8, 1, 0, 0, 1, 0, 32, 0, 24, 0, 0, 0, 38, 0, 0, 0,
                             7, 5, 0, 0, 1, 0, 32, 0, 24, 0, 0, 0, 62, 0, 0, 0]
        let webp = Array("RIFF    WEBPVP8X".utf8) + [10, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let frame = Array("ANMF".utf8) + [16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 4, 0, 0, 0, 0, 0, 0]
        for bytes in [gif, icon + png(8, 1) + png(7, 5), webp + frame] {
            let (w, h) = try ImageHeaderValidator.probeDimensions(bytes, limits: .new())
            #expect(w == 7 && h == 5)
            #expect(throws: ImageLoadError.self) {
                try ImageHeaderValidator.probeDimensions(bytes, limits: .new().withMaxPixels(34))
            }
        }
    }

    @Test func svgPreflightMatchesRasterAndBudget() throws {
        for text in [
            #"<svg viewBox="0 0 100 50" width="10.2"><rect width="5" height="2"/></svg>"#,
            #"<svg viewBox="10 20 90 60" height="15" />"#,
            #"<svg width="1" height="0.001"/>"#
        ] {
            let bytes = Data(text.utf8)
            let (w, h) = try ImageCache.svgPreflightDimensions(bytes, limits: .new())
            let raster = try ImageCache.rasterizeSVGWithIntrinsic(bytes, targetMaxSide: 0)
            #expect(w == raster.0 && h == raster.1)
            #expect(throws: ImageLoadError.self) {
                try ImageCache.svgPreflightDimensions(bytes, limits: .new().withMaxPixels(UInt64(w * h) - 1))
            }
        }
        #expect(throws: ImageLoadError.self) {
            try ImageCache.svgPreflightDimensions(Data("<svg>".utf8), limits: .new())
        }
    }

    @Test func localPathDeviceGuards() throws {
        for path in [#"\\server\share\a"#, "//server/a", #"/\host/a"#, #"\??\C:\foo"#, #"C:\tmp\NUL.png"#,
                     "a/COM1.JPG", "aux.jpg", "a/LPT9/name", "pRn", "con", "file:///tmp/%63on.txt",
                     "file://localhost/%5Cshare", "file:///tmp/%00a", "/tmp/null\0.png"] {
            #expect(throws: ImageLoadError.self) { try ImageCache.filePath(for: path).get() }
        }
        for path in ["a/context", "a/auxiliary", "lpt0", "COM10.ico", "null.png", "foo.con"] {
            #expect(try ImageCache.filePath(for: path).get() == path)
        }
        #expect(try ImageCache.filePath(for: "file://localhost/tmp/a%20b.png").get() == "/tmp/a b.png")
    }

    #if !os(WASI)
    @Test func regularFileSizeLimitAndMissingClassification() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tile.png")
        let bytes = Data(repeating: 3, count: 65_537)
        try bytes.write(to: file)
        #expect(try ImageCache.readRegularFile(file.path, maxBytes: bytes.count) == bytes)
        for (path, maxBytes) in [(folder.path, 10), (file.path, bytes.count - 1), (file.path, -1)] {
            do {
                _ = try ImageCache.readRegularFile(path, maxBytes: maxBytes)
                Issue.record("Unexpectedly accepted \(path)")
            } catch {
                #expect(!error.isNotFound)
            }
        }
        try FileManager.default.removeItem(at: file)
        do {
            _ = try ImageCache.readRegularFile(file)
            Issue.record("Unexpectedly opened a missing file")
        } catch {
            #expect(error.isNotFound)
        }
    }
    #endif
}

@Suite("AVIF sequence preflight")
struct AVIFSequencePreflightTests {
    private func word(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian, Array.init)
    }

    private func zeros(_ count: Int) -> [UInt8] { Array(repeating: 0, count: count) }

    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        word(UInt32(8 + body.count)) + Array(type.utf8) + body
    }

    // Build only the ISO BMFF headers needed by AVIF preflight. Samples
    // and their timing entries carry independent counts and each is bounded.
    private func track(sampleWidth: UInt32 = 32, displayWidth: UInt32 = 32,
                       timescale: UInt32 = 1000, duration: UInt32 = 1000,
                       samples: UInt32 = 2, entries: UInt32 = 2, delta: UInt32 = 500) -> [UInt8] {
        let header = box("tkhd", zeros(76) + word(displayWidth << 16) + word(32 << 16))
        let media = box("mdhd", zeros(12) + word(timescale) + word(duration) + zeros(4))
        let sample = box("av01", zeros(24) + word((sampleWidth << 16) | 32) + zeros(50))
        let table = box("stsd", word(0) + word(1) + sample)
        let sizes = box("stsz", word(0) + word(16) + word(samples))
        let timing = box("stts", word(0) + word(1) + word(entries) + word(delta))
        let info = box("minf", box("stbl", table + sizes + timing))
        return box("trak", header + box("mdia", media + info))
    }

    private func sequence(_ tracks: [UInt8], major: String = "avis", itemWidth: UInt32? = nil,
                          duration: UInt32 = 1000, padding: [UInt8] = []) -> [UInt8] {
        var bytes = box("ftyp", Array(major.utf8) + word(0) + Array("avismsf1".utf8))
        if let itemWidth {
            let spatial = box("ispe", word(0) + word(itemWidth) + word(32))
            bytes += box("meta", word(0) + box("iprp", box("ipco", spatial)))
        }
        let header = box("mvhd", zeros(12) + word(1000) + word(duration) + zeros(80))
        return bytes + padding + box("moov", header + tracks)
    }

    @Test func compatibleBrandsTrackMaximaAndScanBoundary() throws {
        let normal = track()
        let limits = ImageLimits.new().withMaxSide(64)
        let padding = zeros(ImageHeaderValidator.maxAvisScanBytes + 64)
        let accepted = [
            sequence(normal, major: "msf1", itemWidth: 64),
            sequence(track(displayWidth: 64)),
            sequence(normal + track(sampleWidth: 64)),
            sequence(track(sampleWidth: 64)) + box("mdat", padding)
        ]
        for bytes in accepted {
            #expect(try ImageHeaderValidator.probeDimensions(bytes, limits: limits) == (64, 32))
            let probe = try probeRasterWithFormat(bytes, limits: limits)
            #expect(probe.format == .avif && probe.info.uprightSize == nil)
        }
        let oversized = track(sampleWidth: 65)
        let refused = [
            sequence([], itemWidth: 32), sequence(normal, itemWidth: 65),
            sequence(track(displayWidth: 65)), sequence(oversized), sequence(normal + oversized),
            sequence(normal, padding: box("free", padding))
        ]
        for bytes in refused {
            #expect(throws: ImageLoadError.self) { try ImageHeaderValidator.check(bytes, limits: limits) }
        }
    }

    @Test func movieTrackAndSampleTimingHaveIndependentCaps() throws {
        let frames = ImageHeaderValidator.maxAvisFrames
        let ticks = UInt32(ImageHeaderValidator.maxAvisDurationSeconds) * 1000
        try ImageHeaderValidator.check(sequence(track(samples: frames, entries: frames, delta: 1)))
        try ImageHeaderValidator.check(sequence(
            track(duration: ticks, samples: 1, entries: 1, delta: ticks), duration: ticks
        ))
        let refused = [
            sequence(track(samples: frames + 1)), sequence(track(entries: frames + 1, delta: 1)),
            sequence(track(samples: 0, entries: 0)), sequence(track(timescale: 0)),
            sequence(track(duration: ticks + 1)), sequence(track(), duration: ticks + 1),
            sequence(track(samples: 1, entries: 1, delta: ticks + 1))
        ]
        for bytes in refused {
            #expect(throws: ImageLoadError.self) { try ImageHeaderValidator.check(bytes) }
        }
    }
}
