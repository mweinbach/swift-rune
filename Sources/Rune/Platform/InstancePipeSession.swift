// crates/rune/src/open_url/instance/session.rs
//
// A Windows named pipe serves a single launch at a time. The transport
// supplies bytes, EOF, clocks and cancellations. Decoding and admission
// therefore have the same tests on Unix and Windows.
struct InstancePipeSession {
    typealias Message = InstanceFrame.DecodedMessage
    static let readChunk = 4096
    static let magicV1 = Array("rune-instance 1\0".utf8)
    static let maxV1Wire = magicV1.count + SingleInstance.maxMessageBytes
    static let cancelled: UInt32 = 995 // ERROR_OPERATION_ABORTED

    enum Event {
        case connected(now: Double)
        case connectFailed
        case read(AttemptToken, [UInt8])
        case eof(AttemptToken)
        case failed(AttemptToken, UInt32)
        case held(now: Double, stopping: Bool, quitting: Bool)
        case wrote(AttemptToken, Int)
        case drained(AttemptToken, Int)
        case stopped
    }

    enum Effect: Equatable {
        case connect
        case read(AttemptToken, want: Int, deadline: Double)
        case hold
        case write(AttemptToken, byte: UInt8, deadline: Double, cancellable: Bool)
        case drain(AttemptToken, deadline: Double, cancellable: Bool)
        case answerFailed(phase: String, code: UInt32)
        case deliver(Message)
        case disconnect
        case close
    }

    private enum Phase {
        case connecting
        case reading(AttemptToken, deadline: Double)
        case holding(Message, answers: Bool)
        case writing(AttemptToken, Reply)
        case draining(AttemptToken, Reply)
        case stopped
    }

    private struct Reply {
        let message: Message
        let deadline: Double
        let cancellable: Bool
        let quitting: Bool
    }

    private let timeout: Double
    private var sequence = Seq()
    private var phase: Phase = .connecting
    private var message: [UInt8] = []
    private var frameEnd: Int?

    init(timeout: Double = 1) { self.timeout = timeout }

    private mutating func finish(stopping: Bool = false) -> [Effect] {
        message = []
        frameEnd = nil
        phase = stopping ? .stopped : .connecting
        return [.disconnect, stopping ? .close : .connect]
    }

    private mutating func failure(_ phase: String, _ code: UInt32, stopping: Bool) -> [Effect] {
        [.answerFailed(phase: phase, code: code)] + finish(stopping: stopping)
    }

    private func read(_ attempt: AttemptToken, _ deadline: Double) -> Effect {
        // V1 ends at EOF. At the exact limit request one byte to distinguish
        // an oversized message from EOF without retaining another chunk.
        let remaining = (frameEnd ?? Self.maxV1Wire + 1) - message.count
        return .read(attempt, want: min(Self.readChunk, remaining), deadline: deadline)
    }

    private mutating func append(_ bytes: [UInt8], attempt: AttemptToken, deadline: Double) -> [Effect] {
        guard bytes.count <= (frameEnd ?? Self.maxV1Wire) - message.count else { return finish() }
        message.append(contentsOf: bytes)
        if frameEnd == nil {
            let prefix = message.prefix(InstanceFrame.magicLen)
            let framed = InstanceFrame.magicV2.starts(with: prefix) || InstanceFrame.magicV3.starts(with: prefix)
            guard framed || Self.magicV1.starts(with: prefix) else { return finish() }
            if framed && message.count >= InstanceFrame.headLen {
                let length = InstanceFrame.readLE(message, at: InstanceFrame.magicLen)
                guard length <= SingleInstance.maxMessageBytes else { return finish() }
                frameEnd = InstanceFrame.headLen + Int(length)
            }
        }
        if let frameEnd, message.count >= frameEnd {
            guard let decoded = InstanceFrame.decode(packet: message) else { return finish() }
            phase = .holding(decoded, answers: true)
            message = []
            return [.hold]
        }
        return [read(attempt, deadline)]
    }

    /// Stale I/O completions cannot answer or deliver another connection's
    /// message. Slow partial reads share one deadline from connection time.
    mutating func step(_ event: Event) -> [Effect] {
        switch (phase, event) {
        case let (.connecting, .connected(now)):
            let attempt = sequence.nextAttempt()
            let deadline = now + timeout
            phase = .reading(attempt, deadline: deadline)
            return [read(attempt, deadline)]
        case (.connecting, .connectFailed): return [.connect]
        case (.connecting, .stopped):
            phase = .stopped
            return [.close]
        case let (.reading(attempt, deadline), .read(id, bytes)) where attempt == id:
            return append(bytes, attempt: attempt, deadline: deadline)
        case let (.reading(attempt, _), .eof(id)) where attempt == id:
            guard frameEnd == nil, message.starts(with: Self.magicV1),
                  let decoded = InstanceFrame.decodeV2(Array(message.dropFirst(Self.magicV1.count)))
            else { return finish() }
            phase = .holding(decoded, answers: false)
            message = []
            return [.hold]
        case let (.reading(attempt, _), .failed(id, _)) where attempt == id:
            return finish()
        case (.reading, .stopped):
            return finish(stopping: true)
        case let (.holding(message, answers), .held(now, stopping, quitting)):
            guard answers else { return [.deliver(message)] + finish(stopping: stopping) }
            let attempt = sequence.nextAttempt()
            let reply = Reply(message: message, deadline: now + (stopping ? min(0.05, timeout) : timeout),
                              cancellable: !stopping, quitting: stopping || quitting)
            phase = .writing(attempt, reply)
            return [.write(attempt, byte: reply.quitting ? SingleInstance.quittingByte : SingleInstance.acceptedByte,
                           deadline: reply.deadline, cancellable: reply.cancellable)]
        case let (.writing(attempt, reply), .wrote(id, count)) where attempt == id:
            guard count == 1 else { return failure("write", 0, stopping: !reply.cancellable) }
            phase = .draining(attempt, reply)
            return [.drain(id, deadline: reply.deadline, cancellable: reply.cancellable)]
        case let (.writing(attempt, reply), .failed(id, code)) where attempt == id:
            return failure("write", code, stopping: !reply.cancellable)
        case let (.writing(_, reply), .stopped) where reply.cancellable:
            return failure("write", Self.cancelled, stopping: true)
        case let (.draining(attempt, reply), .eof(id)) where attempt == id:
            // Disconnecting the pipe before the client read the answer can
            // discard it and cause another process to act on the same launch.
            let effects: [Effect] = reply.quitting ? [] : [.deliver(reply.message)]
            return effects + finish(stopping: !reply.cancellable)
        case let (.draining(attempt, reply), .drained(id, count)) where attempt == id:
            guard count == 0 else { return failure("flush", 0, stopping: !reply.cancellable) }
            return [.drain(id, deadline: reply.deadline, cancellable: reply.cancellable)]
        case let (.draining(attempt, reply), .failed(id, code)) where attempt == id:
            return failure("flush", code, stopping: !reply.cancellable)
        case let (.draining(_, reply), .stopped) where reply.cancellable:
            return failure("flush", Self.cancelled, stopping: true)
        default: return []
        }
    }
}
