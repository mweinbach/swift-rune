#if os(Windows)
import CRuneDev
import Foundation

/// Windows hosts can run mobile inspection sessions through a local TCP
/// endpoint. Ordinary Windows desktop inspection continues to use named pipes.
final class InspectionWindowsLoopback: InspectionListener, @unchecked Sendable {
    let boundEndpoint: MobileInspectionEndpoint
    private let native: OpaquePointer
    private let mailbox: InspectionMailbox
    private let state = NSCondition()
    private var stopped = false
    private var finished = false

    private final class Peer: @unchecked Sendable {
        let handle: OpaquePointer

        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { rune_dev_peer_close(handle) }

        func write(_ line: Data) throws {
            let sent = line.withUnsafeBytes { bytes -> Bool in
                guard let size = Int32(exactly: bytes.count) else { return false }
                return rune_dev_inspect_write(handle, bytes.bindMemory(to: UInt8.self).baseAddress, size) != 0
            }
            if !sent { throw InspectionFailure("failed to send inspector reply") }
        }

        func read(_ bytes: UnsafeMutableRawBufferPointer) -> Int {
            Int(rune_dev_inspect_read(handle, bytes.baseAddress, Int32(clamping: bytes.count), 500))
        }
    }

    init(endpoint: MobileInspectionEndpoint, mailbox: InspectionMailbox) throws {
        guard case let .tcp(ipv6, requested) = endpoint else {
            throw InspectionFailure("localabstract: sockets require Android or Linux. Use 127.0.0.1:<port> on Windows.")
        }
        var port = requested
        var error: Int32 = 0
        guard let handle = rune_dev_inspect_listen(ipv6 ? 1 : 0, &port, &error) else {
            throw InspectionFailure("failed to bind inspect socket \(endpoint.display) (Winsock \(error))")
        }
        boundEndpoint = .tcp(ipv6: ipv6, port: port)
        native = handle
        self.mailbox = mailbox
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    private func acceptLoop() {
        defer {
            rune_dev_control_close(native)
            state.lock()
            finished = true
            state.broadcast()
            state.unlock()
        }
        while !state.withLock({ stopped }) && !mailbox.stopped {
            guard let handle = rune_dev_inspect_accept(native, 100) else { continue }
            let peer = Peer(handle)
            guard let client = mailbox.connected() else {
                InspectionConnection.reject(peer.write)
                continue
            }
            Thread.detachNewThread { [mailbox] in
                InspectionConnection.serve(mailbox: mailbox, client: client, read: peer.read, write: peer.write)
            }
        }
    }

    func shutdown() {
        state.lock()
        stopped = true
        let deadline = Date().addingTimeInterval(2)
        while !finished && state.wait(until: deadline) {}
        state.unlock()
    }
}
#endif
