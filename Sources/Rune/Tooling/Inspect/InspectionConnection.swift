#if !os(WASI)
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

enum InspectionConnection {
    typealias Read = (UnsafeMutableRawBufferPointer) throws -> Int
    typealias Write = (Data) throws -> Void
    static let partialLineTimeout = 5.0
    static let idleTimeout = 60.0

    static func reject(_ write: Write) {
        let message = "too many concurrent inspect clients (limit \(RuneInspectionProtocol.maxClients))"
        try? write(InspectionWire.failure(id: .null, code: .overloaded, message: message))
    }

    /// Transport readers report -1 on a timeout, 0 on EOF, or the number of
    /// available bytes. Process a final unterminated line on clean EOF.
    static func serve(mailbox: InspectionMailbox, client: UInt64, read: Read, write: Write) {
        defer { mailbox.disconnected(client) }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var line = Data()
        var idleSince = ProcessInfo.processInfo.systemUptime
        var started: Double?
        let limit = RuneInspectionProtocol.maxRequestBytes

        func process() throws {
            if line.last == 13 { line.removeLast() }
            switch InspectionParseResult.parse(line) {
            case .ignored: break
            case .reply(let bytes): try write(bytes)
            case .request(let request):
                if let response = mailbox.submit(request, from: client) { try write(response.wait()) }
            }
            line.removeAll(keepingCapacity: line.count < 65_536)
            idleSince = ProcessInfo.processInfo.systemUptime
            started = nil
        }
        do {
            while !mailbox.stopped {
                let n = try buffer.withUnsafeMutableBytes(read)
                if n == 0 {
                    if !line.isEmpty { try process() }
                    break
                }
                let now = ProcessInfo.processInfo.systemUptime
                if let started, now - started >= partialLineTimeout { break }
                if n < 0 {
                    if started == nil && now - idleSince >= idleTimeout { break }
                    continue
                }
                var cursor = 0
                while cursor < n {
                    if started == nil { started = ProcessInfo.processInfo.systemUptime }
                    let end = buffer[cursor..<n].firstIndex(of: 10) ?? n
                    let count = line.count + end - cursor
                    let cr = end > cursor ? buffer[end - 1] == 13 : line.last == 13
                    guard count <= limit || (count == limit + 1 && cr) else {
                        try write(InspectionWire.failure(id: .null, code: .invalidRequest,
                                                         message: "request exceeds \(limit)-byte limit"))
                        return
                    }
                    line.append(contentsOf: buffer[cursor..<end])
                    if end < n { try process() }
                    cursor = end + 1
                }
            }
        } catch {
            // Connection teardown is local to this worker.
        }
    }

    static func startStandardInput(mailbox: InspectionMailbox) {
        guard let client = mailbox.connected() else { return }
        Thread.detachNewThread {
            Thread.current.name = "rune-inspect-stdin"
            serve(mailbox: mailbox, client: client, read: { buffer in
                #if os(Windows)
                guard let block = try FileHandle.standardInput.read(upToCount: buffer.count) else { return 0 }
                buffer.copyBytes(from: block)
                return block.count
                #else
                var pollFD = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pollFD, 1, 500)
                if ready == 0 || (ready < 0 && errno == EINTR) { return -1 }
                guard ready > 0 else { return 0 }
                let count = read(STDIN_FILENO, buffer.baseAddress, buffer.count)
                if count < 0 && errno != EINTR { return 0 }
                return count
                #endif
            }, write: { data in try FileHandle.standardOutput.write(contentsOf: data) })
        }
    }
}
#endif
