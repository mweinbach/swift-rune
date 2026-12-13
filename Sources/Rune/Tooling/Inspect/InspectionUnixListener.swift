#if !os(WASI) && !os(Windows) && (canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android))
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Android
#endif

/// The accept loop owns the listening descriptor. Clients are bounded by
/// the mailbox and get independent readers so a stalled peer cannot block
/// the UI, a new connection, or another client's frame wait.
final class InspectionUnixListener: InspectionListener, @unchecked Sendable {
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private let descriptor: Int32
    private let path: String
    private let identity: Identity?
    let boundEndpoint: MobileInspectionEndpoint?
    private let mailbox: InspectionMailbox
    private let state = NSCondition()
    private var stopped = false
    private var finished = false

    init(path raw: String, mailbox: InspectionMailbox) throws {
        guard !raw.isEmpty, !raw.utf8.contains(0),
              let file = raw.split(separator: "/", omittingEmptySubsequences: false).last,
              !file.isEmpty, file != ".", file != ".." else {
            throw InspectionFailure("--inspect-socket requires a non-empty Unix socket path with a file name")
        }
        let path = URL(fileURLWithPath: raw, isDirectory: false).path
        let fd = try Self.socketFD()
        do {
            try Self.withPath(path) { address, length in
                if let existing = try Self.identity(at: path) {
                    let probe = try Self.socketFD()
                    defer { _ = close(probe) }
                    _ = fcntl(probe, F_SETFL, O_NONBLOCK)
                    let rc = connect(probe, address, length)
                    guard rc != 0 && (errno == ECONNREFUSED || errno == ENOENT) else {
                        throw InspectionFailure.diagnostic("--inspect-socket path \(path) is already in use or inaccessible")
                    }
                    Self.removeOwnedSocket(at: path, identity: existing)
                }
                guard bind(fd, address, length) == 0 else {
                    throw InspectionFailure.diagnostic("failed to bind inspect socket \(path) (errno \(errno))")
                }
            }
            guard let id = try Self.identity(at: path) else { throw InspectionFailure("inspect socket disappeared while binding") }
            do {
                guard fchmodat(AT_FDCWD, path, mode_t(0o600), AT_SYMLINK_NOFOLLOW) == 0,
                      try Self.identity(at: path) == id else {
                    throw InspectionFailure.diagnostic("failed to set 0600 permissions on inspect socket \(path)")
                }
                guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, listen(fd, 16) == 0 else {
                    throw InspectionFailure.diagnostic("failed to listen on \(path) (errno \(errno))")
                }
            } catch {
                Self.removeOwnedSocket(at: path, identity: id)
                throw error
            }
            identity = id
        } catch {
            _ = close(fd)
            throw error
        }
        boundEndpoint = nil
        self.path = path
        descriptor = fd
        self.mailbox = mailbox
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    init(endpoint: MobileInspectionEndpoint, mailbox: InspectionMailbox) throws {
        let family: Int32
        switch endpoint {
        case .tcp(let ipv6, _): family = ipv6 ? AF_INET6 : AF_INET
        case .abstract: family = AF_UNIX
        }
        let fd = try Self.socketFD(family)
        do {
            boundEndpoint = try Self.bindLocal(endpoint, to: fd)
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, listen(fd, 16) == 0 else {
                throw InspectionFailure("failed to listen on \(endpoint.display) (errno \(errno))")
            }
        } catch {
            _ = close(fd)
            throw error
        }
        identity = nil
        path = endpoint.display
        descriptor = fd
        self.mailbox = mailbox
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    private static func bindLocal(_ endpoint: MobileInspectionEndpoint, to fd: Int32) throws -> MobileInspectionEndpoint {
        func bindAddress<Addr>(_ addr: inout Addr, size: Int? = nil) throws {
            var length = socklen_t(size ?? MemoryLayout<Addr>.size)
            try withUnsafeMutablePointer(to: &addr) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    guard bind(fd, address, length) == 0, getsockname(fd, address, &length) == 0 else {
                        throw InspectionFailure("failed to bind inspect socket \(endpoint.display) (errno \(errno))")
                    }
                }
            }
        }
        switch endpoint {
        case .tcp(false, let port):
            var addr = sockaddr_in()
            #if canImport(Darwin)
            addr.sin_len = UInt8(MemoryLayout.size(ofValue: addr))
            #endif
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
            try bindAddress(&addr)
            guard addr.sin_family == sa_family_t(AF_INET),
                  addr.sin_addr.s_addr == UInt32(0x7f00_0001).bigEndian else {
                throw InspectionFailure("bound IPv4 inspect socket is not on 127.0.0.1")
            }
            return .tcp(ipv6: false, port: UInt16(bigEndian: addr.sin_port))
        case .tcp(true, let port):
            var addr = sockaddr_in6()
            #if canImport(Darwin)
            addr.sin6_len = UInt8(MemoryLayout.size(ofValue: addr))
            #endif
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            withUnsafeMutableBytes(of: &addr.sin6_addr) { $0[15] = 1 }
            try bindAddress(&addr)
            let local = withUnsafeBytes(of: addr.sin6_addr) { bytes in
                bytes.count == 16 && bytes[15] == 1 && bytes.prefix(15).allSatisfy { $0 == 0 }
            }
            guard addr.sin6_family == sa_family_t(AF_INET6), local else {
                throw InspectionFailure("bound IPv6 inspect socket is not on ::1")
            }
            return .tcp(ipv6: true, port: UInt16(bigEndian: addr.sin6_port))
        case .abstract(let name):
            #if os(Android) || os(Linux)
            guard try MobileInspectionEndpoint(endpoint.display) == endpoint else {
                throw InspectionFailure("invalid abstract socket name")
            }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let offset = MemoryLayout<sockaddr_un>.size - MemoryLayout.size(ofValue: addr.sun_path)
            withUnsafeMutableBytes(of: &addr.sun_path) { bytes in
                bytes.dropFirst().copyBytes(from: name.utf8)
            }
            // The leading NUL is part of the kernel name. Trailing NULs are not.
            try bindAddress(&addr, size: offset + 1 + name.utf8.count)
            return endpoint
            #else
            throw InspectionFailure("localabstract: sockets require Android or Linux. Use 127.0.0.1:<port> on iOS.")
            #endif
        }
    }

    private static func socketFD(_ family: Int32 = AF_UNIX) throws -> Int32 {
        #if os(Linux)
        let fd = socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(family, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw InspectionFailure.diagnostic("failed to open inspect socket (errno \(errno))") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    private static func identity(at path: String) throws -> Identity? {
        var info = stat()
        if lstat(path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw InspectionFailure.diagnostic("failed to inspect socket path \(path) (errno \(errno))")
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else {
            throw InspectionFailure.diagnostic("--inspect-socket refuses to overwrite existing non-socket path \(path)")
        }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }

    private static func removeOwnedSocket(at path: String, identity: Identity) {
        if (try? Self.identity(at: path)) == identity { _ = unlink(path) }
    }

    /// On Linux open the parent and use a short procfs alias. Other long
    /// paths are bound through a private alias of the parent, never chdir.
    private static func withPath(_ path: String, _ action: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        let limit = MemoryLayout.size(ofValue: address.sun_path) - 1
        func perform(_ name: String) throws {
            guard name.utf8.count <= limit else { throw InspectionFailure("Unix inspect socket filename too long") }
            address.sun_family = sa_family_t(AF_UNIX)
            #if canImport(Darwin)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            #endif
            withUnsafeMutableBytes(of: &address.sun_path) { bytes in bytes.copyBytes(from: name.utf8) }
            try withUnsafePointer(to: &address) { ptr in
                try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    try action($0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        if path.utf8.count <= limit { return try perform(path) }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let parent = url.deletingLastPathComponent().path
        #if os(Linux)
        let fd = open(parent, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        if fd >= 0 {
            defer { _ = close(fd) }
            let proc = "/proc/self/fd/\(fd)"
            let link = proc + "/" + url.lastPathComponent
            if link.utf8.count <= limit && access(proc, F_OK) == 0 { return try perform(link) }
        }
        #endif
        let temporary = "/tmp/rune-inspect-\(UUID().uuidString)"
        guard mkdir(temporary, mode_t(0o700)) == 0 else { throw InspectionFailure("cannot create private Unix socket alias") }
        defer { _ = rmdir(temporary) }
        let link = temporary + "/d"
        guard symlink(parent, link) == 0 else { throw InspectionFailure("cannot alias inspect socket parent") }
        defer { _ = unlink(link) }
        try perform(link + "/" + url.lastPathComponent)
    }

    func shutdown() {
        state.lock()
        stopped = true
        let deadline = Date().addingTimeInterval(2)
        while !finished && state.wait(until: deadline) {}
        state.unlock()
        if let identity { Self.removeOwnedSocket(at: path, identity: identity) }
    }

    private func acceptLoop() {
        Thread.current.name = "rune-inspect"
        defer {
            _ = close(descriptor)
            state.lock()
            finished = true
            state.broadcast()
            state.unlock()
        }
        var source = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while !state.withLock({ stopped }) && !mailbox.stopped {
            let n = poll(&source, 1, 100)
            if n < 0 && errno != EINTR { return }
            guard n > 0 else { continue }
            let fd = accept(descriptor, nil, nil)
            if fd < 0 {
                if errno == EAGAIN || errno == EINTR || errno == EWOULDBLOCK { continue }
                return
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, 0)
            #if canImport(Darwin)
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
            #endif
            if case .tcp = boundEndpoint {
                var noDelay: Int32 = 1
                _ = setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
            }
            var deadline = timeval(tv_sec: 5, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size))
            guard let client = mailbox.connected() else {
                InspectionConnection.reject { try Self.write(fd, $0) }
                _ = close(fd)
                continue
            }
            Thread.detachNewThread { [mailbox] in
                Thread.current.name = "rune-inspect-io"
                defer { _ = close(fd) }
                InspectionConnection.serve(mailbox: mailbox, client: client, read: { bytes in
                    var source = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&source, 1, 500)
                    if ready == 0 || (ready < 0 && errno == EINTR) { return -1 }
                    guard ready > 0 else { return 0 }
                    let n = recv(fd, bytes.baseAddress, bytes.count, 0)
                    if n < 0 && errno != EINTR && errno != EAGAIN { return 0 }
                    return n
                }, write: { try Self.write(fd, $0) })
            }
        }
    }

    private static func write(_ fd: Int32, _ line: Data) throws {
        #if os(Linux) || os(Android)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        try line.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let sent = send(fd, base.advanced(by: raw.count - remaining), remaining, flags)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { throw InspectionFailure("failed to write inspector reply") }
                remaining -= sent
            }
        }
    }
}
#endif
