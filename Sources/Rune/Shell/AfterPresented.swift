/// The display result for a one-shot presentation callback. A successful
/// clockless presentation is distinguishable from a discarded surface.
public enum PresentedOutcome: Equatable, Sendable {
    case presented(Double?)
    case discarded

    public var isPresented: Bool { if case .presented = self { true } else { false } }
    public var isDiscarded: Bool { !isPresented }
    public var presentedAt: Double? {
        if case .presented(let time) = self { time } else { nil }
    }
}

typealias AfterPresentedCallback = (inout StateAccess, PresentedOutcome, inout Tx) -> Void

/// Copies of a transaction share the one-shot callback slot. Only the first
/// runtime that latches it obtains the callback.
final class AfterPresentedRequest {
    static let key = "rune.afterPresented"
    private var callback: AfterPresentedCallback?

    init(_ callback: @escaping AfterPresentedCallback) { self.callback = callback }

    func take() -> AfterPresentedCallback? {
        defer { callback = nil }
        return callback
    }
}

extension Tx {
    /// Invoke the callback once the frame produced by this transaction
    /// reaches the screen, or report `.discarded` when its surface is lost.
    public mutating func afterPresented<State>(
        _ callback: @escaping (inout State, PresentedOutcome, inout Tx) -> Void
    ) {
        afterPresentedErased { access, outcome, tx in
            access.cast(State.self) { callback(&$0, outcome, &tx) }
        }
    }

    public mutating func afterPresentedErased(
        _ callback: @escaping (inout StateAccess, PresentedOutcome, inout Tx) -> Void
    ) {
        var requests = (runtimeActions[AfterPresentedRequest.key] as? [AfterPresentedRequest]) ?? []
        requests.append(AfterPresentedRequest(callback))
        runtimeActions[AfterPresentedRequest.key] = requests
    }

    var hasAfterPresentedRequest: Bool { runtimeActions[AfterPresentedRequest.key] != nil }
}

final class AfterPresentedQueue {
    typealias Answer = (id: UInt64, outcome: PresentedOutcome)
    private(set) var pending: [UInt64] = []
    private(set) var callbacks: [(id: UInt64, body: AfterPresentedCallback)] = []
    private(set) var answers: [Answer] = []

    var hasPending: Bool { !pending.isEmpty }
    var hasAnswers: Bool { !answers.isEmpty }
    var isEmpty: Bool { callbacks.isEmpty }

    func enqueue(_ request: AfterPresentedRequest) {
        guard let callback = request.take() else { return }
        let nextID = HostCallbackID.next()
        pending.append(nextID)
        callbacks.append((nextID, callback))
    }

    func takePending() -> [UInt64] {
        defer { pending = [] }
        return pending
    }

    func answer(_ id: UInt64, _ outcome: PresentedOutcome) {
        guard callbacks.contains(where: { $0.id == id }), !answers.contains(where: { $0.id == id }) else { return }
        answers.append((id, outcome))
    }

    func takeAnswers() -> [Answer] {
        defer { answers = [] }
        return answers
    }

    func takeCallback(_ id: UInt64) -> AfterPresentedCallback? {
        guard let index = callbacks.firstIndex(where: { $0.id == id }) else { return nil }
        return callbacks.remove(at: index).body
    }

    func cancelUnanswered() {
        pending.removeAll()
        for (id, _) in callbacks where !answers.contains(where: { $0.id == id }) {
            answers.append((id, .discarded))
        }
    }
}

extension Runtime {
    /// Host-only state is allocated on the first request.
    var hasPendingAfterPresented: Bool { afterPresentedQueue?.hasPending == true }
    var hasAfterPresentedAnswers: Bool { afterPresentedQueue?.hasAnswers == true }

    @discardableResult
    func latchAfterPresented(_ tx: Tx) -> Bool {
        guard let requests = tx.runtimeActions[AfterPresentedRequest.key] as? [AfterPresentedRequest] else {
            return false
        }
        let queue = afterPresentedQueue ?? AfterPresentedQueue()
        for request in requests { queue.enqueue(request) }
        if !queue.isEmpty { afterPresentedQueue = queue }
        return queue.hasPending
    }

    func takeAfterPresented() -> [UInt64] { afterPresentedQueue?.takePending() ?? [] }

    func answerAfterPresented(_ id: UInt64, _ outcome: PresentedOutcome) {
        afterPresentedQueue?.answer(id, outcome)
    }

    /// Called after submission on surfaces without a reliable scanout clock.
    func submittedWithoutClock(presentsAt: Double? = nil, frameSeq: UInt64? = nil) {
        if presentBridge != nil {
            noteRetainedFrameEncoded(frameSeq: frameSeq, drawableSeq: nil, presentsAt: presentsAt,
                                     includeFrameSeqWithoutDrawable: frameSeq != nil)
        }
        guard hasPendingAfterPresented else { return }
        for id in takeAfterPresented() { answerAfterPresented(id, .presented(nil)) }
    }

    @discardableResult
    func deliverAfterPresented(_ id: UInt64, _ outcome: PresentedOutcome, at now: Double? = nil) -> Bool {
        guard let queue = afterPresentedQueue, let callback = queue.takeCallback(id) else { return false }
        if queue.isEmpty { afterPresentedQueue = nil }
        update(at: now) { state, tx in
            StateAccess.one(&state) { access in callback(&access, outcome, &tx) }
        }
        return true
    }

    func deliverAfterPresentedAnswers(at now: Double) {
        guard let queue = afterPresentedQueue, queue.hasAnswers else { return }
        for answer in queue.takeAnswers() { deliverAfterPresented(answer.id, answer.outcome, at: now) }
    }

    /// Drain callbacks while state is still available. A callback may ask
    /// again during teardown, so cap the number of individual invocations.
    func cancelAfterPresented() {
        var remaining = 64
        while remaining > 0, let queue = afterPresentedQueue, !queue.isEmpty {
            queue.cancelUnanswered()
            for answer in queue.takeAnswers() {
                deliverAfterPresented(answer.id, answer.outcome)
                remaining -= 1
                if remaining == 0 { break }
            }
        }
        afterPresentedQueue = nil
    }
}
