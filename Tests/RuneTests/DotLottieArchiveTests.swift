import Foundation
import Testing
import RuneMotion
@testable import Rune

private struct ZIPFile {
    let name: String
    let data: [UInt8]
    var compressed: [UInt8]?
    var attributes: UInt32 = 0
    var declaredSize: Int?
    var offset: Int?

    init(_ name: String, _ data: [UInt8], compressed: [UInt8]? = nil) {
        self.name = name
        self.data = data
        self.compressed = compressed
    }
    init(_ name: String, _ text: String) { self.init(name, Array(text.utf8)) }
}

private func archiveBytes(_ files: [ZIPFile]) -> [UInt8] {
    func u16(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8)] }
    func u32(_ n: UInt32) -> [UInt8] { u16(Int(n & 65_535)) + u16(Int(n >> 16)) }
    var local: [UInt8] = [], central: [UInt8] = []
    for file in files {
        let encoded = file.compressed ?? file.data
        let name = Array(file.name.utf8), pos = file.offset ?? local.count
        var both = u16(20) + u16(0) + u16(file.compressed == nil ? 0 : 8) + u32(0)
        both += u32(Deflate.crc32(file.data[...]))
        both += u32(UInt32(encoded.count))
        both += u32(UInt32(file.declaredSize ?? file.data.count))
        both += u16(name.count) + u16(0)
        local += u32(0x0403_4b50) + both + name + encoded
        central += u32(0x0201_4b50) + u16(0x0314) + both
        central += u16(0) + u16(0) + u16(0)
        central += u32(file.attributes) + u32(UInt32(pos)) + name
    }
    var end = u32(0x0605_4b50) + u32(0) + u16(files.count) + u16(files.count)
    end += u32(UInt32(central.count)) + u32(UInt32(local.count)) + u16(0)
    return local + central + end
}

@Suite("dotLottie archive reader")
struct DotLottieArchiveTests {
    private let manifest = ZIPFile("manifest.json", #"{"version":"1","animations":[{"id":"box","speed":2,"loop":true}]}"#)
    private let moving = ZIPFile("animations/box.json", LottieFixtures.movingBox)

    private func invalidArchive(_ bytes: [UInt8]) -> Bool {
        do { _ = try DotLottieArchive.open(bytes) }
        catch LottieError.invalidArchive { return true }
        catch { return false }
        return false
    }

    @Test func v1MatchesJsonAndBom() throws {
        let bytes = archiveBytes([manifest, moving])
        #expect(isDotLottieBytes(bytes))
        let archive = try DotLottieArchive.open(bytes)
        #expect(archive.version == .v1 && archive.animationIds == ["box"])
        #expect(archive.manifest.animation("box")?.speed == 2)
        #expect(archive.manifest.animation("box")?.loopAnimation == true)
        let plain = try LottieAnimation.fromBytes([0xef, 0xbb, 0xbf] + moving.data)
        let loaded = try LottieAnimation.fromBytes(bytes)
        #expect(loaded.name == plain.name && loaded.size == plain.size && loaded.frameRate == plain.frameRate)
        for time in [0.0, 0.1, 0.5, 1.0] { #expect(plain.sampleShape(time) == loaded.sampleShape(time)) }
        #expect(throws: LottieError.animationNotFound("missing")) { try archive.loadAnimation("missing") }
        #expect(throws: LottieError.self) { try archive.loadAnimation("../secret") }
        #expect(throws: LottieError.self) { try LottieAnimation.fromBytes(moving.data, animationId: "box") }
    }

    @Test func v2SelectionAndThemes() throws {
        let v2 = ZIPFile("manifest.json", #"""
        {"version":"2.0","animations":[{"id":"first","themes":["dark"]},{"id":"second","direction":-1}],
         "initial":{"animation":"second","stateMachine":"idle"},"themes":[{"id":"light"},"dark"],
         "stateMachines":[{"id":"idle"}]}
        """#)
        let files = [v2, ZIPFile("a/first.json", moving.data), ZIPFile("a/second.json", LottieFixtures.hold)]
        let bytes = archiveBytes(files)
        let archive = try DotLottieArchive.open(bytes)
        #expect(archive.version == .v2)
        #expect(archive.animationIds == ["first", "second"] && archive.defaultAnimationId == "second")
        #expect(archive.manifest.themes == ["light", "dark"] && archive.manifest.stateMachines == ["idle"])
        #expect(archive.manifest.initialStateMachine == "idle")
        #expect(archive.manifest.animation("second")?.direction == -1)
        let automatic = try archive.loadDefault()
        let selected = try LottieAnimation.fromDotLottie(bytes, id: "first")
        #expect(automatic.durationSecs == 2 && selected.name == "Moving Box")
        #expect(archive.totalDecompressedBytes == files.reduce(0) { $0 + $1.data.count })
        let duplicate = ZIPFile("manifest.json", #"{"animations":[{"id":"a"},{"id":" a "}]}"#)
        #expect(throws: LottieError.self) { try DotLottieArchive.open(archiveBytes([duplicate])) }
    }
}

extension DotLottieArchiveTests {
    @Test func packedExternalAndEmbeddedImages() throws {
        let doc = #"""
        {"w":10,"h":10,"fr":1,"ip":0,"op":1,"assets":[
          {"id":"inline","p":"  DATA:IMAGE/PNG;BASE64,AQIDBA== "},
          {"id":"packed","u":"./images/","p":"badge.png"},
          {"id":"external","u":"remote","p":"avatar.png"},
          {"id":"utf8","p":"ééé"}],"layers":[{"ty":2}]}
        """#
        let zip = archiveBytes([manifest, ZIPFile("a/box.json", doc), ZIPFile("i/badge.png", [5, 6, 7])])
        let archive = try DotLottieArchive.open(zip)
        #expect(archive.imagePaths == ["i/badge.png"])
        #expect(try archive.imageBytes("images/badge.png") == [5, 6, 7])
        #expect(throws: LottieError.self) { try archive.imageBytes("../secret") }
        var calls: [String] = []
        let loaded = try archive.loadAnimation("box") { asset in
            if let name = asset.relativePath { calls.append(name) }
            return [8, 9]
        }
        #expect(loaded.imageAsset("inline")?.relativePath == nil)
        #expect(loaded.imageAsset("inline")?.mime == "image/png")
        #expect(loaded.imageAsset("inline")?.bytes == [1, 2, 3, 4])
        #expect(loaded.imageAsset("packed")?.bytes == [5, 6, 7])
        #expect(loaded.imageAsset("external")?.bytes == [8, 9])
        #expect(calls == ["remote/avatar.png", "ééé"])
        #expect(loaded.drawableImageAssetIds.isEmpty && loaded.warnings.first?.kind == .imageLayerSkipped)
        #expect(try LottieImageAsset.decodeDataURI("data:text/plain;base64,AQ==", maxBytes: 1) == nil)
        #expect(try LottieImageAsset.decodeDataURI("data:image/png;base64,AQ==AA==", maxBytes: 16) == nil)
        var limits = DotLottieLimits()
        limits.maxImageBytes = 3
        #expect(throws: LottieError.imageAssetLimitExceeded(max: 3)) {
            try LottieAnimation.fromBytes(zip, limits: limits)
        }
        limits.maxImageBytes = 200
        limits.maxTotalDecompressedBytes = 250
        #expect(throws: LottieError.imageAssetLimitExceeded(max: 250)) {
            try LottieAnimation.fromBytes(Array(doc.utf8), limits: limits) { _ in [UInt8](repeating: 0, count: 100) }
        }
    }

    @Test func rejectsTraversalSymlinksAndMismatchedHeaders() {
        for path in ["/etc/passwd", "../outside", "a/b/../x", "a/./x", "d//f", "a\\..\\x",
                     "C:/x", "file:///tmp/x", "nul\u{0}byte", "x\u{7f}", String(repeating: "a", count: 513)] {
            let bytes = archiveBytes([manifest, ZIPFile(path, "a")])
            do {
                _ = try DotLottieArchive.open(bytes)
                Issue.record("Accepted unsafe \(path.debugDescription)")
            } catch LottieError.archivePathTraversal {
            } catch { Issue.record("Unexpected error \(error)") }
        }
        var symlink = ZIPFile("i/link", "outside")
        symlink.attributes = 0o120777 << 16
        #expect(throws: LottieError.self) { try DotLottieArchive.open(archiveBytes([manifest, symlink])) }
        let valid = archiveBytes([manifest, moving])
        for i in [0, 6, 8, 14, 18, 22, 26, 30, 30 + manifest.name.utf8.count, valid.count - 6] {
            var bad = valid
            bad[i] ^= 1
            #expect(invalidArchive(bad))
        }
        #expect(invalidArchive(archiveBytes([manifest, moving, moving])))
        #expect(invalidArchive(Array(valid.dropLast(1))))
        #expect(invalidArchive([]))
    }

    @Test func overlappingFilesEvenWithIndependentValidHeaders() {
        // Put the inner local header inside the outer stored file. Both central
        // entries agree with their local headers, but their data ranges overlap.
        var inner = ZIPFile("i/inner", "123")
        let innerLength = 30 + inner.name.utf8.count + inner.data.count
        let nested = Array(archiveBytes([inner]).prefix(innerLength))
        let outer = ZIPFile("i/outer", nested)
        inner.offset = 30 + outer.name.utf8.count
        #expect(invalidArchive(archiveBytes([outer, inner, manifest])))
    }

    @Test func declaredAndActualInflationLimits() throws {
        let zip = archiveBytes([manifest, moving])
        var limits = DotLottieLimits()
        limits.maxEntries = 1
        #expect(throws: LottieError.archiveEntryLimitExceeded(count: 2, max: 1)) {
            try DotLottieArchive.open(zip, limits: limits)
        }
        limits = .init()
        limits.maxArchiveBytes = zip.count - 1
        #expect(throws: LottieError.archiveSizeLimitExceeded(bytes: zip.count, max: zip.count - 1)) {
            try DotLottieArchive.open(zip, limits: limits)
        }
        limits = .init()
        limits.maxTotalDecompressedBytes = moving.data.count
        #expect(throws: LottieError.archiveSizeLimitExceeded(bytes: moving.data.count + manifest.data.count,
                                                           max: moving.data.count)) {
            try DotLottieArchive.open(zip, limits: limits)
        }
        let zeros = [UInt8](repeating: 0, count: 32_768)
        var entry = ZIPFile("i/bomb", zeros, compressed: Self.zerosDeflated)
        for declared in [0, zeros.count] {
            entry.declaredSize = declared
            do {
                _ = try DotLottieArchive.open(archiveBytes([manifest, entry]))
                Issue.record("Compression ratio was ignored")
            } catch LottieError.archiveCompressionRatioExceeded(let compressed, let decompressed, let ratio) {
                #expect(compressed == Self.zerosDeflated.count && decompressed > compressed * ratio)
            }
        }
        entry.declaredSize = zeros.count
        limits = .init()
        limits.maxCompressionRatio = 0
        let inflated = try DotLottieArchive.open(archiveBytes([manifest, entry]), limits: limits)
        #expect(try inflated.imageBytes("i/bomb") == zeros)
    }

    @Test func storedFixedAndDynamicStreamsWithOffsetAndCrc() throws {
        #expect(Deflate.crc32(Array("123456789".utf8)[...]) == 0xcbf4_3926)
        var out: [UInt8] = []
        let stored: [UInt8] = [12, 13, 1, 3, 0, 0xfc, 0xff, 97, 98, 99, 0]
        let end = try Deflate.inflateRawStream(stored, start: 2, out: &out, maxBytes: 3)
        #expect(end == 10 && out == Array("abc".utf8))
        out.removeAll()
        #expect(throws: DeflateError.limitExceeded(needed: 3)) {
            try Deflate.inflateRawStream(stored, start: 2, out: &out, maxBytes: 2)
        }
        let fixed = ZIPFile("animations/box.json", Self.fixedJSON, compressed: Self.fixedBytes)
        let anim = try LottieAnimation.fromDotLottie(archiveBytes([manifest, fixed]))
        #expect(anim.size == Vec2(12, 34))
        var dynamic: [UInt8] = []
        _ = try Deflate.inflateRawStream(Self.zerosDeflated, out: &dynamic, maxBytes: 32_768)
        #expect(dynamic == [UInt8](repeating: 0, count: 32_768))
        for bytes: [UInt8] in [[], [7], [1, 0, 0, 0, 0], [3], [0xfd, 0xff]] {
            #expect(throws: DeflateError.malformed) {
                try Deflate.inflateRawStream(bytes, out: &out, maxBytes: 1024)
            }
        }
    }

    @Test func emptyBlocksAndGzipMemberFloods() throws {
        let emptyStored: [UInt8] = [0, 0, 0, 255, 255]
        let emptyFinal: [UInt8] = [1, 0, 0, 255, 255]
        var out: [UInt8] = []
        _ = try Deflate.inflateRawStream([3, 0], out: &out, maxBytes: 0)
        #expect(out.isEmpty)
        let storedFlood = Array(Array(repeating: emptyStored, count: 64).joined()) + emptyFinal
        let fixedFlood = Array(Array(repeating: [UInt8(2), 8, 32, 128, 0], count: 16).joined()) + [3, 0]
        for bytes in [storedFlood, fixedFlood] {
            #expect(throws: DeflateError.malformed) {
                try Deflate.inflateRawStream(bytes, out: &out, maxBytes: 1_024)
            }
            #expect(invalidArchive(archiveBytes([manifest, moving, ZIPFile("i/flood", [], compressed: bytes)])))
        }
        let emptyMember: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let valid = Array(Array(repeating: emptyMember, count: 64).joined())
        #expect(try ImageGzip.decompress(valid, maxBytes: 10).isEmpty)
        #expect(throws: (any Error).self) { try ImageGzip.decompress(valid + emptyMember, maxBytes: 10) }
    }

    // Independent RFC 1951 fixtures produced by zlib with windowBits = -15.
    private static let fixedJSON = Array(#"{"w":12,"h":34,"fr":30,"ip":0,"op":30}"#.utf8)
    private static let zerosDeflated: [UInt8] = [
        237, 193, 1, 1, 0, 0, 0, 128, 144, 254, 175, 238, 8, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 24,
    ]
    private static let fixedBytes: [UInt8] = [
        171, 86, 42, 87, 178, 50, 52, 210, 81, 202, 80, 178, 50, 54, 209, 81, 74, 43, 2, 210, 6, 58,
        74, 153, 5, 74, 86, 64, 42, 191, 0, 196, 173, 5, 0,
    ]
}
