#if os(Windows)
import CRuneWin32
import Foundation

/// Blocking Win32 calls and SID-restricted security descriptors live in the
/// platform shim. Reuse the same framing, credits and queue as Unix and stdin.
final class InspectionPipeListener: InspectionListener, @unchecked Sendable {
    private let native: OpaquePointer
    private let mailbox: InspectionMailbox
    private let completion = NSCondition()
    private var finished = false

    private final class Pipe: @unchecked Sendable {
        let handle: UnsafeMutableRawPointer
        init(handle: UnsafeMutableRawPointer) { self.handle = handle }
        deinit { rune_inspect_pipe_close(handle) }

        func write(_ data: Data) throws {
            try data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count {
                    let n = rune_inspect_pipe_write(handle, base.advanced(by: offset), UInt32(min(65_536, bytes.count - offset)))
                    guard n > 0 else { throw InspectionFailure("inspector pipe write failed") }
                    offset += Int(n)
                }
            }
        }
    }

    init(path: String, mailbox: InspectionMailbox) throws {
        guard let name = RuneInspectionProtocol.localPipeName(path) else {
            throw InspectionFailure("--inspect-socket on Windows requires a local named pipe starting with \\\\.\\pipe\\")
        }
        var error: UInt32 = 0
        let result = name.withCString(encodedAs: UTF16.self) { rune_inspect_pipe_start($0, &error) }
        guard let result else { throw InspectionFailure.diagnostic("failed to create inspect named pipe \(name) (Win32 error \(error))") }
        self.native = result
        self.mailbox = mailbox
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    deinit { rune_inspect_pipe_destroy(native) }

    func shutdown() {
        rune_inspect_pipe_stop(native)
        completion.lock()
        let deadline = Date().addingTimeInterval(2)
        while !finished && completion.wait(until: deadline) {}
        completion.unlock()
    }

    private func acceptLoop() {
        Thread.current.name = "rune-inspect"
        defer {
            completion.lock()
            finished = true
            completion.broadcast()
            completion.unlock()
        }
        while !mailbox.stopped, let handle = rune_inspect_pipe_accept(native) {
            let pipe = Pipe(handle: handle)
            guard let client = mailbox.connected() else {
                InspectionConnection.reject(pipe.write)
                continue
            }
            Thread.detachNewThread { [mailbox] in
                Thread.current.name = "rune-inspect-io"
                InspectionConnection.serve(mailbox: mailbox, client: client, read: { bytes in
                    Int(rune_inspect_pipe_read(pipe.handle, bytes.baseAddress, UInt32(bytes.count)))
                }, write: pipe.write)
            }
        }
    }
}
#endif
