#if !os(WASI)
import Dispatch
import Foundation

/// Capture requests hold a credit from acceptance through readback. A
/// second bound protects the worker if encoding falls behind presentation.
final class InspectionWriter: @unchecked Sendable {
    private let worker = DispatchQueue(label: "rune.inspect.writer", qos: .utility)
    private let lock = NSLock()
    private var pending = 0
    private var queued = 0
    private var closed = false

    private func submit(window: String, frame: UInt64, reply: InspectionReply,
                        write: @escaping @Sendable () throws -> InspectionObject) {
        let status: InspectionErrorCode? = lock.withLock {
            if closed { return .shutdown }
            if queued >= 32 { return .overloaded }
            queued += 1
            worker.async { [self] in
                defer { lock.withLock { queued -= 1 } }
                do { reply.success(try write()) }
                catch {
                    reply.failure(.capture, error.localizedDescription, data: ["window": window, "frame": frame])
                }
            }
            return nil
        }
        if let status {
            reply.failure(status, status == .shutdown ? "capture writer shut down" : "inspector writer queue is full",
                          data: ["window": window, "frame": frame])
        }
    }

    func snap(_ window: InspectionWindow, path: String, rect: InspectionRect?, reply: InspectionReply) {
        let limit = RuneInspectionProtocol.maxPendingSnaps
        let accepted = lock.withLock {
            guard !closed, pending < limit else { return false }
            pending += 1
            return true
        }
        guard accepted else {
            reply.failure(.overloaded, "too many pending snapshot captures (limit \(limit))", data: window.metadata)
            return
        }
        let key = window.key, before = window.frame
        window.requestCapture(rect: rect) { [self] result in
            defer { lock.withLock { pending -= 1 } }
            switch result {
            case let .failure(reason):
                reply.failure(.capture, reason.description, data: ["window": key, "frame": before])
            case let .success(pixels):
                let frame = before &+ 1
                submit(window: key, frame: frame, reply: reply) {
                    let output = try InspectionOutput(path, method: "snap")
                    try output.check()
                    guard let png = pixels.toPNG() else { throw InspectionFailure("failed to encode captured frame as PNG") }
                    try output.write(png)
                    return ["frame": frame, "window": key, "path": path, "width": pixels.width,
                            "height": pixels.height, "scale": pixels.scale, "bytes": png.count]
                }
            }
        }
    }

    func save(_ window: InspectionWindow, path: String, options: Runecap.Options, reply: InspectionReply) {
        let key = window.key, frame = window.frame, revision = window.target.inspectRevision
        let snapshot = window.target.inspectCapture(window, options: options)
        submit(window: key, frame: frame, reply: reply) {
            let output = try InspectionOutput(path, method: "capture.save")
            try output.check()
            var capture = snapshot
            let bytes = try capture.encode(maxBytes: options.maxBytes)
            try output.write(Data(bytes))
            return [
                "frame": frame, "revision": revision, "window": key, "path": path, "bytes": bytes.count,
                "truncated": capture.truncation.truncated, "truncationReasons": capture.truncation.reasons.map(\.rawValue),
                "retainedFrames": capture.coverage.retainedFrames, "droppedFrames": capture.coverage.droppedOldestFrames,
                "privacyMode": capture.privacy.mode, "exactReplaySupported": false,
            ]
        }
    }

    func shutdown() {
        lock.withLock { closed = true }
        worker.sync {}
    }
}
#endif
