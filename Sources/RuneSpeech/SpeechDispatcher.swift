#if os(Linux)
import Foundation
import Glibc
import Dispatch

/// One nonblocking socket. Its serial owner processes notifications interleaved
/// with replies, including a message id and its first boundary in the same read.
final class SpeechDispatcher {
    let fd: Int32
    private var parser = SSIP.Parser()
    private var line: [UInt8] = []
    private var readBuffer = [UInt8](repeating: 0, count: 8192)
    private(set) var active: (message: UInt64, id: UtteranceID)?
    private let emit: (SpeechEvent) -> Void

    init(fd: Int32, emit: @escaping (SpeechEvent) -> Void) {
        self.fd = fd
        self.emit = emit
    }

    static func open(_ endpoint: SSIP.Endpoint) -> Int32? {
        let stream = Int32(SOCK_STREAM.rawValue)
        let flags = stream | Int32(SOCK_NONBLOCK.rawValue | SOCK_CLOEXEC.rawValue)
        func connected(_ family: Int32, _ address: UnsafePointer<sockaddr>, _ size: socklen_t) -> Int32? {
            let fd = socket(family, flags, 0)
            guard fd >= 0 else { return nil }
            if Glibc.connect(fd, address, size) == 0 { return fd }
            if errno == EINPROGRESS, wait(fd, Int16(POLLOUT), until: .now() + .seconds(2)) {
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0 { return fd }
            }
            close(fd)
            return nil
        }
        switch endpoint {
        case .unix(let path):
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            guard !path.utf8.contains(0), path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
                return nil
            }
            withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
            return withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connected(AF_UNIX, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        case .tcp(let host, let port):
            var hints = addrinfo()
            hints.ai_socktype = stream
            var addresses: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &addresses) == 0 else { return nil }
            defer { freeaddrinfo(addresses) }
            var candidate = addresses
            while let item = candidate?.pointee {
                if let fd = connected(item.ai_family, item.ai_addr, item.ai_addrlen) { return fd }
                candidate = item.ai_next
            }
            return nil
        }
    }

    private static func wait(_ fd: Int32, _ events: Int16, until deadline: DispatchTime) -> Bool {
        var entry = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline.uptimeNanoseconds > now else { return false }
            let ms = Int32(clamping: (deadline.uptimeNanoseconds - now) / 1_000_000 + 1)
            let result = poll(&entry, 1, ms)
            if result < 0 && errno == EINTR { continue }
            return result > 0 && entry.revents & events != 0
        }
    }

    private func write(_ bytes: [UInt8], until deadline: DispatchTime) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let address = buffer.baseAddress else { return }
            var written = 0
            while written < bytes.count {
                let count = send(fd, address + written, bytes.count - written, Int32(MSG_NOSIGNAL))
                if count > 0 {
                    written += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else if count < 0 && errno == EAGAIN && Self.wait(fd, Int16(POLLOUT), until: deadline) {
                    continue
                } else {
                    throw SpeechError.backend("SSIP write failed")
                }
            }
        }
    }

    /// Reads at most one buffer so command handling cannot starve behind events.
    @discardableResult func read(assigning queued: UtteranceID? = nil) throws -> SSIP.Message? {
        let count = readBuffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return nil }
        guard count > 0 else {
            throw SpeechError.unavailable("speech-dispatcher connection closed unexpectedly")
        }
        var reply: SSIP.Message?
        for byte in readBuffer.prefix(count) {
            guard byte == 10 else {
                guard line.count < MAX_UTTERANCE_BYTES else { throw SpeechError.backend("SSIP line too long") }
                line.append(byte)
                continue
            }
            let message = parser.feed(String(decoding: line, as: UTF8.self))
            line.removeAll(keepingCapacity: true)
            guard let message else { continue }
            if message.isEvent {
                if let active, message.id == active.message, let event = message.event(for: active.id) {
                    if message.code == 702 || message.code == 703 { self.active = nil }
                    emit(event)
                }
            } else {
                if message.code == 225, let queued, let id = message.id { active = (id, queued) }
                reply = message
            }
        }
        return reply
    }

    @discardableResult
    func request(_ command: String, assigning queued: UtteranceID? = nil) throws -> SSIP.Message {
        let deadline: DispatchTime = .now() + .seconds(2)
        try write(Array((queued == nil ? command + "\r\n" : command).utf8), until: deadline)
        while Self.wait(fd, Int16(POLLIN), until: deadline) {
            if let reply = try read(assigning: queued) { return reply }
        }
        throw SpeechError.backend("SSIP reply timed out")
    }
}
#endif
