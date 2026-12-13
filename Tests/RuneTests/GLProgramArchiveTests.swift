#if canImport(CRuneGL) && (os(Linux) || os(Android) || os(Windows))
import CRuneGL
import Foundation
import Testing
@testable import Rune

@Suite("Native GL program cache")
struct GLProgramArchiveTests {
    @Test func exactSourcesAndPreamblesHaveDistinctKeys() {
        func key(_ vertex: String, _ fragment: String, defines: String = "", mode: Int32 = 0,
                 es: Bool = true) -> [UInt8]? {
            vertex.withCString { vs in
                fragment.withCString { fs in
                    defines.withCString { options in
                        "#version 300 es\n".withCString { prefix in
                            GLProgramCache.programKey(RuneGLProgramKey(
                                vendor: nil, renderer: nil, version: nil, es: es ? 1 : 0, variant: mode,
                                vertex_prefix: prefix, vertex_defines: options, vertex: vs,
                                fragment_prefix: prefix, fragment: fs))
                        }
                    }
                }
            }
        }
        let normal = key("ab", "c")
        #expect(normal?.count == 32)
        #expect(normal == key("ab", "c"))
        #expect(normal != key("a", "bc"))
        #expect(normal != key("ab", "c", mode: 1))
        #expect(normal != key("ab", "c", es: false))
        #expect(normal != key("ab", "c", defines: "#define RUNE_OUTLINE_VERTEX 1\n"))
    }

    @Test func boundedArchiveRoundTripsAndRejectsBadItems() throws {
        let archive = GLProgramArchive()
        let first = Array(repeating: UInt8(3), count: 32)
        let second = Array(repeating: UInt8(4), count: 32)
        #expect(!archive.insert(.init(format: 1, bytes: []), key: first))
        #expect(!archive.insert(.init(format: 1, bytes: [1]), key: []))
        #expect(archive.insert(.init(format: 9, bytes: [1, 2, 3]), key: first))
        #expect(!archive.insert(.init(format: 9, bytes: [1, 2, 3]), key: first))
        #expect(archive.insert(.init(format: 7, bytes: [4, 5]), key: second))
        let bytes = archive.encode()
        #expect(bytes.count == archive.byteCount)
        let loaded = try #require(GLProgramArchive.decode(bytes))
        #expect(loaded[first] == .init(format: 9, bytes: [1, 2, 3]))
        #expect(loaded[second] == .init(format: 7, bytes: [4, 5]))
        #expect(loaded.encode() == bytes)
        #expect(GLProgramArchive.decode(Array(bytes.dropLast())) == nil)
        #expect(GLProgramArchive.decode(bytes + [0]) == nil)
        var invalid = bytes
        invalid[8] = 1
        #expect(GLProgramArchive.decode(invalid) == nil)
        invalid = bytes
        invalid[12 + 36] = 255
        #expect(GLProgramArchive.decode(invalid) == nil)
        invalid = bytes
        invalid.replaceSubrange(55..<87, with: first)
        #expect(GLProgramArchive.decode(invalid) == nil)
        for i in UInt16(0)...256 {
            var key = Array(repeating: UInt8(0), count: 32)
            key[0] = UInt8(truncatingIfNeeded: i)
            key[1] = UInt8(i >> 8)
            archive.insert(.init(format: UInt32(i), bytes: [8]), key: key)
        }
        #expect(archive.count == 256)
        let size = archive.retainedBytes
        var reserved = [UInt8](repeating: 11, count: 32)
        reserved.reserveCapacity(1024)
        let payload = [UInt8](repeating: 6, count: 4096)
        let extra = GLProgramArchive()
        #expect(extra.insert(.init(format: 5, bytes: payload), key: reserved))
        let charged = extra.retainedBytes
        #expect(charged >= reserved.capacity + payload.capacity)
        #expect(extra.remove(Array(repeating: 11, count: 32)))
        #expect(charged - extra.retainedBytes == reserved.capacity + payload.capacity)
        #expect(archive.retainedBytes == size)
        #expect(archive[first] == nil && archive[second] == nil)
        #expect(GLProgramArchive.decode(archive.encode())?.count == 256)
    }

    @Test func concurrentMissesSaveTogetherAndDriverRejectionDropsOnlyTheAffectedEntry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Array(repeating: UInt8(3), count: 32)
        let a = Array(repeating: UInt8(4), count: 32)
        let b = Array(repeating: UInt8(5), count: 32)
        let first = GLProgramArchive.Binary(format: 7, bytes: [1])
        let second = GLProgramArchive.Binary(format: 8, bytes: [2])
        let device = GLDeviceProgramCache(directory: root, key: key, policy: .private)
        let open = WGPU_CPU_PIPELINE_CACHE_BYTES + WGPU_CPU_PIPELINE_CACHE_COORD_BYTES
        #expect(device.wgpuCpuLeasedBytes == open)
        #expect(device.begin(a) == nil)
        #expect(device.begin(b) == nil)
        device.finish(a, binary: first, invalid: false)
        device.requestRelease()
        #expect(device.isOpen)
        device.finish(b, binary: second, invalid: false)
        device.requestRelease()
        #expect(device.coordinator.waitForDrain(until: Date(timeIntervalSinceNow: 10)))
        device.requestRelease()
        #expect(!device.isOpen)
        #expect(device.wgpuCpuLeasedBytes == WGPU_CPU_PIPELINE_CACHE_COORD_BYTES)
        #expect(device.begin(b) == second)
        #expect(device.wgpuCpuLeasedBytes > open)
        device.finish(b, binary: nil, invalid: false)
        #expect(device.begin(a) == first)
        device.finish(a, binary: nil, invalid: true)
        #expect(device.coordinator.waitForDrain(until: Date(timeIntervalSinceNow: 10)))
        device.requestRelease()
        device.coordinator.shutdownAndJoin()
        let reopened = GLDeviceProgramCache(directory: root, key: key, policy: .private)
        #expect(reopened.begin(a) == nil)
        reopened.finish(a, binary: nil, invalid: false)
        #expect(reopened.begin(b) == second)
        reopened.finish(b, binary: nil, invalid: false)
        reopened.coordinator.shutdownAndJoin()
    }
}

#if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
private final class GLCompileCounter: @unchecked Sendable {
    static let shared = GLCompileCounter()
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func record() { lock.withLock { count += 1 } }
    private var reject = false
    private var attempts = 0
    var loads: Int { lock.withLock { attempts } }
    func rejectLoads(_ enabled: Bool) { lock.withLock { reject = enabled } }
    func attemptLoad() -> Bool {
        lock.withLock {
            attempts += 1
            return !reject
        }
    }
}

private typealias GLCompileShader = @convention(c) (UInt32) -> Void

private func recordingCompile(_ shader: UInt32) {
    GLCompileCounter.shared.record()
    let original = OffscreenGLContext.resolve("glCompileShader")!
    unsafeBitCast(original, to: GLCompileShader.self)(shader)
}

private typealias GLProgramBinary = @convention(c) (UInt32, UInt32, UnsafeRawPointer?, Int32) -> Void

private func recordingBinary(_ program: UInt32, _ format: UInt32, _ bytes: UnsafeRawPointer?, _ length: Int32) {
    // Returning without linking models a driver that rejects an obsolete
    // program binary. No malformed data reaches a real graphics driver.
    guard GLCompileCounter.shared.attemptLoad() else { return }
    let original = OffscreenGLContext.resolve("glProgramBinary")!
    unsafeBitCast(original, to: GLProgramBinary.self)(program, format, bytes, length)
}

private func recordingResolver(_ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    if let name, String(cString: name) == "glProgramBinary" {
        return unsafeBitCast(recordingBinary as GLProgramBinary, to: UnsafeMutableRawPointer.self)
    }

    if let name, String(cString: name) == "glCompileShader" {
        return unsafeBitCast(recordingCompile as GLCompileShader, to: UnsafeMutableRawPointer.self)
    }
    return OffscreenGLContext.resolve(name)
}

@Suite("GL driver program binary reload", .serialized)
struct GLProgramBinaryIntegrationTests {
    private func draw() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let renderer = try PortableGLRenderer(resolve: recordingResolver, isGLES: OffscreenGLContext.isGLES)
        defer { renderer.close() }
        try renderer.prepareFrameProgram()
    }

    // Run with isolated XDG_CACHE_HOME or LOCALAPPDATA and a GLES 3 or GL 4.1 driver
    // exposing at least one binary format.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_GL_PROGRAM_CACHE"] == "1"))
    func secondContextLinksFromDiskWithoutCompilingShaders() throws {
        try draw()
        #expect(GLProgramCache.shared.drain(until: Date(timeIntervalSinceNow: 30)))
        let first = GLCompileCounter.shared.value
        try draw()
        #expect(GLProgramCache.shared.drain(until: Date(timeIntervalSinceNow: 30)))
        #expect(GLCompileCounter.shared.value == first)
    }

    // Run in a fresh process so the resolver used for the first context
    // can observe and reject a real driver's program binary.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_GL_BINARY_FALLBACK"] == "1"))
    func rejectedProgramBinariesRecompileAndCanBeLoadedAgain() throws {
        let counter = GLCompileCounter.shared
        try draw()
        #expect(GLProgramCache.shared.drain(until: Date(timeIntervalSinceNow: 30)))
        let loads = counter.loads, first = counter.value
        counter.rejectLoads(true)
        defer { counter.rejectLoads(false) }
        try draw()
        #expect(GLProgramCache.shared.drain(until: Date(timeIntervalSinceNow: 30)))
        #expect(counter.loads > loads)
        #expect(counter.value > first)
        let retried = counter.value
        counter.rejectLoads(false)
        try draw()
        #expect(GLProgramCache.shared.drain(until: Date(timeIntervalSinceNow: 30)))
        #expect(counter.value == retried)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_GL_PROGRAM_CACHE_DISABLED"] == "1"))
    func disabledPolicyStillCompilesInASecondContext() throws {
        let counter = GLCompileCounter.shared
        let initial = counter.value
        try draw()
        let first = counter.value
        #expect(first > initial)
        try draw()
        #expect(counter.value > first)
        #expect(counter.loads == 0)
    }
}
#endif
#endif
