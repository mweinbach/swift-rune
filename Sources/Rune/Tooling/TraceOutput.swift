// crates/rune/src/tooling/trace.rs::TraceOut
#if !os(WASI) && canImport(Dispatch)
import Dispatch
import Foundation

/// Submission enqueues whole lines without taking a file lock or waiting on
/// the previous write. Flush and close are the only disk barriers. Tasks retain
/// the sink separately, so dropping the output can always wait for the queue.
final class TraceOutput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "rune.trace.output", qos: .utility)
    private let sink: Sink

    // Accessed only from queue, including the final close.
    private final class Sink: @unchecked Sendable {
        let write: @Sendable (Data) throws -> Void
        let close: @Sendable () throws -> Void
        var failure: Error?
        var closed = false
        var pending = Data()

        init(write: @escaping @Sendable (Data) throws -> Void,
             close: @escaping @Sendable () throws -> Void) {
            self.write = write
            self.close = close
        }

        func append(_ bytes: Data) {
            guard failure == nil, !closed, !bytes.isEmpty else { return }
            pending.append(bytes)
            if pending.last == 0x0a { send() }
        }

        func send() {
            guard !pending.isEmpty else { return }
            do { try write(pending) }
            catch { failure = error }
            pending.removeAll(keepingCapacity: false)
        }
    }

    convenience init(path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: path) {
            try Data().write(to: url)
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        self.init(write: { try handle.write(contentsOf: $0) }, close: { try handle.close() })
    }

    init(write: @escaping @Sendable (Data) throws -> Void,
         close: @escaping @Sendable () throws -> Void = {}) {
        sink = Sink(write: write, close: close)
    }

    func write(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        queue.async { [sink] in
            for line in lines {
                var payload = Data(line.utf8)
                payload.append(0x0a)
                sink.append(payload)
            }
        }
    }

    func writeFragment(_ bytes: Data) {
        queue.async { [sink] in sink.append(bytes) }
    }

    func flush() throws {
        try queue.sync { [sink] in
            sink.send()
            if let failure = sink.failure { throw failure }
        }
    }

    func finish() throws {
        try queue.sync { [sink] in
            if !sink.closed {
                sink.send()
                sink.closed = true
                do { try sink.close() }
                catch { if sink.failure == nil { sink.failure = error } }
            }
            if let failure = sink.failure { throw failure }
        }
    }

    deinit { try? finish() }
}
#endif
