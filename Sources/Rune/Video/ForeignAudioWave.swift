#if OggAudio && canImport(CRuneForeignAudio)
import CRuneForeignAudio
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// AVFoundation's optional Ogg/Matroska path. Only the compressed source
/// and one PCM block need to fit in memory. The media asset owns the WAV.
internal final class ForeignAudioWave: Sendable {
    let url: URL

    private init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url) }

    static func recognizes(_ source: MediaSource) -> Bool {
        guard let ext = Player.extensionFromLastSegment(of: source) else { return false }
        return ["oga", "ogg", "opus", "webm", "mkv", "mka"].contains(ext)
    }

    static func sniff<Bytes: Collection>(_ data: Bytes) -> Bool where Bytes.Element == UInt8 {
        data.starts(with: "OggS".utf8) || data.starts(with: [0x1a, 0x45, 0xdf, 0xa3])
    }

    static func open(_ request: MediaRequest, sniffFirst: Bool) throws -> ForeignAudioWave? {
        let data: Data
        switch request.source {
        case .stream(let stream):
            data = try stream.readToEnd()
        case .file, .url:
            let url = request.source.locationURL
            if url.isFileURL, let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
                throw NativeSurfaceError.importFailed("unsupported file URL host")
            }
            let source = try DesktopMediaSource(request: request, downloadRemote: true)
            data = try withExtendedLifetime(source) {
                let resolved = source.url.resolvingSymlinksInPath()
                guard try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw NativeSurfaceError.importFailed("not a regular file")
                }
                return try Data(contentsOf: resolved, options: .mappedIfSafe)
            }
        }
        if sniffFirst && !sniff(data) { return nil }
        return try decode(data)
    }

    private static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rune-audio", isDirectory: true)
    private static let sweepOnce: Void = sweep(directory)

    /// Ignore symlinks and directories. A regular file here is a completed
    /// or interrupted decode. Retained current clips are removed on release.
    static func sweep(_ directory: URL, now: Date = Date()) {
        let files = FileManager.default
        guard let attrs = try? files.attributesOfItem(atPath: directory.path),
              attrs[.type] as? FileAttributeType == .typeDirectory,
              let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.pathExtension == "wav" {
            guard let info = try? files.attributesOfItem(atPath: entry.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let modified = info[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > 24 * 60 * 60 else { continue }
            try? files.removeItem(at: entry)
        }
    }

    static let maxSamples = (UInt64(UInt32.max) - 36) / 2

    static func header(rate: UInt32, channels: UInt16, samples: UInt64) throws -> Data {
        guard samples <= maxSamples else {
            throw NativeSurfaceError.importFailed("audio clip is too long to decode into a WAV")
        }
        guard channels > 0, channels <= UInt16.max / 2, rate > 0,
              UInt64(rate) * UInt64(channels) * 2 <= UInt32.max else {
            throw NativeSurfaceError.importFailed("audio format or sample count exceeds WAV limits")
        }
        return FakeMicrophone.wavHeader(rate: rate, dataBytes: UInt32(samples * 2), channels: channels)
    }

    private final class Writer {
        let file: FileHandle
        var rate: UInt32 = 0
        var channels: UInt16 = 0
        var samples: UInt64 = 0
        var failure: (any Error)?

        init(_ file: FileHandle) { self.file = file }

        func append(rate: UInt32, channels: UInt32, pcm: UnsafePointer<Int16>, count: Int) throws {
            guard let channels = UInt16(exactly: channels), channels > 0, rate > 0,
                  count > 0, count.isMultiple(of: Int(channels)), UInt64(count) <= maxSamples - samples else {
                throw NativeSurfaceError.importFailed("invalid PCM block or WAV size limit exceeded")
            }
            guard samples == 0 || (self.rate == rate && self.channels == channels) else {
                throw NativeSurfaceError.importFailed("audio format changed midstream")
            }
            self.rate = rate
            self.channels = channels
            samples += UInt64(count)
            #if _endian(little)
            try file.write(contentsOf: Data(bytes: pcm, count: count * 2))
            #else
            let little = UnsafeBufferPointer(start: pcm, count: count).map(\.littleEndian)
            try little.withUnsafeBytes { try file.write(contentsOf: Data($0)) }
            #endif
        }
    }

    static func decode(_ bytes: Data) throws -> ForeignAudioWave {
        _ = sweepOnce
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try files.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else {
            throw NativeSurfaceError.importFailed("invalid decoded audio directory")
        }
        let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
        let fd = url.path.withCString { path in
            #if canImport(Darwin)
            return Darwin.open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            #else
            return Glibc.open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            #endif
        }
        guard fd >= 0 else { throw NativeSurfaceError.importFailed("cannot create decoded audio file") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let wave = ForeignAudioWave(url: url)
        let writer = Writer(file)
        try file.write(contentsOf: Data(count: 44))
        var error = [CChar](repeating: 0, count: 512)
        let capacity = error.count
        let ok = bytes.withUnsafeBytes { raw in
            rune_foreign_audio_decode(raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                { context, rate, channels, pcm, count in
                    guard let context, let pcm else { return 0 }
                    let writer = Unmanaged<Writer>.fromOpaque(context).takeUnretainedValue()
                    do {
                        try writer.append(rate: rate, channels: channels, pcm: pcm, count: count)
                        return 1
                    } catch {
                        writer.failure = error
                        return 0
                    }
                }, Unmanaged.passUnretained(writer).toOpaque(), &error, capacity)
        }
        if let failure = writer.failure { throw failure }
        guard ok == 1, writer.samples > 0 else {
            let detail = error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw NativeSurfaceError.importFailed("cannot decode audio: \(detail)")
        }
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header(rate: writer.rate, channels: writer.channels, samples: writer.samples))
        try file.close()
        return wave
    }
}

#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import ObjectiveC

private nonisolated(unsafe) var foreignAudioWaveKey: UInt8 = 0

extension ForeignAudioWave {
    func makeAsset() -> AVURLAsset {
        let asset = MediaSource.file(url).makeAVAsset(url: url, headers: [], precise: true)
        objc_setAssociatedObject(asset, &foreignAudioWaveKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }
}
#endif
#endif
