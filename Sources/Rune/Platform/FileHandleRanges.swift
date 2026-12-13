import Foundation
#if os(Android)
import Android
#endif

// file_dialog/handle.rs. All offsets are zero based. Avoid offset + length in
// native integer space, including for Data slices with a nonzero startIndex.
extension FileHandleProvider {
    public func readRange(offset: UInt64, length: Int) throws -> Data {
        guard length >= 0 else { throw FileDialogError("negative file read length") }
        guard length > 0 else { return Data() }
        if let streaming = self as? any StreamingFileHandleProvider {
            let stream = try streaming.reader()
            defer { try? stream.close() }
            return try RuneFileHandle.readStreamRange(offset: offset, length: length) {
                try stream.read(upToCount: $0)
            }
        }
        return RuneFileHandle.slice(try readData(), offset: offset, length: length)
    }
}

extension RuneFileHandle {
    static func slice(_ data: Data, offset: UInt64, length: Int) -> Data {
        guard length > 0 && offset < UInt64(data.count) else { return Data() }
        let start = data.startIndex + Int(offset)
        return data.subdata(in: start..<(start + min(length, data.endIndex - start)))
    }

    static func readStreamRange(offset: UInt64, length: Int,
                                read: (Int) throws -> Data?) throws -> Data {
        guard length >= 0 else { throw FileDialogError("negative file read length") }
        guard length > 0 else { return Data() }
        var skip = offset
        while skip > 0 {
            let count = Int(min(skip, 64 * 1024))
            guard let part = try read(count), !part.isEmpty else { return Data() }
            guard part.count <= count else { throw FileDialogError("provider exceeded requested byte range") }
            skip -= UInt64(part.count)
        }
        var result = Data()
        while result.count < length {
            let count = min(length - result.count, 64 * 1024)
            guard let part = try read(count), !part.isEmpty else { break }
            guard part.count <= count else { throw FileDialogError("provider exceeded requested byte range") }
            result.append(part)
        }
        return result
    }

    #if !os(WASI)
    /// Read from a newly opened file, falling back to bounded skipping for pipes
    /// and document descriptors. A zero stat size does not imply EOF for procfs.
    static func readFileRange(_ file: Foundation.FileHandle, offset: UInt64, length: Int) throws -> Data {
        guard length >= 0 else { throw FileDialogError("negative file read length") }
        guard length > 0 && offset < UInt64(Int64.max) else { return Data() }
        var skip: UInt64 = 0
        if offset > 0 {
            do { try file.seek(toOffset: offset) }
            catch {
                let failure = error as NSError
                let posix = (failure.userInfo[NSUnderlyingErrorKey] as? NSError) ?? failure
                guard posix.domain == NSPOSIXErrorDomain,
                      posix.code == Int(POSIXErrorCode.ESPIPE.rawValue) ||
                      posix.code == Int(POSIXErrorCode.EOPNOTSUPP.rawValue) else { throw error }
                skip = offset
            }
        }
        return try readStreamRange(offset: skip, length: length) { try file.read(upToCount: $0) }
    }
    #endif

    /// Read at most length bytes. Each call opens its own cursor and returns
    /// empty data at or past EOF. Browser files use the asynchronous overload.
    public func readRangeBytes(offset: UInt64, length: Int) throws -> Data {
        guard length >= 0 else { throw FileDialogError("negative file read length") }
        if let provider { return try provider.readRange(offset: offset, length: length) }
        #if os(WASI)
        throw FileDialogError("local filesystem paths are unsupported on web")
        #else
        guard let path else { throw FileDialogError("no readable file backing") }
        let file = try Foundation.FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        return try Self.readFileRange(file, offset: offset, length: length)
        #endif
    }

    /// Slice a browser Blob on the page, or open an independent reader off the UI thread.
    public func readRange(offset: UInt64, length: Int) async throws -> Data {
        try Task.checkCancellation()
        if let web = webProvider, let transport = web.transport {
            defer { withExtendedLifetime(web) {} }
            return try await transport.readRange(web.id, offset: offset, length: length, maxBytes: web.maxReadBytes)
        }
        #if os(WASI)
        return try readRangeBytes(offset: offset, length: length)
        #else
        return try await Task.detached(priority: .userInitiated) {
            try readRangeBytes(offset: offset, length: length)
        }.value
        #endif
    }
}

extension MemoryFileHandleProvider {
    public func readRange(offset: UInt64, length: Int) throws -> Data {
        guard length >= 0 else { throw FileDialogError("negative file read length") }
        return RuneFileHandle.slice(try readData(), offset: offset, length: length)
    }
}

extension MimeTaggedFileHandleProvider {
    public func readRange(offset: UInt64, length: Int) throws -> Data {
        try RuneFileHandle(name: "", path: path, provider: base).readRangeBytes(offset: offset, length: length)
    }
}

extension SecurityScopedFileHandleProvider {
    public func readRange(offset: UInt64, length: Int) throws -> Data {
        #if canImport(Darwin)
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        #endif
        return try RuneFileHandle.fromPath(url).readRangeBytes(offset: offset, length: length)
    }
}
