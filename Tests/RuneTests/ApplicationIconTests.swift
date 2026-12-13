import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Icon containers and application icons")
struct ApplicationIconTests {
    private func be(_ n: Int) -> Data {
        withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) }
    }

    private func chunk(_ tag: String, _ data: Data) -> Data {
        Data(tag.utf8) + be(data.count + 8) + data
    }

    private func png(_ width: Int, _ height: Int, color: [UInt8]) throws -> Data {
        let bytes = Array(repeating: color, count: width * height).flatMap { $0 }
        return try PortablePNG.encode(width: width, height: height, rgba: bytes)
    }

    @Test func icnsChoosesLargestValidRepresentationWithinSourceLimits() throws {
        let red = try png(8, 8, color: [255, 0, 0, 255])
        let blue = try png(16, 16, color: [0, 0, 255, 255])
        let file = chunk("icns", chunk("icp4", red) + chunk("TOC ", Data()) + chunk("icp5", blue))
        let cache = ImageCache()
        let full = cache.load(file)
        #expect(try full.wait().get().0 == 16)
        #expect(full.pixels.rgbaBytes().first == 0)
        let limited = cache.loadWithLimits(file, limits: .new().withMaxSide(8))
        #expect(try limited.wait().get().0 == 8)
        #expect(limited.pixels.rgbaBytes().first == 255)
        let scaled = cache.loadScaledWithLimits(file, sizePt: 4, scale: 1,
            limits: .new().withMaxSide(8).withMaxSourceSide(16))
        #expect(try scaled.wait().get().0 == 4)
        #expect(scaled.pixels.rgbaBytes().first == 0)
        let slice = (Data([0, 1]) + file).dropFirst(2)
        #expect(try IconContainer.image(slice, limits: .new()) == blue)
    }

    @Test func malformedTailAndUnfittablePngRejectTheWholeICNSContainer() throws {
        let red = chunk("icp4", try png(2, 2, color: [255, 0, 0, 255]))
        let file = chunk("icns", red)
        for invalid in [Data(file.prefix(6)), Data(file.dropLast()), file + Data([0]),
                        chunk("icns", red + Data([0])), chunk("icns", red + Data(repeating: 0, count: 8)),
                        chunk("icns", red + Data(repeating: 255, count: 8))] {
            #expect(throws: ImageLoadError.self) { try IconContainer.image(invalid, limits: .new()) }
        }
        #expect(throws: ImageLoadError.self) { try IconContainer.image(file, limits: .new().withMaxSide(1)) }
    }

    @Test func pngHelperDeliversStraightSRGBAndRefusesOtherFormats() throws {
        let input = try png(2, 1, color: [255, 60, 80, 255])
        let decoded = try pngRGBA8(input)
        #expect(decoded.width == 2 && decoded.height == 1)
        #expect(decoded.rgba == [255, 60, 80, 255, 255, 60, 80, 255])
        #expect(pngRGBABytes(Data()) == nil)
        #expect(pngRGBABytes(chunk("icns", chunk("icp4", input))) == nil)
    }

    @Test func appIconsRejectZeroAndOversizedDimensionsBeforeIO() {
        let file = URL(fileURLWithPath: "/unused")
        for px in [UInt32(0), 1_025, .max] {
            #expect(throws: ImageLoadError("app icon size must be 1..=1024 pixels")) {
                try ImageCache.appIconRGBA(file, px: px)
            }
        }
    }

    @Test func boundedFontFileRejectsRemoteURLsAndReadsLocalFiles() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("font \(UUID()).data")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try ImageCache.fontFile(file.absoluteString) == bytes)
        #expect(throws: ImageLoadError.self) { try ImageCache.fontFile("https://example.invalid/fonts/a") }
        #expect(throws: ImageLoadError.self) { try ImageCache.fontFile(file.deletingLastPathComponent().path) }
    }

    #if os(Linux)
    @Test func linuxDesktopEntryResolvesItsIconAtLogicalScaleAndSharesHandles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = directory.appendingPathComponent("demo.desktop")
        let icon = directory.appendingPathComponent("square.svg")
        try Data(#"<svg width="4" height="4"><rect width="4" height="4" fill="red"/></svg>"#.utf8).write(to: icon)
        try Data("[Desktop Entry]\nName=app\nIcon=\(icon.path)\n[Action]\nIcon=ignore\n".utf8).write(to: entry)
        let cache = ImageCache()
        let small = cache.appIcon(entry, sizePt: 16)
        #expect(small === cache.appIconScaled(entry, sizePt: 16, scale: 2))
        #expect(small.id != cache.appIconScaled(entry, sizePt: 32, scale: 1).id)
        #expect(try small.wait().get().0 == 32)
        #expect(small.intrinsicSize?.width == 4)
        #expect(small.pixels.sourceURLString == nil)
        let large = try ImageCache.appIconRGBA(entry, px: 80)
        #expect(large.width == 80 && large.height == 80)
        #expect(large.rgba.prefix(4).elementsEqual([255, 0, 0, 255]))
        let direct = try ImageCache.appIconRGBA(icon, px: 48)
        #expect(direct.width == 48)
        try Data("[Desktop Entry]\nName=no-icon\n".utf8).write(to: entry)
        let missing = cache.appIcon(entry, sizePt: 17)
        _ = missing.wait()
        #expect(missing.isNotFound)
    }

    @Test func linuxDesktopEntrySelectsThemeBeforePixmaps() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let theme = root.appendingPathComponent("icons/hicolor/32x32@2/apps")
        let pixmaps = root.appendingPathComponent("pixmaps")
        for dir in [theme, pixmaps] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: dir.appendingPathComponent("demo.png"))
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = root.appendingPathComponent("demo.desktop")
        try Data("[Desktop Entry]\nIcon=demo\n".utf8).write(to: entry)
        let selected = FreedesktopIconTheme.iconFileScaled(
            entry, nominalPx: 32, scale: 2, theme: "hicolor", dataDirs: [root], home: nil
        )
        #expect(selected == theme.appendingPathComponent("demo.png"))
    }
    #endif

    #if os(Windows) || os(macOS)
    @Test func nativeExecutableIconDecodesOnAWorker() throws {
        #if os(macOS)
        let path = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        #else
        let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        let path = URL(fileURLWithPath: root).appendingPathComponent("explorer.exe")
        #endif
        let cache = ImageCache()
        let icon = cache.appIcon(path, sizePt: 16)
        #expect(icon === cache.appIcon(path, sizePt: 16))
        let (w, h) = try icon.wait(timeout: 15).get()
        #expect(w > 0 && h > 0)
        #expect(icon.pixels.rgbaBytes().contains(where: { $0 != 0 }))
    }
    #endif
}
