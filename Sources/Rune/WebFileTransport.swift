import Foundation

/// File reads cannot block the browser's JS thread. Swift queues operations
/// for the host to drain after event handling and frames. Each completion
/// resumes one waiting task, even when replies arrive out of order.
final class WebFileTransport: @unchecked Sendable {
    static let shared = WebFileTransport()

    enum Operation: UInt32 { case read = 1, write = 2, release = 3, readRange = 4 }

    struct Request: Sendable {
        let operation: Operation
        let file: UInt32
        let ticket: UInt32
        let limit: Int
        let payload: Data

        var packet: Data {
            var bytes = Data(capacity: 16 + payload.count)
            for word in [operation.rawValue, file, ticket, UInt32(limit)] {
                withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
            }
            bytes.append(payload)
            return bytes
        }
    }

    private struct Pending {
        let limit: Int
        let task: CheckedContinuation<Data, any Error>
    }

    private let lock = NSLock()
    private var requests: [Request] = []
    private var pending: [UInt32: Pending] = [:]
    private var sequence: UInt32 = 0

    private func wakeHost() {
        #if os(WASI)
        WASIEventLoop.wakeApp()
        #endif
    }

    func read(_ file: UInt32, maxBytes: Int) async throws -> Data {
        guard maxBytes >= 0 else { throw FileDialogError("invalid file size limit") }
        return try await submit(.read, file: file, limit: min(maxBytes, Int(Int32.max)), data: Data())
    }

    /// Offsets are encoded as a separate little-endian UInt64 even on wasm32.
    /// JavaScript must be able to represent both endpoints exactly.
    static func validateRange(offset: UInt64, length: Int, maxBytes: Int) throws {
        let safe = (UInt64(1) << 53) - 1
        guard offset <= safe, length >= 0, UInt64(length) <= safe - offset else {
            throw FileDialogError("byte range is outside JavaScript's safe integer range")
        }
        guard length <= maxBytes, length <= Int(Int32.max) else {
            throw FileDialogError("file range exceeds the browser transfer limit")
        }
    }

    func readRange(_ file: UInt32, offset: UInt64, length: Int, maxBytes: Int) async throws -> Data {
        try Self.validateRange(offset: offset, length: length, maxBytes: maxBytes)
        guard length > 0 else { return Data() }
        let payload = withUnsafeBytes(of: offset.littleEndian) { Data($0) }
        return try await submit(.readRange, file: file, limit: length, data: payload)
    }

    func write(_ file: UInt32, data: Data) async throws {
        guard data.count <= Int(Int32.max) - 16 else { throw FileDialogError("file exceeds the browser transfer limit") }
        _ = try await submit(.write, file: file, limit: 0, data: data)
    }

    private func submit(_ operation: Operation, file: UInt32, limit: Int, data: Data) async throws -> Data {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { task in
            lock.withLock {
                repeat { sequence &+= 1 } while sequence == 0 || pending[sequence] != nil
                pending[sequence] = Pending(limit: limit, task: task)
                requests.append(Request(operation: operation, file: file, ticket: sequence, limit: limit, payload: data))
            }
            wakeHost()
        }
    }

    func release(_ file: UInt32) {
        lock.withLock {
            requests.append(Request(operation: .release, file: file, ticket: 0, limit: 0, payload: Data()))
        }
        wakeHost()
    }

    var canStart: Bool { lock.withLock { !requests.isEmpty } }

    func next() -> Request? {
        lock.withLock { requests.isEmpty ? nil : requests.removeFirst() }
    }

    @discardableResult
    func finish(ticket: UInt32, ok: Bool, length: Int, read: () -> Data?) -> Bool {
        guard let waiting = lock.withLock({ pending.removeValue(forKey: ticket) }) else { return false }
        // Check the declared length before reading the shared reactor buffer.
        if ok, length >= 0, length <= waiting.limit, let data = read(), data.count == length {
            waiting.task.resume(returning: data)
        } else {
            waiting.task.resume(throwing: FileDialogError("browser file operation failed"))
        }
        wakeHost()
        return true
    }

    func reset() {
        let waiting = lock.withLock {
            let tasks = Array(pending.values)
            requests.removeAll()
            pending.removeAll()
            return tasks
        }
        for entry in waiting { entry.task.resume(throwing: CancellationError()) }
    }
}

#if os(WASI)
/// Offers exist only during a synchronous event. A claimed handle retains
/// the corresponding JS File until the last Swift reference releases it.
@MainActor @_cdecl("rune_web_file_offer")
func runeWebFileOffer(_ id: UInt32) -> Int32 {
    WebFileRegistry.shared.offerBrowser(id: id, transport: .shared) ? 1 : 0
}

@MainActor @_cdecl("rune_web_file_settle")
func runeWebFileSettle(_ id: UInt32) -> Int32 {
    WebFileRegistry.shared.settleBrowser(id: id) ? 1 : 0
}

@MainActor @_cdecl("rune_web_file_next")
func runeWebFileNext() -> Int {
    guard let request = WebFileTransport.shared.next() else { return 0 }
    let packet = request.packet
    guard let bytes = RuneWebReactor.reserve(packet.count) else {
        WebFileTransport.shared.finish(ticket: request.ticket, ok: false, length: 0) { nil }
        return 0
    }
    packet.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: packet.count)
    return packet.count
}

@MainActor @_cdecl("rune_web_file_finish")
func runeWebFileFinish(_ ticket: UInt32, _ ok: Int32, _ length: Int) {
    WebFileTransport.shared.finish(ticket: ticket, ok: ok == 1, length: length) {
        guard length > 0 else { return Data() }
        guard let buffer = RuneWebReactor.buffer, length <= RuneWebReactor.capacity else { return nil }
        return Data(bytes: buffer, count: length)
    }
}
#endif
