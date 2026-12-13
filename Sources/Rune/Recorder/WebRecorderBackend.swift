#if os(WASI) && canImport(CRuneDesktopText)
import Foundation

internal final class RecorderBackendSession: @unchecked Sendable {
    weak var owner: RecorderShared?
    let attempt: UInt64
    let id: UInt32
    var meter = RecorderMeter()
    var stopping = false

    init(owner: RecorderShared, attempt: UInt64, id: UInt32) {
        self.owner = owner
        self.attempt = attempt
        self.id = id
    }
}

private struct RecorderCommand: Encodable {
    let id: UInt32
    let kind: String
    var candidates: [String]?
    var device: String?
    var url: String?
}

private struct RecorderPageEvent: Decodable {
    let id: UInt32
    let kind: String
    var permission: MicPermission?
    var duration: Double?
    var peak: Double?
    var meanSquare: Double?
    var message: String?
    var url: String?
}

/// One registry per single-threaded WebAssembly reactor. Browser callbacks arrive on later
/// turns, after the reducer has published the opening or stopping state.
private final class WebRecorderHost: @unchecked Sendable {
    static let current = WebRecorderHost()
    private var nextID: UInt32 = 0
    private var sessions: [UInt32: RecorderBackendSession] = [:]
    private var requests: [UInt32: @Sendable (MicPermission) -> Void] = [:]
    private var commands: [RecorderCommand] = []
    private var querying = false
    private var cached: MicPermission = .undetermined
    private(set) var unavailable: String?

    func send(_ command: RecorderCommand) {
        commands.append(command)
        WASIEventLoop.wakeApp()
    }

    func takeCommands() -> [RecorderCommand] {
        defer { commands = [] }
        return commands
    }

    private func allocate() -> UInt32 {
        repeat { nextID &+= 1 } while nextID == 0 || sessions[nextID] != nil || requests[nextID] != nil
        return nextID
    }

    func requestPermission(_ callback: @escaping @Sendable (MicPermission) -> Void) {
        guard unavailable == nil else { callback(.restricted); return }
        let id = allocate()
        requests[id] = callback
        send(.init(id: id, kind: "request"))
    }

    func permission() -> MicPermission {
        guard unavailable == nil else { return .restricted }
        if !querying {
            querying = true
            send(.init(id: 0, kind: "query"))
        }
        return cached
    }

    func start(_ shared: RecorderShared, attempt: UInt64, options: RecorderOptions) -> RecorderBackendSession {
        let session = RecorderBackendSession(owner: shared, attempt: attempt, id: allocate())
        sessions[session.id] = session
        send(.init(id: session.id, kind: "start", candidates: options.format.webMimeCandidates,
                   device: options.deviceId))
        return session
    }

    func cancel(_ session: RecorderBackendSession) {
        guard sessions[session.id] === session else { return }
        sessions[session.id] = nil
        send(.init(id: session.id, kind: "cancel"))
    }

    /// Transfer state before delivering anything. The callback may start another recorder.
    func dispose() {
        unavailable = "the recording page has closed"
        querying = false
        cached = .undetermined
        let previous = sessions.values
        let callbacks = requests.values
        requests = [:]
        sessions = [:]
        commands = []
        for callback in callbacks { callback(.restricted) }
        for session in previous {
            if session.stopping {
                session.owner?.stopped(attempt: session.attempt, result: .failure("the recording page has closed"))
            } else {
                session.owner?.beganFailure(attempt: session.attempt, error: "the recording page has closed")
            }
        }
    }

    func receive(_ event: RecorderPageEvent) -> Bool {
        if event.kind == "availability", event.id == 0 {
            unavailable = event.message
            return true
        }
        if event.kind == "permission", let answer = event.permission {
            if event.id == 0 {
                querying = false
                cached = answer
            } else {
                guard let callback = requests.removeValue(forKey: event.id) else { return false }
                cached = answer
                callback(answer)
            }
            return true
        }
        guard let session = sessions[event.id], let owner = session.owner else { return false }
        let attempt = session.attempt
        let duration = max(0, event.duration ?? 0)
        switch event.kind {
        case "began":
            cached = .granted
            owner.began(attempt: attempt)
        case "level":
            guard let peak = event.peak, let ms = event.meanSquare else { return false }
            session.meter.push(peak: peak, meanSquare: ms, dt: Recorder.meterInterval)
            owner.metered(attempt: attempt, level: session.meter.level())
        case "failed":
            if let permission = event.permission { cached = permission }
            sessions[event.id] = nil
            let message = event.message ?? "couldn't record microphone audio"
            if session.stopping {
                owner.stopped(attempt: attempt, result: .failure(RecorderError(message)))
            } else {
                owner.beganFailure(attempt: attempt, error: message)
            }
        case "interrupted", "stopped":
            let url = event.url.flatMap { $0.hasPrefix("blob:") ? URL(string: $0) : nil }
            sessions[event.id] = nil
            if session.stopping {
                if let url {
                    owner.stopped(attempt: attempt, result: .success(duration), url: url)
                } else {
                    owner.stopped(attempt: attempt, result: .failure("couldn't assemble recorded audio Blob"))
                }
            } else {
                owner.interrupted(attempt: attempt, reason: event.message ?? "the microphone went away",
                                  duration: duration, url: url)
            }
        default:
            return false
        }
        return true
    }
}

internal enum RecorderBackend {
    static func permission() -> MicPermission { WebRecorderHost.current.permission() }
    static func requestPermission(_ callback: @escaping @Sendable (MicPermission) -> Void) {
        WebRecorderHost.current.requestPermission(callback)
    }
    static func preflight() -> Result<Void, RecorderError> {
        if let message = WebRecorderHost.current.unavailable { return .failure(RecorderError(message)) }
        return .success(())
    }
    static func start(shared: RecorderShared, attempt: UInt64, url: URL, options: RecorderOptions)
        -> Result<RecorderBackendSession, RecorderError> {
        preflight().map { WebRecorderHost.current.start(shared, attempt: attempt, options: options) }
    }
    static func pause(_ session: RecorderBackendSession) {
        WebRecorderHost.current.send(.init(id: session.id, kind: "pause"))
    }
    static func resume(_ session: RecorderBackendSession) {
        WebRecorderHost.current.send(.init(id: session.id, kind: "resume"))
    }
    static func stop(_ session: RecorderBackendSession) -> Result<Double, RecorderError>? {
        guard !session.stopping else { return .failure("the recording already ended") }
        session.stopping = true
        WebRecorderHost.current.send(.init(id: session.id, kind: "stop"))
        return nil
    }
    static func finish(_ session: RecorderBackendSession) { WebRecorderHost.current.cancel(session) }
    static func cancel(_ session: RecorderBackendSession) { WebRecorderHost.current.cancel(session) }
    static func revoke(_ url: URL) {
        WebRecorderHost.current.send(.init(id: 0, kind: "revoke", url: url.absoluteString))
    }
}

@MainActor @_cdecl("rune_web_recorder_next")
func runeWebRecorderNext() -> Int {
    let commands = WebRecorderHost.current.takeCommands()
    guard !commands.isEmpty else { return 0 }
    do {
        let data = try JSONEncoder().encode(commands)
        guard let bytes = RuneWebReactor.reserve(data.count) else { return -1 }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        return data.count
    } catch { return RuneWebReactor.report(error) }
}

@MainActor @_cdecl("rune_web_recorder_event")
func runeWebRecorderEvent(_ count: Int) -> Int {
    if count == 0 {
        WebRecorderHost.current.dispose()
        return 1
    }
    guard count > 0, count <= RuneWebReactor.capacity, let bytes = RuneWebReactor.buffer,
          let event = try? JSONDecoder().decode(RecorderPageEvent.self, from: Data(bytes: bytes, count: count))
    else { return 0 }
    return WebRecorderHost.current.receive(event) ? 1 : 0
}
#endif
