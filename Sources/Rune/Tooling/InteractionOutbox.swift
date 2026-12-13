import Foundation
import RunePerf
#if canImport(Dispatch) && !os(WASI)
import Dispatch
#endif

/// Immutable timing records cross the UI thread boundary. Symbol lookup, JSON
/// encoding and delivery to the local OTLP collector all happen on one queue.
internal final class InteractionOutbox: @unchecked Sendable {
    enum Message: Sendable {
        case slow(SlowInteractionReport)
        case frame(SlowFrameReport)
        case rollup([InteractionRollup.Roll], from: UInt64, to: UInt64)
    }

    #if canImport(Dispatch) && !os(WASI)
    private static let process: InteractionOutbox? = {
        guard let destination = InteractionGate.collector else { return nil }
        let environment = ProcessInfo.processInfo.environment
        let requested = environment["OTEL_SERVICE_NAME"]
        let executable = Bundle.main.executableURL?.deletingPathExtension().lastPathComponent
        let service = [requested, executable].compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "rune-app"
        return InteractionOutbox(serviceName: service) { body in destination.post(body) }
    }()

    private let queue = DispatchQueue(label: "rune-interactions", qos: .utility)
    private let serviceName: String
    private let post: @Sendable (String) -> Void
    // Accessed exclusively on queue.
    private let symbols = InteractionSymbolCache()
    private var batch: [Message] = []
    private var sequence: UInt64 = 0

    init(serviceName: String, post: @escaping @Sendable (String) -> Void) {
        self.serviceName = serviceName
        self.post = post
    }

    func enqueue(_ message: Message) {
        queue.async { [self] in
            batch.append(message)
            guard batch.count == 1 else { return }
            sequence &+= 1
            let ticket = sequence
            queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [self] in
                if sequence == ticket { drain() }
            }
        }
    }

    private func drain() {
        guard !batch.isEmpty else { return }
        defer { batch.removeAll(keepingCapacity: true) }
        var spans: [[String: Any]] = []
        func resolve(_ stack: InteractionRawStack) -> [InteractionStackFrame] {
            InteractionThreadSamplerTarget.resolveFrames(for: stack, cache: symbols)
        }
        for message in batch {
            switch message {
            case .slow(let report):
                spans.append(contentsOf: InteractionExporter.slowSpans(report, resolver: resolve))
            case .frame(let report):
                spans.append(InteractionExporter.frameSpan(report, resolver: resolve))
            case .rollup(let rolls, let from, let to):
                for roll in rolls {
                    spans.append(InteractionExporter.rollSpan(roll, fromNs: from, toNs: to))
                }
            }
        }
        guard !spans.isEmpty,
              let body = try? InteractionExporter.encodeOTLPBody(serviceName: serviceName, spans: spans)
        else { return }
        post(body)
    }

    /// Bound shutdown even when the local receiver stalls.
    @discardableResult
    func finishBatch(timeout: DispatchTimeInterval = .seconds(1)) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            drain()
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success
    }
    #endif

    static func send(_ message: Message) {
        #if canImport(Dispatch) && !os(WASI)
        guard InteractionGate.forceOnForTesting == nil, InteractionGate.isOn else { return }
        process?.enqueue(message)
        #endif
    }

    static func flush() {
        #if canImport(Dispatch) && !os(WASI)
        guard InteractionGate.forceOnForTesting == nil, InteractionGate.isOn else { return }
        process?.finishBatch()
        #endif
    }
}
