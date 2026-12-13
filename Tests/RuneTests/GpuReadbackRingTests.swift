// crates/rune/src/tooling/record/tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Pipelined texture readback", .serialized)
struct GpuReadbackRingTests {
    @Test func fifoBoundsBeforeAndAfterPacing() {
        var submissions = InFlightSubmissions<Int>()
        var waited: [Int] = []
        for index in 0..<10 {
            submissions.push(index)
            #expect(submissions.count <= 3)
            submissions.paceWith { waited.append($0) }
            #expect(submissions.count < 3)
        }
        #expect(waited == Array(0..<8))
        #expect(submissions.items == [8, 9])
        submissions.clear()
        waited.removeAll()
        submissions.push(10)
        submissions.push(11)
        submissions.paceWith { waited.append($0) }
        #expect(waited.isEmpty)
        var serial = InFlightSubmissions<Int>(depth: 0)
        serial.push(42)
        serial.paceWith { waited.append($0) }
        #expect(waited == [42])
    }

    private func bytes(index: Int, width: Int, height: Int) -> [UInt8] {
        var raw = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                raw += [UInt8(index * 20), UInt8(y * 10), UInt8(x * 6), 255]
            }
        }
        return raw
    }

    @Test func orderAndOrientationMatchSerialCopiesAcrossWraps() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let width = 37, height = 23
        let texture = try device.makeTexture(width: width, height: height, format: .rgba8Unorm,
                                             usage: [.renderAttachment, .copySrc, .copyDst])
        let ring = try GpuReadbackRing<Int>(texture)
        var received = [Int]()
        var frames = [[UInt8]]()
        func collect(_ tag: Int, _ pixels: Frame) {
            received.append(tag)
            frames.append(pixels.rgba)
        }
        for index in 0..<11 {
            if let (tag, pixels) = try ring.makeRoom() { collect(tag, pixels) }
            let command = try GpuFrameCommands(texture)
            try command.upload(bytes(index: index, width: width, height: height), into: texture)
            try ring.submit(command, tag: index)
            #expect(ring.count <= 3)
            if index.isMultiple(of: 4) { try ring.ready(collect) }
        }
        try ring.finish(collect)
        #expect(received == Array(0..<11))
        try #require(frames.count == 11)
        for index in 0..<11 {
            let command = try GpuFrameCommands(texture)
            let expected = bytes(index: index, width: width, height: height)
            try command.upload(expected, into: texture)
            try command.commit()
            try command.complete(wait: true)
            let serial = try texture.readRaw()
            #expect(serial == expected)
            #expect(frames[index] == serial)
        }
    }

    @Test func rawPrecisionAndSerialDepth() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        for format: GpuTextureFormat in [.bgra8Unorm, .rgba8UnormSrgb, .rgb10a2Unorm, .rgba16Float] {
            let t = try device.makeTexture(width: 3, height: 2, format: format,
                                           usage: [.renderAttachment, .copySrc, .copyDst])
            let ring = try GpuReadbackRing<Int>(t, premultiplied: false, depth: 0)
            #expect(ring.depth == 1)
            let command = try GpuFrameCommands(t)
            var raw = bytes(index: 3, width: 3, height: 2)
            if format == .rgba16Float {
                raw = [UInt8](repeating: 0, count: 6 * 8)
                for i in 0..<24 {
                    CapturePixels.put16(f32ToF16Bits(Float(i) * 0.25 - 1), into: &raw, at: i * 2)
                }
            }
            try command.upload(raw, into: t)
            try ring.submit(command, tag: 55)
            #expect(throws: OffscreenRenderError.self) { try ring.submit(command, tag: 56) }
            let first = try ring.popRaw(wait: true)
            let (tag, pixels) = try #require(first)
            #expect(tag == 55 && ring.count == 0)
            #expect(pixels == raw)
            #expect(try t.readRaw() == pixels)
            #expect(throws: OffscreenRenderError.self) { try ring.submit(command, tag: 57) }
        }
    }

    @Test func anAbortedCompanionCallbackLeavesTheSlotReusable() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let target = try device.makeTexture(width: 13, height: 10, format: .rgba8Unorm,
                                            usage: [.renderAttachment, .copySrc, .copyDst])
        let ring = try GpuReadbackRing<Int>(target, depth: 1)
        let aborted = try GpuFrameCommands(target)
        enum Rejected: Error { case callback }
        #expect(throws: Rejected.self) {
            try ring.submit(aborted, tag: 1) { throw Rejected.callback }
        }
        #expect(!aborted.committed && ring.count == 0)
        let next = try GpuFrameCommands(target)
        let image = bytes(index: 7, width: 13, height: 10)
        try next.upload(image, into: target)
        try ring.submit(next, tag: 2)
        let pair = try ring.popRaw(wait: true)
        let (tag, pixels) = try #require(pair)
        #expect(tag == 2 && pixels == image)
    }

    @Test func nativeSubmissionsArePacedBeforeExceedingCapacity() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(renderer)
        let t = try device.makeTexture(width: 32, height: 32, format: .rgba8Unorm,
                                       usage: [.renderAttachment, .copySrc, .copyDst])
        var submissions = InFlightSubmissions<GpuFrameCommands>()
        var completed = 0
        for i in 0..<10 {
            submissions.paceWith { first in
                do {
                    if try first.complete(wait: true) { completed += 1 }
                } catch { Issue.record("Command failed to retire \(error)") }
            }
            #expect(submissions.count < 3)
            let cmd = try GpuFrameCommands(t)
            try cmd.upload([UInt8](repeating: UInt8(i), count: 32 * 32 * 4), into: t)
            try cmd.commit()
            submissions.push(cmd)
        }
        #expect(completed == 7 && submissions.count == 3)
        for cmd in submissions.items { try cmd.complete(wait: true) }
        #expect(try t.readRaw() == [UInt8](repeating: 9, count: 32 * 32 * 4))
    }
}
