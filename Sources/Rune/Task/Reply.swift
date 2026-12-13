// One-shot delivery for RuneTask, including accepted jobs dropped before execution.
import Foundation

public enum ReplyError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The Swift work closure threw before producing a value.
    case panicked
    /// The executor accepted the job and then discarded it.
    case disconnected

    public var description: String {
        switch self {
        case .panicked: "background task panicked"
        case .disconnected: "background task ended without delivering a reply"
        }
    }
}

/// A single-consumer mailbox. The last handle going away discards the
/// reply and its wake callback. Submitted work is free to finish.
public final class Reply<Value: Sendable>: Sendable, CustomDebugStringConvertible {
    fileprivate let slot: ReplySlot<Value>

    fileprivate init(_ slot: ReplySlot<Value>) { self.slot = slot }

    public var isPending: Bool { slot.isPending }

    public var debugDescription: String { "Reply(pending: \(isPending))" }

    /// Returns a completed result once. Checking a pending job leaves the
    /// mailbox open, including its original wake callback.
    public func take() -> Result<Value, ReplyError>? { slot.take(close: false) }

    deinit { _ = slot.take(close: true) }
}

private final class ReplySlot<Value: Sendable>: @unchecked Sendable {
    private enum State {
        case pending
        case ready(Result<Value, ReplyError>)
        case closed
    }

    private let lock = NSLock()
    private var state: State = .pending
    private var wake: Waker?
    private var accepted = false

    init(wake: Waker?) { self.wake = wake }

    var isPending: Bool {
        lock.withLock {
            if case .pending = state { return true }
            return false
        }
    }

    func take(close: Bool) -> Result<Value, ReplyError>? {
        let (result, oldWake) = lock.withLock { () -> (Result<Value, ReplyError>?, Waker?) in
            let result: Result<Value, ReplyError>?
            switch state {
            case .ready(let value): result = value
            case .pending where !close: return (nil, nil)
            case .pending, .closed: result = nil
            }
            state = .closed
            let oldWake = wake
            wake = nil
            return (result, oldWake)
        }
        // Releasing captured values can call back into this queue.
        withExtendedLifetime(oldWake) {}
        return result
    }

    func submitted() {
        let callback = lock.withLock { () -> Waker? in
            accepted = true
            guard case .ready = state else { return nil }
            defer { wake = nil }
            return wake
        }
        callback?.wake()
    }

    func deliver(_ result: Result<Value, ReplyError>, ran: Bool) {
        let callback = lock.withLock { () -> Waker? in
            guard case .pending = state else { return nil }
            state = .ready(result)
            // A spawner can drop its copy before returning an error. Never
            // signal a disconnection until it has accepted submission.
            guard ran || accepted else { return nil }
            defer { wake = nil }
            return wake
        }
        callback?.wake()
    }
}

/// Owned only by the submitted closure. A second delivery is harmless if
/// work already ran or the receiver closed in the meantime.
private final class ReplyJob<Value: Sendable>: Sendable {
    let slot: ReplySlot<Value>
    init(_ slot: ReplySlot<Value>) { self.slot = slot }
    deinit { slot.deliver(.failure(.disconnected), ran: false) }
}

extension RuneTask {
    /// Submit a job without blocking the caller. Taking or dropping the
    /// returned handle is independent of the executor's own job lifetime.
    public static func spawnReply<Value: Sendable>(
        name: String, wake: Waker? = nil,
        work: @escaping @Sendable () throws -> Value
    ) throws -> Reply<Value> {
        try spawnReply(name: name, wake: wake, submit: { name, job in
            try spawnPooled(name: name, work: job)
        }, work: work)
    }

    internal static func spawnReply<Value: Sendable>(
        name: String, wake: Waker?,
        submit: (String, @escaping @Sendable () -> Void) throws -> Void,
        work: @escaping @Sendable () throws -> Value
    ) throws -> Reply<Value> {
        let slot = ReplySlot<Value>(wake: wake)
        try submit(name) { [job = ReplyJob(slot)] in
            do { job.slot.deliver(.success(try work()), ran: true) }
            catch { job.slot.deliver(.failure(.panicked), ran: true) }
        }
        slot.submitted()
        return Reply(slot)
    }
}
