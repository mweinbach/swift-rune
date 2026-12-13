import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#endif

extension ImageCache {
    /// Reject network, device namespace and DOS device paths consistently, even when
    /// a project is inspected on another platform. Check decoded file URLs as well.
    internal static func isUNCOrDevicePath(_ path: String) -> Bool {
        func slash(_ byte: UInt8) -> Bool { byte == 47 || byte == 92 }
        let prefix = Array(path.utf8.prefix(4))
        if prefix.count >= 2 && slash(prefix[0]) && slash(prefix[1]) { return true }
        if prefix.count == 4 && slash(prefix[0]) && prefix[1] == 63 && prefix[2] == 63 && slash(prefix[3]) {
            return true
        }
        for segment in path.utf8.split(whereSeparator: slash) {
            let stem = segment.prefix(while: { $0 != 46 })
            guard stem.count == 3 || stem.count == 4 else { continue }
            let name = stem.map { (65...90).contains($0) ? $0 + 32 : $0 }
            if name.count == 3 {
                switch name {
                case Array("con".utf8), Array("prn".utf8), Array("aux".utf8), Array("nul".utf8): return true
                default: break
                }
            } else if (49...57).contains(name[3]),
                      name.starts(with: "com".utf8) || name.starts(with: "lpt".utf8) {
                return true
            }
        }
        return false
    }

    internal static func readRegularFile(_ path: String, maxBytes: Int) throws(DecodeFailure) -> Data {
        guard maxBytes >= 0 else { throw DecodeFailure("\(path): file is too large") }
        guard !path.utf8.contains(0), !isUNCOrDevicePath(path) else {
            throw DecodeFailure("\(path): UNC and device paths are disallowed")
        }
        return try readRegularFile(URL(fileURLWithPath: path), maxBytes: UInt64(maxBytes))
    }

    /// Validate the file before opening and the actual handle before reading. The extra byte
    /// detects a file that grew after stat without allocating an unbounded buffer.
    internal static func readRegularFile(
        _ url: URL, maxBytes: UInt64 = IMAGE_MAX_ALLOC, tooLargeMessage: String? = nil
    ) throws(DecodeFailure) -> Data {
        let result = try readRegularFileOrTexture(
            url, maxBytes: maxBytes, tooLargeMessage: tooLargeMessage, limits: nil, maxPx: nil, alive: { true }
        )
        switch result {
        case .bytes(let data): return data
        case .image: throw DecodeFailure("unexpected decoded texture")
        }
    }

    enum FileContents {
        case bytes(Data)
        case image(DecodedImage)
    }

    /// Raster images retain the encoded file cap. A scaled KTX2 request may
    /// refer to an enormous level zero, so validate ranges against the handle
    /// and seek directly to the required metadata and mip levels.
    static func readRegularFileOrTexture(
        _ url: URL, maxBytes: UInt64, tooLargeMessage: String? = nil, id: String? = nil,
        limits: ImageLimits?, maxPx: UInt32?, alive: () -> Bool
    ) throws(DecodeFailure) -> FileContents {
        try readRegularFileOrTexture(url, maxBytes: maxBytes, tooLargeMessage: tooLargeMessage, id: id,
                                     limits: limits, maxPx: maxPx, register: nil, alive: alive)
    }

    /// Cold cache lookup may inspect only the fixed KTX2 header. Reuse the
    /// nonblocking regular-file checks, including the post-open type check.
    static func readRegularFileOrTexture(
        _ url: URL, maxBytes: UInt64, tooLargeMessage: String? = nil, id: String? = nil,
        limits: ImageLimits?, maxPx: UInt32?, prefixOnly: Bool = false,
        register: KTX2Codec.Registrar?, alive: () -> Bool
    ) throws(DecodeFailure) -> FileContents {
        let path = url.path
        guard url.isFileURL, !path.utf8.contains(0), !isUNCOrDevicePath(path) else {
            throw DecodeFailure("\(path): UNC and device paths are disallowed")
        }
        let resolved = url.resolvingSymlinksInPath()
        let file = resolved.path
        guard !isUNCOrDevicePath(file) else { throw DecodeFailure("\(path): UNC and device paths are disallowed") }
        let tooLarge = DecodeFailure(tooLargeMessage ?? "\(path): file is too large")
        let notRegular = DecodeFailure("\(path): not a regular file")
        let missing = DecodeFailure.notFound("\(path): file not found")
        do {
            #if !os(WASI) && (canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android))
            // A file replaced by a FIFO between path lookup and open must never block a worker.
            var info = stat()
            guard fstatat(AT_FDCWD, file, &info, 0) == 0 else {
                if errno == ENOENT { throw missing }
                throw DecodeFailure("\(path): unable to inspect file")
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw notRegular }
            guard info.st_size >= 0, limits != nil || UInt64(info.st_size) <= maxBytes else { throw tooLarge }
            let descriptor = open(file, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else {
                if errno == ENOENT { throw missing }
                throw DecodeFailure("\(path): unable to open file")
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw notRegular }
            guard info.st_size >= 0, limits != nil || UInt64(info.st_size) <= maxBytes else { throw tooLarge }
            let length = UInt64(info.st_size)
            #else
            let fm = FileManager.default
            guard fm.fileExists(atPath: file) else { throw missing }
            let attrs = try fm.attributesOfItem(atPath: file)
            guard (attrs[.type] as? FileAttributeType) == .typeRegular else { throw notRegular }
            let length = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            #if os(WASI)
            guard length <= maxBytes else { throw tooLarge }
            #else
            guard limits != nil || length <= maxBytes else { throw tooLarge }
            let handle = try FileHandle(forReadingFrom: resolved)
            defer { try? handle.close() }
            #endif
            #endif
            #if os(WASI)
            let data = try Data(contentsOf: resolved)
            guard UInt64(data.count) <= maxBytes else { throw tooLarge }
            return .bytes(data)
            #else
            var data = Data()
            if prefixOnly {
                guard length >= UInt64(KTX2Codec.headerSize) else { return .bytes(data) }
                while data.count < KTX2Codec.headerSize {
                    guard let block = try handle.read(upToCount: KTX2Codec.headerSize - data.count),
                          !block.isEmpty else { break }
                    data.append(block)
                }
                return .bytes(data)
            }
            if let limits {
                while data.count < KTX2Codec.signature.count {
                    let missing = KTX2Codec.signature.count - data.count
                    guard let block = try handle.read(upToCount: missing), !block.isEmpty else { break }
                    data.append(block)
                }
                if data.starts(with: KTX2Codec.signature) {
                    let image = try KTX2Codec.decode(
                        id: id ?? path, maxPx: maxPx, limits: limits, maxFileBytes: maxBytes, alive: alive,
                        register: register
                    ) { offset, count, _ in
                        guard offset <= length && UInt64(count) <= length - offset else {
                            throw ImageError("truncated KTX2 file")
                        }
                        try handle.seek(toOffset: offset)
                        var bytes: [UInt8] = []
                        bytes.reserveCapacity(min(count, 65_536))
                        while bytes.count < count {
                            guard alive() else { throw ImageError("image decode cancelled") }
                            let wanted = min(count - bytes.count, 65_536)
                            guard let block = try handle.read(upToCount: wanted), !block.isEmpty else {
                                throw ImageError("truncated KTX2 file")
                            }
                            bytes.append(contentsOf: block)
                        }
                        return bytes
                    }
                    return .image(image)
                }
                guard length <= maxBytes, UInt64(data.count) <= maxBytes else { throw tooLarge }
            }
            while true {
                let available = maxBytes - UInt64(data.count)
                let count = Int(min(available, 65_535)) + 1
                guard let block = try handle.read(upToCount: count), !block.isEmpty else { break }
                guard UInt64(block.count) <= available else { throw tooLarge }
                data.append(block)
            }
            return .bytes(data)
            #endif
        } catch let error as ImageError {
            throw DecodeFailure(error.message)
        } catch let error as DecodeFailure {
            throw error
        } catch {
            throw DecodeFailure("\(path): \(error.localizedDescription)")
        }
    }
}
