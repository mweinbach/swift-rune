import Foundation

#if os(Windows)
import WinSDK

extension InspectClient {
    private func openPipe() throws -> HANDLE {
        let pipe = try Self.windowsPipe(path)
        return try pipe.withCString(encodedAs: UTF16.self) { name in
            for attempt in 0...10 {
                // SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION prevents the
                // server from impersonating the inspecting process.
                if let handle = CreateFileW(name, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil,
                                            DWORD(OPEN_EXISTING), DWORD(0x0011_0000), nil),
                   handle != INVALID_HANDLE_VALUE { return handle }
                if GetLastError() != ERROR_PIPE_BUSY || attempt == 10 { break }
                _ = WaitNamedPipeW(name, 20)
            }
            throw CLIError("failed to open pipe \(pipe)")
        }
    }

    func exchange(_ request: [UInt8], timeout: Double) throws -> [UInt8] {
        let handle = try openPipe()
        defer { _ = CloseHandle(handle) }
        try request.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                var count: DWORD = 0
                guard WriteFile(handle, start.advanced(by: offset), DWORD(bytes.count - offset), &count, nil),
                      count > 0 else { throw CLIError("failed to write to inspector pipe") }
                offset += Int(count)
            }
        }
        return try Self.readLine { bytes in
            var count: DWORD = 0
            guard ReadFile(handle, bytes.baseAddress, DWORD(bytes.count), &count, nil) else {
                if GetLastError() == ERROR_BROKEN_PIPE { return 0 }
                throw CLIError("failed to read inspector pipe")
            }
            return Int(count)
        }
    }
}

#elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif

extension InspectClient {
    /// Long socket paths are connected through a private short alias. The
    /// process working directory is never changed, even on platforms without procfs.
    private func withEndpoint<T>(_ action: (String) throws -> T) throws -> T {
        try Self.validateUnixPath(path)
        let maxLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
        if path.utf8.count <= maxLength { return try action(path) }
        let absolute = URL(fileURLWithPath: path)
        #if os(Linux)
        let directory = open(absolute.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        if directory >= 0 {
            defer { _ = close(directory) }
            let link = "/proc/self/fd/\(directory)"
            let alias = link + "/" + absolute.lastPathComponent
            if alias.utf8.count <= maxLength && access(link, F_OK) == 0 { return try action(alias) }
        }
        #endif
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("rune-inspect-\(UUID().uuidString)")
        guard mkdir(dir.path, 0o700) == 0 else { throw CLIError("cannot create a private socket alias directory") }
        defer { _ = rmdir(dir.path) }
        let link = dir.appendingPathComponent("s").path
        guard symlink(absolute.path, link) == 0 else { throw CLIError("cannot create a temporary socket alias") }
        defer { _ = unlink(link) }
        return try action(link)
    }

    func exchange(_ request: [UInt8], timeout: Double) throws -> [UInt8] {
        try withEndpoint { name in
            #if os(Linux)
            let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            let flags = Int32(MSG_NOSIGNAL)
            #else
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            let flags: Int32 = 0
            #endif
            guard fd >= 0 else { throw CLIError("failed to open Unix socket") }
            defer { _ = close(fd) }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            #if canImport(Darwin)
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
            #endif
            func deadline(_ kind: Int32, _ seconds: Double) {
                let micros = Int(seconds * 1_000_000)
                var value = timeval(tv_sec: micros / 1_000_000, tv_usec: numericCast(micros % 1_000_000))
                _ = setsockopt(fd, SOL_SOCKET, kind, &value, socklen_t(MemoryLayout<timeval>.size))
            }
            deadline(SO_RCVTIMEO, timeout)
            deadline(SO_SNDTIMEO, 5)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            guard name.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
                throw CLIError.usage("inspect socket path too long")
            }
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name.utf8) }
            let status = withUnsafePointer(to: address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard status == 0 else {
                throw CLIError("failed to connect to \(CLIJSON.terminal(path)): \(String(cString: strerror(errno)))")
            }
            try request.withUnsafeBytes { bytes in
                guard let start = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count {
                    let n = send(fd, start.advanced(by: offset), bytes.count - offset, flags)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw CLIError("failed to write to inspector socket") }
                    offset += n
                }
            }
            return try Self.readLine { bytes in
                while true {
                    let n = recv(fd, bytes.baseAddress, bytes.count, 0)
                    if n < 0 && errno == EINTR { continue }
                    guard n >= 0 else { throw CLIError("failed to read inspector reply: \(String(cString: strerror(errno)))") }
                    return n
                }
            }
        }
    }
}
#else
extension InspectClient {
    func exchange(_ request: [UInt8], timeout: Double) throws -> [UInt8] {
        throw CLIError("local inspection needs a native Unix socket or Windows named pipe")
    }
}
#endif
