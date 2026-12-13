import Foundation

extension NotificationImage {
    typealias Encoded = (format: NotificationImageFormat, bytes: [UInt8])

    /// Header sniffing is separate from MIME and size validation. A backend
    /// that decodes pixels in-process must check dimensions before decoding.
    func inMemory() -> Encoded? {
        switch self {
        case .path: return nil
        case .encoded(let mime, let bytes):
            guard !bytes.isEmpty, bytes.count <= Self.maxBytes,
                  let format = NotificationImageFormat(mime: mime) else { return nil }
            return (format, bytes)
        case .rgba(let w, let h, let pixels):
            guard let png = NotificationPNG.encode(width: w, height: h, pixels: pixels) else { return nil }
            return (.png, png)
        }
    }

    #if !os(WASI)
    private static func localFile(_ path: String) -> (NotificationImageFormat, URL)? {
        guard let format = NotificationImageFormat.localPath(path) else { return nil }
        #if os(Windows)
        guard path.utf8.dropFirst().first == 58 else { return nil }
        #else
        guard path.hasPrefix("/") else { return nil }
        #endif
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let count = values.fileSize, count > 0, count <= maxBytes else { return nil }
        return (format, url)
    }

    func validatedBytes() -> Encoded? {
        guard case .path(let path) = self else { return inMemory() }
        guard let (format, url) = Self.localFile(path), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // Bound the actual read too, in case the file changed since the size check.
        var bytes = [UInt8]()
        do {
            while let block = try handle.read(upToCount: min(65536, Self.maxBytes + 1 - bytes.count)),
                  !block.isEmpty {
                bytes.append(contentsOf: block)
                if bytes.count > Self.maxBytes { return nil }
            }
        } catch { return nil }
        return bytes.isEmpty ? nil : (format, bytes)
    }

    func localFile() -> URL? {
        if case .path(let path) = self { return Self.localFile(path)?.1 }
        return temporaryCopy()
    }

    /// Apple takes ownership of the attachment. Give it a private copy even
    /// when the caller supplied a path, so that the original stays in place.
    func temporaryCopy() -> URL? {
        guard let encoded = validatedBytes(), let directory = NotificationFileCache.directory else { return nil }
        let file = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(encoded.format.fileExtension)
        do {
            try Data(encoded.bytes).write(to: file, options: [.withoutOverwriting])
            #if !os(Windows)
            do {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            } catch {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            #endif
            NotificationFileCache.record(file)
            return file
        } catch { return nil }
    }
    #endif
}

#if !os(WASI)
private enum NotificationFileCache {
    static let directory: URL? = {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("rune-notify-img-" + UUID().uuidString, isDirectory: true)
        #if os(Windows)
        let attributes: [FileAttributeKey: Any] = [:]
        #else
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #endif
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: attributes)
            return dir
        } catch { return nil }
    }()
    static let recent = NotifyLock(initialState: [URL]())

    static func record(_ file: URL) {
        let expired = recent.withLock { files -> URL? in
            files.append(file)
            return files.count > 64 ? files.removeFirst() : nil
        }
        if let expired { try? FileManager.default.removeItem(at: expired) }
    }
}
#endif

/// PNG encoder for tightly packed, straight RGBA8. Stored DEFLATE blocks
/// avoid introducing image-codec dependencies into notification-only apps.
enum NotificationPNG {
    private static let crcTable: [UInt32] = (0..<256).map { number in
        var word = UInt32(number)
        for _ in 0..<8 { word = (word >> 1) ^ (word & 1 == 0 ? 0 : 0xedb88320) }
        return word
    }

    static func encode(width: Int, height: Int, pixels: [UInt8]) -> [UInt8]? {
        let limit = 1...NotificationImage.maxDimension
        guard limit.contains(width), limit.contains(height),
              pixels.count <= NotificationImage.maxBytes, pixels.count == width * height * 4 else { return nil }
        let stride = width * 4
        let rawCount = (stride + 1) * height
        let blockSize = Int(UInt16.max)
        let zlibCount = rawCount + ((rawCount + blockSize - 1) / blockSize) * 5 + 6
        let total = 57 + zlibCount
        guard total <= NotificationImage.maxBytes else { return nil }

        var out = [UInt8]()
        out.reserveCapacity(total)
        func put(_ value: UInt32) {
            out.append(UInt8(truncatingIfNeeded: value >> 24))
            out.append(UInt8(truncatingIfNeeded: value >> 16))
            out.append(UInt8(truncatingIfNeeded: value >> 8))
            out.append(UInt8(truncatingIfNeeded: value))
        }
        func chunk(_ type: String, size: Int, payload: () -> Void) {
            put(UInt32(size))
            let start = out.count
            out.append(contentsOf: type.utf8)
            payload()
            var crc: UInt32 = .max
            for byte in out[start...] {
                crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 255)]
            }
            put(~crc)
        }
        out.append(contentsOf: [137, 80, 78, 71, 13, 10, 26, 10])
        chunk("IHDR", size: 13) {
            put(UInt32(width))
            put(UInt32(height))
            out.append(contentsOf: [8, 6, 0, 0, 0])
        }
        chunk("IDAT", size: zlibCount) {
            out.append(contentsOf: [0x78, 1])
            var a: UInt32 = 1, b: UInt32 = 0
            var remaining = rawCount
            var rowOffset = 0
            var offset = 0
            while remaining > 0 {
                let count = min(remaining, blockSize)
                remaining -= count
                out.append(remaining == 0 ? 1 : 0)
                for len in [count, ~count] {
                    out.append(UInt8(truncatingIfNeeded: len))
                    out.append(UInt8(truncatingIfNeeded: len >> 8))
                }
                for _ in 0..<count {
                    let byte: UInt8
                    if rowOffset == 0 {
                        byte = 0 // no scanline filter
                    } else {
                        byte = pixels[offset]
                        offset += 1
                    }
                    rowOffset = rowOffset == stride ? 0 : rowOffset + 1
                    out.append(byte)
                    a += UInt32(byte)
                    if a >= 65521 { a -= 65521 }
                    b += a
                    if b >= 65521 { b -= 65521 }
                }
            }
            put((b << 16) | a)
        }
        chunk("IEND", size: 0) {}
        return out
    }
}
