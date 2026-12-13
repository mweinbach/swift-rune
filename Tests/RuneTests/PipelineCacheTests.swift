#if os(Linux) || os(Android) || canImport(Darwin)
import Foundation
import RuneRef
import Testing
@testable import Rune

private typealias Cache = PipelineCache

@Suite("Native pipeline cache compatibility")
struct PipelineCacheTests {
    private let sample = Cache.KeyInput(
        vendor: 0x10de, device: 0x2684, name: "NVIDIA GeForce RTX 4090",
        driver: "NVIDIA", driverInfo: "570.124.04", apiVersion: (1 << 22) | (3 << 12),
        driverVersion: 0x8e87_c040,
        pipelineCacheUUID: SIMD16(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16),
        ptrWidth: 8, shaderFingerprint: "deadbeef01234567")

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    @Test func keyAndEnvelopeMatchRuneRenderBinaryFixture() throws {
        let key = Cache.computeKey(sample)
        #expect(Cache.filename(key) == "vk-f4ac27cefdf7a5c8.bin")
        let payload = Array("WGPUPLCH\u{1}\0\0\0sample-vulkan-pipeline-cache-bytes".utf8)
        let bytes = try #require(Cache.encode(key: key, payload: payload))
        // Produced by rune_render::pipelines::vulkan_cache::storage::encode_cache.
        let expected = "52554e4556504331f4ac27cefdf7a5c8825c16b6ff65657031fa3c95761b34b4"
            + "cb9d3892cc4172512e0000000000000042437ce3aec2615f4313d820817e7bd7"
            + "9223dde2a9741af56e03a8d430c3f92257475055504c43480100000073616d70"
            + "6c652d76756c6b616e2d706970656c696e652d63616368652d6279746573"
        #expect(bytes.map { String(format: "%02x", $0) }.joined() == expected)
        let decoded = try Cache.decode(bytes, expectedKey: key)
        #expect(decoded.bytes == payload)
        #expect(decoded.hash == Blake3.hash(payload))
    }

    @Test func identityIsLengthDelimitedAndEveryComponentParticipates() {
        func key(_ mutate: (inout Cache.KeyInput) -> Void) -> [UInt8] {
            var copy = sample
            mutate(&copy)
            return Cache.computeKey(copy)
        }
        let base = Cache.computeKey(sample)
        #expect(key { _ in } == base)
        #expect(key { $0.vendor = 0x1002 } != base)
        #expect(key { $0.device = 0x744c } != base)
        #expect(key { $0.name = "llvmpipe" } != base)
        #expect(key { $0.apiVersion += 1 } != base)
        #expect(key { $0.driverVersion += 1 } != base)
        #expect(key { $0.driver += "2" } != base)
        #expect(key { $0.driverInfo += "x" } != base)
        #expect(key { $0.pipelineCacheUUID[9] += 1 } != base)
        #expect(key { $0.ptrWidth = 4 } != base)
        #expect(key { $0.shaderFingerprint = "later" } != base)
        #expect(key { $0.driver = "ab"; $0.driverInfo = "c" }
                != key { $0.driver = "a"; $0.driverInfo = "bc" })
        #expect(Cache.appIdentity(executable: "") == nil)
        #expect(key { $0.appID = Cache.appIdentity(executable: "/a") }
                != key { $0.appID = Cache.appIdentity(executable: "/b") })
        #expect(key { $0.appID = nil } == base)
        #expect(key { $0.appID = "" } != base)
    }

    @Test func malformedLengthsChecksumAndWrongIdentityNeverReachTheDriver() throws {
        let key = Cache.computeKey(sample)
        let encoded = try #require(Cache.encode(key: key, payload: [1, 2, 3]))
        #expect(Cache.encode(key: key, payload: []) == nil)
        #expect(Cache.encode(key: key, payload: Array(repeating: 9, count: Cache.maxBytes + 1)) == nil)
        func rejects(_ reason: Cache.RejectReason, _ mutate: (inout [UInt8]) -> Void) {
            var copy = encoded
            mutate(&copy)
            do {
                _ = try Cache.decode(copy, expectedKey: key)
                Issue.record("Accepted corrupt cache for \(reason)")
            } catch {
                #expect(error == reason)
            }
        }
        rejects(.tooSmall) { $0.removeLast(4) }
        rejects(.badMagic) { $0[7] = 0 }
        rejects(.keyMismatch) { $0[24] ^= 1 }
        rejects(.emptyPayload) { $0[40] = 0 }
        rejects(.tooLarge) { $0[47] = 1 }
        rejects(.lengthMismatch) { $0.append(4) }
        rejects(.lengthMismatch) { $0.removeLast() }
        rejects(.checksumMismatch) { $0[49] ^= 1 }
        rejects(.checksumMismatch) { $0[82] ^= 1 }
    }

    @Test func linuxAndAndroidDirectoryPolicyAndNvidiaOverrides() {
        for bad in ["", "tmp", "../tmp", "/tmp\0other"] { #expect(Cache.validatedDirectory(bad) == nil) }
        #expect(Cache.linuxCacheDirectory(xdgCacheHome: "/xdg", home: "/user")?.path == "/xdg/rune/pipeline-cache")
        #expect(Cache.linuxCacheDirectory(xdgCacheHome: "rel", home: "/user")?.path == "/user/.cache/rune/pipeline-cache")
        #expect(Cache.linuxCacheDirectory(xdgCacheHome: nil, home: "missing") == nil)
        #expect(Cache.androidDirectory == "rune-pipeline-cache")
        func open(_ override: String?, api: Bool, linux: Bool = true, vendor: UInt32 = 0x10de,
                  driver: String = "NVIDIA", info: String = "555", nvidia: String? = nil) -> Bool {
            Cache.shouldOpen(override: override, apiEnabled: api, linuxDesktop: linux,
                             vendor: vendor, driver: driver, info: info, nvidiaGLCache: nvidia)
        }
        for value in ["0", " off ", "NO", "fAlSe"] { #expect(!open(value, api: true, linux: false)) }
        for value in ["1", "On", "YeS", " TRUE "] { #expect(open(value, api: false)) }
        #expect(!open("?", api: true))
        #expect(!open(nil, api: true))
        #expect(open(nil, api: true, nvidia: " false "))
        #expect(open(nil, api: true, nvidia: "0"))
        #expect(!open(nil, api: true, nvidia: "off"))
        #expect(open(nil, api: true, driver: "NVK"))
        #expect(open(nil, api: true, info: "MeSa 26"))
        #expect(open(nil, api: true, vendor: 0x1002))
        #expect(!open(nil, api: false, vendor: 0x1002))
        #expect(open(nil, api: true, linux: false))
    }

    @Test func atomicReplacementRejectsSymlinksAndOversizedWritesRemoveTheStaleEntry() throws {
        try withDirectory { root in
            let key = Cache.computeKey(sample)
            let file = try Cache.write(directory: root, key: key, payload: [1], policy: .private)
            #expect(Cache.read(file, expectedKey: key)?.bytes == [1])
            try Cache.write(directory: root, key: key, payload: [2], policy: .private)
            #expect(Cache.read(file, expectedKey: key)?.bytes == [2])
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [file.lastPathComponent])
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            #expect(Cache.read(link, expectedKey: key) == nil)
            #expect(Cache.read(root, expectedKey: key) == nil)
            #expect(Cache.read(file, expectedKey: Array(repeating: 0, count: 32)) == nil)
            try Data([0]).write(to: file)
            #expect(Cache.read(file, expectedKey: key) == nil)
            let coordinator = Cache.SaveCoordinator(initialHash: Blake3.hash([2]))
            let oversized = Array(repeating: UInt8(7), count: Cache.maxBytes + 1)
            #expect(Cache.sync(directory: root, key: key, bytes: oversized, policy: .private,
                               coordinator: coordinator) == .cleared)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(coordinator.shouldWrite(Blake3.hash([2])))
            #expect(coordinator.reopenGeneration == 1)
        }
    }

    @Test func privatePruningAndSharedBoundsRespectSiblingWriters() throws {
        try withDirectory { root in
            let key = Cache.computeKey(sample)
            let pid = ProcessInfo.processInfo.processIdentifier
            func create(_ name: String, age: TimeInterval = 0) throws -> URL {
                let url = root.appendingPathComponent(name)
                try Data([1]).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)],
                                                      ofItemAtPath: url.path)
                return url
            }
            let own = try create("vk-a-\(pid)-1.tmp", age: 901)
            let recent = try create("vk-a-\(pid + 1)-2.tmp")
            let old = try create("vk-a-\(pid + 1)-3.tmp", age: 500)
            let other = try create("other.tmp")
            for id in 1...12 { _ = try create("vk-\(id).bin", age: TimeInterval(id * 10)) }
            let file = try Cache.write(directory: root, key: key, payload: [1],
                                       policy: .shared(maxBins: Cache.linuxMaxFiles))
            func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
            #expect(exists(file) && exists(own) && exists(recent) && !exists(old) && exists(other))
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(names.filter { $0.hasSuffix(".bin") }.count == 8)
            #expect(names.contains("vk-7.bin") && !names.contains("vk-8.bin"))
            try Cache.write(directory: root, key: key, payload: [2], policy: .private)
            #expect(exists(file) && exists(own) && !exists(recent) && exists(other))
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 3)
            let now = Date()
            #expect(!Cache.expiredOrphan(modified: now.addingTimeInterval(5), now: now))
            #expect(Cache.expiredOrphan(modified: now.addingTimeInterval(-300), now: now))
        }
    }
}
#endif
