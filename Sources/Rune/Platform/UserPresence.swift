// crates/rune/src/{user_presence.rs,runtime/input/user_presence.rs}
import Foundation

/// A request for the operating system to verify the person at the device.
/// The application never receives credentials or biometric data.
public struct UserPresenceOptions: Equatable, Sendable {
    public var reason: String
    public var cancel: String?
    public var allowDeviceCredential: Bool

    public init(_ reason: String = "", cancel: String? = nil, allowDeviceCredential: Bool = true) {
        self.reason = reason
        self.cancel = cancel
        self.allowDeviceCredential = allowDeviceCredential
    }

    public func cancel(_ label: String) -> Self {
        var copy = self
        copy.cancel = label
        return copy
    }

    public func allowDeviceCredential(_ allow: Bool) -> Self {
        var copy = self
        copy.allowDeviceCredential = allow
        return copy
    }

    /// The negative button is reserved for device credentials when enabled.
    public var effectiveCancel: String? {
        guard !allowDeviceCredential, let label = cancel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty else { return nil }
        return label
    }

    public func validate() throws(UserPresenceError) {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .failed("user presence reason must not be empty")
        }
        guard !reason.utf8.contains(0) else {
            throw .failed("user presence reason must not contain NUL bytes")
        }
        guard cancel?.utf8.contains(0) != true else {
            throw .failed("user presence cancel label must not contain NUL bytes")
        }
        if !allowDeviceCredential, cancel != nil, effectiveCancel == nil {
            throw .failed("user presence cancel label must not be empty")
        }
    }

    public func toJSONObject() -> [String: Any] {
        var result: [String: Any] = [
            "reason": reason.trimmingCharacters(in: .whitespacesAndNewlines),
            "allowDeviceCredential": allowDeviceCredential,
        ]
        result["cancel"] = effectiveCancel
        return result
    }
}

public enum UserPresenceError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case unavailable, notEnrolled, cancelled, lockedOut
    case failed(String)

    public var description: String {
        switch self {
        case .unavailable: "user presence verification is unavailable"
        case .notEnrolled: "no biometric or device credential is enrolled"
        case .cancelled: "user presence verification was cancelled"
        case .lockedOut: "user presence verification is locked out"
        case .failed(let message): message
        }
    }

    public var errorDescription: String? { description }

    fileprivate var traceLabel: String {
        switch self {
        case .unavailable: "unavailable"
        case .notEnrolled: "not-enrolled"
        case .cancelled: "cancel"
        case .lockedOut: "locked-out"
        case .failed: "failed"
        }
    }
}

public typealias UserPresenceResult = Result<Void, UserPresenceError>

/// The transaction can be cloned or merged before it is latched. Share ownership
/// of the callback so only the first application can start a prompt.
final class UserPresenceCall {
    typealias Answer = (inout Any, UserPresenceResult, inout Tx) -> Void
    let options: UserPresenceOptions
    private var answer: Answer?

    init(_ options: UserPresenceOptions, _ answer: @escaping Answer) {
        self.options = options
        self.answer = answer
    }

    func take() -> Answer? {
        defer { answer = nil }
        return answer
    }
}

extension Tx {
    static let userPresenceKey = "platform.userPresence"
    var userPresenceCalls: [UserPresenceCall] {
        get { runtimeActions[Self.userPresenceKey] as? [UserPresenceCall] ?? [] }
        set { runtimeActions[Self.userPresenceKey] = newValue }
    }

    /// Only one prompt may be open per window. All results, including errors,
    /// are delivered to the handler on the UI thread in a later transaction.
    public mutating func requestUserPresence<State>(
        _ options: UserPresenceOptions,
        _ onAnswer: @escaping (inout State, UserPresenceResult, inout Tx) -> Void
    ) {
        userPresenceCalls.append(UserPresenceCall(options) { state, result, tx in
            guard var typed = state as? State else { return }
            onAnswer(&typed, result, &tx)
            state = typed
        })
    }
}

final class UserPresenceQueue {
    struct Pending {
        let id: UInt64
        let options: UserPresenceOptions
        let callback: UserPresenceCall.Answer
        var showing = false
    }

    struct Delivery {
        let callback: UserPresenceCall.Answer
        let result: UserPresenceResult
    }

    var next: UInt64 = 0
    var pending: Pending?
    var answers: [Delivery] = []
}

extension Runtime {
    /// The open request, including one that has been presented to the user.
    public var userPresence: UserPresenceOptions? { presenceQueue?.pending?.options }

    /// Supply a result to the current prompt in a headless test.
    public func resolveUserPresence(_ result: UserPresenceResult) throws(UserPresenceError) {
        guard let id = presenceQueue?.pending?.id else {
            throw .failed("no user-presence request is open")
        }
        answerUserPresence(id, result)
    }

    public func userPresenceJSON() -> [String: Any]? { userPresence?.toJSONObject() }

    func requestUserPresence(_ call: UserPresenceCall) {
        guard let callback = call.take() else { return }
        let queue = presenceQueue ?? UserPresenceQueue()
        presenceQueue = queue
        queue.next &+= 1
        if queue.next == 0 { queue.next = 1 }
        defer { waker.wake() }
        func fail(_ event: String, _ error: UserPresenceError) {
            traceEvent("user-presence:" + event)
            queue.answers.append(.init(callback: callback, result: .failure(error)))
        }
        do { try call.options.validate() }
        catch {
            fail("invalid", error)
            return
        }
        if nativeOverlay {
            fail("overlay", .unavailable)
        } else if queue.pending != nil {
            fail("busy", .failed("a user-presence request is already open"))
        } else {
            traceEvent("user-presence:open")
            queue.pending = .init(id: queue.next, options: call.options, callback: callback)
        }
    }

    func takeUserPresence() -> (id: UInt64, options: UserPresenceOptions)? {
        guard let queue = presenceQueue, let prompt = queue.pending, !prompt.showing else { return nil }
        queue.pending?.showing = true
        return (prompt.id, prompt.options)
    }

    @discardableResult
    func answerUserPresence(_ id: UInt64, _ result: UserPresenceResult) -> Bool {
        guard let queue = presenceQueue, let prompt = queue.pending, prompt.id == id else { return false }
        queue.pending = nil
        queue.answers.append(.init(callback: prompt.callback, result: result))
        waker.wake()
        return true
    }

    @discardableResult
    func refuseUserPresence() -> Bool {
        guard let prompt = takeUserPresence() else { return false }
        return answerUserPresence(prompt.id, .failure(.unavailable))
    }

    private func deliverUserPresence(_ answer: UserPresenceQueue.Delivery, at now: Double) {
        switch answer.result {
        case .success: traceEvent("user-presence:answer:ok")
        case .failure(let error): traceEvent("user-presence:answer:" + error.traceLabel)
        }
        withErasedState({ answer.callback(&$0, answer.result, &$1) }, at: now)
    }

    func flushUserPresenceAnswers(at now: Double) {
        guard let queue = presenceQueue, !queue.answers.isEmpty else { return }
        let batch = queue.answers
        queue.answers = []
        for answer in batch { deliverUserPresence(answer, at: now) }
    }

    /// Closing a window also drains already accepted answers. A callback can
    /// request another prompt, so put a bound on work during teardown.
    func cancelUserPresence() {
        guard let queue = presenceQueue else { return }
        for _ in 0..<64 {
            if let id = queue.pending?.id { answerUserPresence(id, .failure(.cancelled)) }
            guard !queue.answers.isEmpty else { return }
            let answer = queue.answers.removeFirst()
            deliverUserPresence(answer, at: currentTime)
        }
        queue.pending = nil
        queue.answers.removeAll()
    }
}
