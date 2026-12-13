import Foundation
import RuneMotion

/// Items the host offers to its system share sheet. A title alone is
/// metadata. Supply at least one text, URL or local file item.
public struct Share: Equatable, Sendable, Codable {
    public private(set) var title: String?
    public private(set) var text: String?
    public private(set) var url: String?
    public private(set) var files: [String] = []

    public init() {}

    public func title(_ value: String) -> Self { var copy = self; copy.title = value; return copy }
    public func text(_ value: String) -> Self { var copy = self; copy.text = value; return copy }
    public func url(_ value: String) -> Self { var copy = self; copy.url = value; return copy }
    public func url(_ value: URL) -> Self { url(value.absoluteString) }
    public func file(_ path: String) -> Self { var copy = self; copy.files.append(path); return copy }
    public func file(_ value: URL) -> Self { file(value.path) }

    public var isEmpty: Bool {
        text?.isEmpty != false && url?.isEmpty != false && files.isEmpty
    }

    var json: [String: Any] {
        ["title": title as Any? ?? NSNull(), "text": text as Any? ?? NSNull(),
         "url": url as Any? ?? NSNull(), "files": files]
    }
}

public enum ShareError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case empty
    case busy
    case unsupported(String)
    case failed(String)

    public var description: String {
        switch self {
        case .empty: "nothing to share"
        case .busy: "a share sheet is already open"
        case .unsupported(let why): "sharing is unsupported: \(why)"
        case .failed(let why): "couldn't share: \(why)"
        }
    }

    public var errorDescription: String? { description }
}

/// Success contains the chosen service name, or nil if the user dismissed
/// the picker without choosing a service.
public typealias ShareResult = Result<String?, ShareError>

typealias ShareCallback = (inout Any, ShareResult, inout Tx) -> Void

struct ShareRequest {
    var payload: Share
    var anchor: PopupAnchor
    var answer: ShareCallback
}

/// Multiple copies of one transaction still represent one presentation.
final class ShareCall: @unchecked Sendable {
    private let lock = NSLock()
    private var request: ShareRequest?

    init(_ request: ShareRequest) { self.request = request }

    func take() -> ShareRequest? {
        lock.withLock {
            defer { request = nil }
            return request
        }
    }
}

extension Tx {
    public mutating func share<State>(_ content: Share, at anchor: PopupAnchor,
        _ onDone: @escaping (inout State, ShareResult, inout Tx) -> Void) {
        let call = ShareCall(ShareRequest(payload: content, anchor: anchor) { state, answer, tx in
            guard var value = state as? State else { return }
            onDone(&value, answer, &tx)
            state = value
        })
        var actions = runtimeActions["erasedActions"] as? [ErasedRuntimeAction] ?? []
        actions.append(.share(call))
        runtimeActions["erasedActions"] = actions
    }

    public mutating func share<State>(_ content: Share, at key: String,
        _ onDone: @escaping (inout State, ShareResult, inout Tx) -> Void) {
        share(content, at: .key(key), onDone)
    }

    public mutating func share<State>(_ content: Share, at point: Vec2,
        _ onDone: @escaping (inout State, ShareResult, inout Tx) -> Void) {
        share(content, at: PopupAnchor(point), onDone)
    }

    public mutating func share<State>(_ content: Share, at press: PointerPress,
        _ onDone: @escaping (inout State, ShareResult, inout Tx) -> Void) {
        share(content, at: PopupAnchor(press), onDone)
    }
}

/// Picker callbacks may arrive after the window was dismissed and a new
/// request started. Pair each answer with a monotonically allocated ID.
final class ShareReplies: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(UInt64, ShareResult)] = []
    var hasAnswers: Bool { lock.withLock { !values.isEmpty } }

    func submit(_ id: UInt64, _ result: ShareResult) {
        lock.withLock { values.append((id, result)) }
    }

    func take() -> [(UInt64, ShareResult)] {
        lock.withLock {
            let answers = values
            values.removeAll(keepingCapacity: true)
            return answers
        }
    }
}

struct ShareReply: Sendable {
    let id: UInt64
    let answers: ShareReplies
    let wake: Waker

    func send(_ result: ShareResult) {
        answers.submit(id, result)
        wake.wake()
    }

    func belongs(to showing: Sharing) -> Bool { showing.replies === answers }
}

struct ShownShare: Sendable {
    let content: Share
    let anchor: MotionRect?
    let reply: ShareReply
}

final class Sharing {
    enum Phase: Equatable { case idle, requested(UInt64), showing(UInt64) }
    private(set) var phase: Phase = .idle
    private var next: UInt64 = 0
    private(set) var active: ShareRequest?
    private(set) var completions: [(ShareCallback, ShareResult)] = []
    let replies = ShareReplies()

    var requested: Bool {
        if case .requested = phase { return true }
        return false
    }

    var hasAnswers: Bool { !completions.isEmpty || replies.hasAnswers }

    func request(_ request: ShareRequest, overlay: Bool) {
        guard phase == .idle else {
            completions.append((request.answer, .failure(.busy)))
            return
        }
        guard !request.payload.isEmpty else {
            completions.append((request.answer, .failure(.empty)))
            return
        }
        next &+= 1
        phase = .requested(next)
        active = request
        if overlay { _ = answer(.failure(.unsupported("overlays cannot show a share sheet"))) }
    }

    func take(waker: Waker, resolve: (PopupAnchor) -> MotionRect?) -> ShownShare? {
        guard case .requested(let id) = phase, let active else { return nil }
        phase = .showing(id)
        return ShownShare(content: active.payload, anchor: resolve(active.anchor),
                          reply: ShareReply(id: id, answers: replies, wake: waker))
    }

    @discardableResult func answer(_ result: ShareResult) -> Bool {
        guard let active else { return false }
        self.active = nil
        phase = .idle
        completions.append((active.answer, result))
        return true
    }

    func takeCompletions() -> [(ShareCallback, ShareResult)] {
        for (id, result) in replies.take() where phase == .showing(id) { answer(result) }
        let pending = completions
        completions.removeAll(keepingCapacity: true)
        return pending
    }

    func drop() {
        active = nil
        phase = .idle
        completions.removeAll()
        _ = replies.take()
    }
}
