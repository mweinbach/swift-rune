#if !os(WASI)
import Foundation
import RuneRef
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension InspectionRecordConfig {
    /// The encoder only receives an internally generated staging name.
    /// Never give a user-supplied path or a protocol URL to ffmpeg.
    func arguments(staged: URL, width: Int, height: Int) throws -> [String] {
        let output = InspectionOutput.localArgument(staged.path)
        if format == .gif {
            let rate = Int(exactly: fps).map(String.init) ?? String(fps)
            return [
                "-hide_banner", "-loglevel", "error", "-nostdin", "-n",
                "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(width)x\(height)",
                "-r", rate, "-i", "-", "-vf",
                "split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer",
                "-loop", "0", output,
            ]
        }
        var arguments = try ToolingVideoEncoder.ffmpegArgs(outputPath: output, width: width, height: height,
                                                           fps: fps, seekable: seekable)
        if let index = arguments.firstIndex(of: "-y") { arguments[index] = "-n" }
        else { arguments.insert("-n", at: 0) }
        return arguments
    }

    func metadata(window: String, width: Int, height: Int) -> InspectionObject {
        ["window": window, "path": path, "format": format.rawValue, "fps": fps, "width": width, "height": height]
    }
}

/// One bounded queue and worker per recorded window. Readback callbacks,
/// clock ticks, and stop requests never wait on ffmpeg or filesystem I/O.
final class InspectionRecorder: @unchecked Sendable {
    private enum Packet { case pixels(FramePixels), repeatLast }
    private enum NoFrames: Error { case empty }
    private struct Stats {
        var frames: UInt64 = 0, repeated: UInt64 = 0, bytes: UInt64 = 0
        var cap: String?
    }
    static let maxSessions = 4
    static let depth = 4
    let window: String
    let config: InspectionRecordConfig
    let width: Int
    let height: Int
    private let gate = NSCondition()
    private var packets: [Packet] = []
    private var dropped: UInt64 = 0
    private var capturing = false
    private var closed = false
    private var stopRequested = false
    private var stopReply: InspectionReply?
    private var outcome: Result<Stats, any Error>?
    // This deadline is only read and written by the host thread.
    private(set) var nextTick: Double
    var stopped: Bool { gate.withLock { closed || stopRequested } }
    var finished: Bool { gate.withLock { outcome != nil } }

    init(window: String, size: Vec2, scale: Float, config: InspectionRecordConfig, now: Double) throws {
        let factor = max(1, scale)
        guard let w = Int(exactly: max(1, (size.x * factor).rounded())),
              let h = Int(exactly: max(1, (size.y * factor).rounded())),
              size.x > 0, size.y > 0, w <= InspectionRecordConfig.maxPixels / h else {
            throw InspectionFailure("window pixel area exceeds recording limit of \(InspectionRecordConfig.maxPixels) px",
                                    code: .recording)
        }
        self.window = window
        self.config = config
        self.width = w
        self.height = h
        self.nextTick = now
    }

    func start(_ reply: InspectionReply) {
        Thread.detachNewThread { [self] in
            Thread.current.name = "rune-record"
            let result = Result { try encode(start: reply) }
            if case let .failure(error) = result {
                reply.failure(.recording, error.localizedDescription, data: ["window": window])
            }
            let pending = gate.withLock {
                closed = true
                packets.removeAll()
                outcome = result
                let pending = stopReply
                stopReply = nil
                gate.broadcast()
                return pending
            }
            if let pending { finish(pending, with: result) }
        }
    }

    /// Stop acknowledgements include every frame already accepted by the
    /// queue. An automatic cap can finish first and leave its summary here.
    func stop(_ reply: InspectionReply? = nil) {
        gate.lock()
        guard !stopRequested else {
            gate.unlock()
            reply?.failure(.recording, "recording is already stopping", data: ["window": window])
            return
        }
        stopRequested = true
        let result = outcome
        if result == nil { stopReply = reply }
        if reply == nil { packets.removeAll() }
        gate.signal()
        gate.unlock()
        if let reply, let result { finish(reply, with: result) }
    }

    func shutdown() {
        if !gate.withLock({ stopRequested }) { stop() }
        gate.lock()
        while outcome == nil { gate.wait() }
        gate.unlock()
    }

    func tick(at now: Double, window target: InspectionWindow) {
        guard now >= nextTick, !stopped else { return }
        nextTick = now + 1 / config.fps
        let ready = gate.withLock {
            guard target.canPresent, (!target.occluded || target.canFallback), !capturing else { return false }
            capturing = true
            return true
        }
        guard ready else { enqueue(.repeatLast); return }
        target.requestCapture(rect: nil) { [weak self] result in
            guard let self else { return }
            self.gate.withLock { self.capturing = false }
            if case let .success(frame) = result { self.enqueue(.pixels(frame)) }
        }
    }

    private func enqueue(_ packet: Packet) {
        gate.withLock {
            guard !closed, !stopRequested else { return }
            guard packets.count < Self.depth else { dropped &+= 1; return }
            packets.append(packet)
            gate.signal()
        }
    }

    private func next(until deadline: Double) -> Packet? {
        gate.lock()
        defer { gate.unlock() }
        while packets.isEmpty && !stopRequested {
            let remaining = deadline - RuneExecutionContext.hostUptime
            guard remaining > 0, gate.wait(until: Date(timeIntervalSinceNow: remaining)) else { return nil }
        }
        return packets.isEmpty ? nil : packets.removeFirst()
    }

    private func finish(_ reply: InspectionReply, with result: Result<Stats, any Error>) {
        switch result {
        case let .failure(error):
            reply.failure(.recording, error.localizedDescription, data: ["window": window])
        case let .success(stats):
            var metadata = config.metadata(window: window, width: width, height: height)
            metadata["frames"] = stats.frames
            metadata["repeatedFrames"] = stats.repeated
            metadata["droppedFrames"] = gate.withLock { dropped }
            metadata["bytes"] = stats.bytes
            metadata["capped"] = stats.cap != nil
            metadata["capReason"] = stats.cap as Any
            reply.success(metadata)
        }
    }

    /// Crop or zero-pad at the origin when the window changes size.
    /// A malformed source row can never change the encoder's byte stride.
    static func fit(_ source: FramePixels, width: Int, height: Int, into pixels: inout [UInt8]) {
        let size = width * height * 4
        pixels.removeAll(keepingCapacity: true)
        pixels.append(contentsOf: repeatElement(UInt8(0), count: size))
        let stride = Int(source.width) * 4
        let n = min(stride, width * 4)
        guard n > 0 else { return }
        for y in 0..<min(Int(source.height), height) {
            let start = y * stride
            guard start + n <= source.rgba.count else { break }
            let offset = y * width * 4
            pixels.replaceSubrange(offset..<(offset + n), with: source.rgba[start..<(start + n)])
        }
    }

    private func encode(start: InspectionReply) throws -> Stats {
        #if os(macOS) || os(Linux) || os(Windows)
        guard let ffmpeg = ToolingVideoEncoder.findFFmpegOnPath() else {
            throw InspectionFailure("record.start requires ffmpeg on PATH", code: .recording)
        }
        let destination = try InspectionOutput(config.path, method: "record.start")
        var stats = Stats()
        do {
            try destination.create { sink in
                let manager = FileManager.default
                let directory = manager.temporaryDirectory.appendingPathComponent("rune-record-stage-\(UUID().uuidString)",
                                                                                isDirectory: true)
                #if os(Windows)
                try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                #else
                guard mkdir(directory.path, mode_t(0o700)) == 0 else {
                    throw InspectionFailure("could not create private recording directory (errno \(errno))")
                }
                #endif
                defer { try? manager.removeItem(at: directory) }
                let staged = directory.appendingPathComponent("out.\(config.format.rawValue)")
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: ffmpeg)
                process.arguments = try config.arguments(staged: staged, width: width, height: height)
                process.standardInput = pipe
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                let encoder = ToolingVideoEncoder(process: process, stdinPipe: pipe, outputPath: staged.path,
                                                  width: width, height: height)
                var info = config.metadata(window: window, width: width, height: height)
                info["maxDuration"] = config.maxDuration
                info["maxFrames"] = config.maxFrames
                info["maxBytes"] = config.maxBytes
                info["recording"] = true
                start.success(info)
                let deadline = RuneExecutionContext.hostUptime + config.maxDuration
                var last: [UInt8] = []
                while let packet = next(until: deadline) {
                    switch packet {
                    case .repeatLast:
                        if last.isEmpty {
                            if RuneExecutionContext.hostUptime >= deadline { stats.cap = "maxDuration"; break }
                            continue
                        }
                        stats.repeated &+= 1
                    case let .pixels(pixels):
                        if pixels.width == width, pixels.height == height, pixels.rgba.count == width * height * 4 {
                            last = pixels.rgba
                        } else {
                            Self.fit(pixels, width: width, height: height, into: &last)
                        }
                    }
                    if last.isEmpty { break }
                    try encoder.writeFrame(Frame(width: width, height: height, rgba: last))
                    stats.frames &+= 1
                    if stats.frames >= config.maxFrames { stats.cap = "maxFrames"; break }
                    if RuneExecutionContext.hostUptime >= deadline { stats.cap = "maxDuration"; break }
                    if stats.frames.isMultiple(of: 15),
                       let bytes = (try? manager.attributesOfItem(atPath: staged.path)[.size]) as? NSNumber,
                       bytes.uint64Value >= config.maxBytes { stats.cap = "maxBytes"; break }
                }
                if stats.cap == nil, !gate.withLock({ stopRequested }), RuneExecutionContext.hostUptime >= deadline {
                    stats.cap = "maxDuration"
                }
                gate.withLock { closed = true }
                guard stats.frames > 0 else {
                    _ = try? encoder.finish()
                    throw NoFrames.empty
                }
                try encoder.finish()
                let source = try Self.openStaged(staged)
                defer { try? source.close() }
                while let block = try source.read(upToCount: 65_536), !block.isEmpty {
                    let count = min(UInt64(block.count), config.maxBytes - stats.bytes)
                    if count > 0 { try sink(block.prefix(Int(count))) }
                    stats.bytes += count
                    if count < block.count {
                        if stats.cap == nil { stats.cap = "maxBytes" }
                        break
                    }
                }
            }
        } catch NoFrames.empty {
            // Exclusive creation rolled back the placeholder.
        }
        return stats
        #else
        throw InspectionFailure("record.start needs a host with ffmpeg process support", code: .recording)
        #endif
    }

    #if os(macOS) || os(Linux) || os(Windows)
    private static func openStaged(_ path: URL) throws -> FileHandle {
        #if os(Windows)
        let values = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true && values.isSymbolicLink != true else {
            throw InspectionFailure("recording stage must contain a regular file")
        }
        return try FileHandle(forReadingFrom: path)
        #else
        let file = open(path.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        var info = stat()
        guard file >= 0, fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid() else {
            if file >= 0 { _ = close(file) }
            throw InspectionFailure("recording stage must contain a regular file owned by this user")
        }
        return FileHandle(fileDescriptor: file, closeOnDealloc: true)
        #endif
    }
    #endif
}
#endif
