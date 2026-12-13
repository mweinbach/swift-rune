import Foundation

/// One clipboard read and the field that requested it. A nil target is the
/// application paste handler. Replies must be matched by ID, never by target.
public struct PasteRequest: Sendable, Hashable {
    public let id: UInt64
    public let target: String?

    public init(id: UInt64, target: String?) {
        self.id = id
        self.target = target
    }
}

/// The pending FIFO is also a barrier between a paste key and subsequent
/// editing. Out-of-order reads can finish independently, but the first unresolved
/// read owns the earliest keyboard action that is allowed to run.
internal struct PasteQueue {
    static let maxPendingPastes = 16
    static let maxBufferedActions = 64
    static let waitTimeout = 0.5

    enum InputKind {
        case press, modifier, paste, release, edit

        static func key(_ event: KeyEvent, platform: KeyPlatform) -> Self {
            if event.editCommandOn(platform) == "v" { return .paste }
            if case .modifier = event.key { return .modifier }
            return .press
        }

        static func physical(_ event: PhysicalInput, fallback: KeyEvent?, platform: KeyPlatform) -> Self {
            switch event {
            case .focusLost, .modifiers: return .modifier
            case .key(let code, _, let pressed, _, _, _):
                guard pressed else { return .release }
                if let fallback { return .key(fallback, platform: platform) }
                switch code {
                case .shiftLeft, .shiftRight, .controlLeft, .controlRight, .altLeft, .altRight,
                     .superLeft, .superRight, .capsLock, .fn: return .modifier
                default: return .press
                }
            }
        }
    }

    enum Step {
        case paste(ClipboardContent, target: String?, arrival: Double?)
        case input(arrival: Double?, composition: Bool? = nil, replay: (AnyObject, Double) -> Void)
    }

    private struct Pending {
        let request: PasteRequest
        let deadline: Double
        // nil waits for a reply. .some(nil) is a completed empty or failed read.
        var reply: ClipboardContent??
        var buffered: [Step] = []
    }

    private var next: UInt64 = 0
    private var pending: [Pending] = []
    private var expired: [PasteRequest] = []
    private(set) var ready: [Step] = []
    private(set) var outbound: [PasteRequest] = []
    private(set) var bufferedCount = 0
    var pendingCount: Int { pending.count }
    var expiredCount: Int { expired.count }
    var hasPending: Bool { !pending.isEmpty }
    var hasReady: Bool { !ready.isEmpty }
    var deadline: Double? { pending.first?.deadline }

    @discardableResult
    mutating func enqueue(target: String?, now: Double) -> PasteRequest? {
        guard pending.count < Self.maxPendingPastes else { return nil }
        next &+= 1
        if next == 0 { next = 1 }
        let request = PasteRequest(id: next, target: target)
        outbound.append(request)
        pending.append(Pending(request: request, deadline: now + Self.waitTimeout))
        return request
    }

    mutating func takeOutbound() -> [PasteRequest] {
        defer { outbound = [] }
        return outbound
    }

    mutating func takeOutbound(_ id: UInt64) -> PasteRequest? {
        guard let index = outbound.firstIndex(where: { $0.id == id }) else { return nil }
        return outbound.remove(at: index)
    }

    func awaitsReply(_ id: UInt64) -> Bool {
        pending.contains { $0.request.id == id && $0.reply == nil } || expired.contains { $0.id == id }
    }

    func shouldBuffer(_ kind: InputKind) -> Bool {
        guard hasPending else { return false }
        // Repeated paste keys may read in parallel. Once an ordinary key is
        // behind the barrier, every edge continues behind it in input order.
        return bufferedCount != 0 || kind == .press || kind == .edit
    }

    /// The last buffered IME transition determines the post-dispatch
    /// composition. Ignore unrelated keys, paste replies and selection changes.
    var queuedComposition: Bool? {
        for request in pending.reversed() {
            for step in request.buffered.reversed() {
                if case .input(_, let visible?, _) = step { return visible }
            }
        }
        for step in ready.reversed() {
            if case .input(_, let visible?, _) = step { return visible }
        }
        return nil
    }

    mutating func buffer(_ step: Step) {
        if bufferedCount >= Self.maxBufferedActions {
            drain(until: .infinity)
            ready.append(step)
        } else if !pending.isEmpty {
            pending[pending.count - 1].buffered.append(step)
            bufferedCount += 1
        } else {
            ready.append(step)
        }
    }

    @discardableResult
    mutating func resolve(id: UInt64, content: ClipboardContent?) -> Bool {
        let count = ready.count
        if let index = pending.firstIndex(where: { $0.request.id == id }) {
            guard pending[index].reply == nil else { return false }
            pending[index].reply = .some(content)
            outbound.removeAll { $0.id == id }
            drain(until: -.infinity)
        } else if let index = expired.firstIndex(where: { $0.id == id }) {
            let request = expired.remove(at: index)
            outbound.removeAll { $0.id == id }
            if let content { ready.append(.paste(content, target: request.target, arrival: InputTime.arrival())) }
        }
        return ready.count > count
    }

    mutating func expire(at clock: Double) {
        guard let deadline, clock >= deadline else { return }
        drain(until: clock)
    }

    private mutating func drain(until clock: Double) {
        while let front = pending.first, front.reply != nil || front.deadline <= clock {
            pending.removeFirst()
            bufferedCount -= front.buffered.count
            if let reply = front.reply {
                if let reply { ready.append(.paste(reply, target: front.request.target, arrival: InputTime.arrival())) }
            } else {
                // The read still owns a late reply. Forget the oldest outstanding
                // ID when the bounded grace list fills (and retire unsent reads).
                if expired.count == Self.maxPendingPastes {
                    let evicted = expired.removeFirst()
                    outbound.removeAll { $0.id == evicted.id }
                }
                expired.append(front.request)
            }
            ready.append(contentsOf: front.buffered)
        }
    }

    mutating func takeReady() -> [Step] {
        defer { ready = [] }
        return ready
    }

    mutating func cancel() {
        pending.removeAll()
        outbound.removeAll()
        expired.removeAll()
        bufferedCount = 0
    }
}

/// The native worker never touches Runtime. A window's inbox is discarded on
/// focus loss, so an old clipboard provider cannot deliver into a new editor.
internal final class ClipboardPasteReplies: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(UInt64, ClipboardContent?)] = []
    var hasReplies: Bool { lock.withLock { !replies.isEmpty } }
    func enqueue(id: UInt64, content: ClipboardContent?) {
        lock.withLock {
            if replies.count >= 2 * PasteQueue.maxPendingPastes { replies.removeFirst() }
            replies.append((id, content))
        }
    }
    func take() -> [(UInt64, ClipboardContent?)] {
        lock.withLock {
            defer { replies = [] }
            return replies
        }
    }
}

extension Runtime {
    /// An unresolved paste holds later typing until its reply or the half-second
    /// deadline reported by `wakeDeadline()` and `nextWake()`.
    public var hasPendingPaste: Bool { clipboardRouting.pastes.hasPending }
    internal var checksPasteOrdering: Bool { hasPendingPaste || pasteDeliveryReady }
    internal var pasteDeliveryReady: Bool {
        clipboardRouting.pastes.hasReady || clipboardRouting.pasteReplies?.hasReplies == true
    }

    @discardableResult
    internal func queuePasteRequest(_ target: String?) -> PasteRequest? {
        clipboardRouting.pastes.enqueue(target: target, now: nowClock())
    }

    /// Route interactive paste reads to the host even when a clipboard or a
    /// local copy is available. Ordinary `Tx.readClipboard` calls are unaffected.
    /// Disabling this override restores automatic routing for future requests.
    public func useHostPasteRequests(_ enabled: Bool = true) {
        clipboardRouting.hostAnswersPastes = enabled
    }

    /// Drain new paste reads once, in request order. A standalone runtime with
    /// no bound clipboard or local copy leaves these reads for its host. Reply
    /// using `completePaste(_:_:)` and drive the next frame on this same runtime.
    public func takePasteRequests() -> [PasteRequest] {
        clipboardRouting.pastes.takeOutbound()
    }

    internal func cancelPendingPastes() {
        clipboardRouting.pastes.cancel()
        clipboardRouting.pasteReplies = nil
    }

    @discardableResult
    internal func pasteResultQueued(_ id: UInt64, _ content: ClipboardContent?) -> Bool {
        clipboardRouting.pastes.resolve(id: id, content: content)
    }

    /// Resolve an outstanding read. HTML is sanitized as external data. Pass
    /// `nil` for a denied or empty read. Returns true if the next frame can now
    /// deliver a paste or buffered input. Duplicate and unknown IDs are ignored.
    @discardableResult
    public func completePaste(_ id: UInt64, _ content: ClipboardContent?) -> Bool {
        guard clipboardRouting.pastes.awaitsReply(id) else { return false }
        return pasteResultQueued(id, content.map { markOwnPills($0.untrusted()) })
    }

    /// Worker reads are limited to desktop system boards. Memory and virtual
    /// boards retain their synchronous semantics, and the browser owns its own
    /// asynchronous read and permission protocol.
    @discardableResult
    internal func beginHostedPaste(_ target: String?) -> Bool {
        if boundClipboard == nil && clipboard.isEmpty && clipboard.offeredTypes.isEmpty
            && (richClipboard.content != clipboard || richClipboard.pasteIsEmpty) {
            // Remember the first unbound request. The last reply is mirrored in
            // `clipboard`, but never becomes a substitute for the host's next read.
            clipboardRouting.hostAnswersPastes = true
        }
        if clipboardRouting.hostAnswersRequests || clipboardRouting.hostAnswersPastes {
            queuePasteRequest(target)
            return true
        }
        #if os(macOS) || os(Linux) || os(Windows)
        guard let board = boundClipboard?.forwardTarget, board.kind == .system,
              !OffscreenScope.dialogsSuppressed else { return false }
        guard let request = queuePasteRequest(target) else { return true }
        _ = clipboardRouting.pastes.takeOutbound(request.id)
        let forms = pasteForms(request.target)
        let replies = clipboardRouting.pasteReplies ?? ClipboardPasteReplies()
        clipboardRouting.pasteReplies = replies
        ClipboardWorker.shared.submit { [weak replies, waker] in
            guard replies != nil else { return }
            let payload = board.readRich(sanitizeUntrustedHTML: false, all: forms == .all)
            guard let replies else { return }
            let empty = payload.pasteIsEmpty && payload.content.offeredTypes.isEmpty
            let answer = empty ? nil : payload.answer(forms)?.untrusted()
            replies.enqueue(id: request.id, content: answer)
            waker.wake()
        }
        return true
        #else
        return false
        #endif
    }

    /// A paste reply goes in front of newly arrived typing. The native worker
    /// is polled at the same boundary, so a just-arrived reply beats expiration.
    internal func drainReadyPastes(at now: Double) {
        guard !clipboardRouting.drainingPastes else { return }
        if let inbox = clipboardRouting.pasteReplies, inbox.hasReplies {
            for (id, content) in inbox.take() {
                pasteResultQueued(id, content.map(markOwnPills))
            }
        }
        clipboardRouting.pastes.expire(at: now)
        guard clipboardRouting.pastes.hasReady else { return }
        clipboardRouting.drainingPastes = true
        defer { clipboardRouting.drainingPastes = false }
        for step in clipboardRouting.pastes.takeReady() {
            if insideFramePollOrInput && panicRecovery.caughtInFrame { break }
            switch step {
            case .paste(let content, let target, let arrival):
                InputTime.withArrival(arrival) {
                    let inputMark = beginInputDispatch(at: now, routed: true)
                    _ = runPasteReply(content, target: .some(target), at: now)
                    endInputDispatch(inputMark, queuedAction: true)
                }
            case .input(let arrival, _, let replay):
                InputTime.withArrival(arrival) { replay(self, now) }
            }
        }
    }

    /// Queue only after dispatching an earlier reply. Re-enter the normal
    /// event path on replay, since a buffered Ctrl+V may create the next barrier.
    @discardableResult
    internal func deferForPaste(_ kind: PasteQueue.InputKind, at now: Double,
                                composition: @autoclosure () -> Bool? = nil,
                                _ replay: @escaping (Runtime<State>, Double) -> Void) -> Bool {
        if pasteDeliveryReady || hasPendingPaste { drainReadyPastes(at: now) }
        guard clipboardRouting.pastes.shouldBuffer(kind) else { return false }
        let fallback = keymapState.fallback
        let nativeFallback = KeyFallback.native
        let lastPhysical = slice2State.lastPressedPhysicalKey
        let lastBase = slice2State.lastPressedKeyBase
        let modifiers = inputMachines.queuedModifiers
        clipboardRouting.pastes.buffer(.input(arrival: InputTime.arrival(), composition: composition()) { object, time in
            guard let runtime = object as? Runtime<State> else { return }
            let physical = runtime.slice2State.lastPressedPhysicalKey
            let base = runtime.slice2State.lastPressedKeyBase
            let live = runtime.inputMachines.queuedModifiers
            runtime.inputMachines.queuedModifiers = modifiers
            runtime.slice2State.lastPressedPhysicalKey = lastPhysical
            runtime.slice2State.lastPressedKeyBase = lastBase
            defer {
                runtime.slice2State.lastPressedPhysicalKey = physical
                runtime.slice2State.lastPressedKeyBase = base
                runtime.inputMachines.queuedModifiers = live
            }
            KeyFallback.$native.withValue(nativeFallback) {
                _ = runtime.withKeyFallback(fallback) {
                    replay(runtime, time)
                    return true
                }
            }
        })
        // The action buffer has a fixed bound. An overflow releases all
        // pending keyboard work immediately rather than dropping the last key.
        if clipboardRouting.pastes.hasReady { drainReadyPastes(at: now) }
        return true
    }
}
