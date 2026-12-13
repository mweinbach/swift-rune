import Foundation

/// One command envelope per live browser element. Selection and track
/// metadata are transmitted together so that a replacement never activates
/// an old revision in between two transport commands.
internal struct WebVideoPageCommand: Encodable, Sendable {
    struct Stream: Encodable, Sendable {
        let length: UInt64
        let mime: String
    }
    let id: UInt32
    let commands: [WebVideoCommand]
    var stream: Stream?
    var tracks: [WebVideo.TextTrackSpec]?
    var activeTrack: UInt64?
    var pipNativeCaptions: Bool?
    var requestPiP: Bool?
    var dispose = false
}

internal struct WebVideoPageEvent: Decodable, Sendable {
    let id: UInt32
    let kind: String
    var fields: [Double?]?
    var infiniteDuration: Bool?
    var message, name: String?
    var playID, trackID, revision: UInt64?
    var cues: [String]?
    var active, disabled: Bool?
}

/// A single WASI reactor owns this registry. It never retains players.
/// The next drain tears down any element whose last surface was released.
internal final class WebVideoRuntime: @unchecked Sendable {
    struct Capabilities: OptionSet, Sendable {
        let rawValue: UInt32
        static let enabled = Self(rawValue: 1)
        static let videoFrameCallback = Self(rawValue: 2)
        static let documentPiP = Self(rawValue: 4)
        static let requestPiP = Self(rawValue: 8)
    }

    private final class Entry {
        weak var player: WebVideoPlayback?
        init(_ player: WebVideoPlayback) { self.player = player }
    }

    static let shared = WebVideoRuntime()
    static var now: Double { Double(RuneExecutionContext.uptimeNanoseconds) / 1e9 }
    private let lock = NSLock()
    private var players: [UInt32: Entry] = [:]
    private var id: UInt32 = 0
    private var flags: Capabilities = []

    var capabilities: Capabilities { lock.withLock { flags } }
    var enabled: Bool { capabilities.contains(.enabled) }

    func enable(_ capabilities: Capabilities) {
        let live = lock.withLock {
            flags = capabilities
            return players.values.compactMap(\.player)
        }
        for player in live { player.enable(capabilities) }
    }

    func reset() {
        lock.withLock {
            flags = []
            players.removeAll()
        }
    }

    func nextID() -> UInt32 {
        lock.withLock {
            repeat { id &+= 1 } while id == 0 || players[id] != nil
            return id
        }
    }

    func register(_ player: WebVideoPlayback) {
        let capabilities = lock.withLock {
            players[player.id] = Entry(player)
            return flags
        }
        player.enable(capabilities)
    }

    func player(_ id: UInt32) -> WebVideoPlayback? { lock.withLock { players[id]?.player } }

    func commands() -> [WebVideoPageCommand] {
        var result: [WebVideoPageCommand] = []
        let live = lock.withLock {
            var live: [WebVideoPlayback] = []
            for id in players.keys.sorted() {
                if let player = players[id]?.player { live.append(player) }
                else {
                    players.removeValue(forKey: id)
                    result.append(WebVideoPageCommand(id: id, commands: [], dispose: true))
                }
            }
            return live
        }
        for player in live {
            if let command = player.commands() { result.append(command) }
        }
        return result
    }

    @discardableResult
    func receive(_ event: WebVideoPageEvent) -> Bool {
        player(event.id)?.receive(event) ?? false
    }
}

/// Browser implementation for Player. The transport state machine stays
/// in Swift. JavaScript owns the live DOM objects and reports their state.
internal final class WebVideoPlayback: @unchecked Sendable {
    let id: UInt32
    let clip: WebVideoClip
    let stream: MediaStream?
    private let runtime: WebVideoRuntime
    private let lock = NSLock()
    private let frameWaker: VideoWindowWakes
    private let waker: WakerSlot

    private func wake() {
        // The setup waker only observes state changes. Drawing windows
        // also need callbacks when the media clock presents a new frame.
        waker.tell(state.generation)
        frameWaker.wake()
    }

    private func notifyViewChange() {
        clip.edit { $0.generation &+= 1 }
        wake()
    }

    private var registry = WebVideo.TextTrackRegistry()
    private var syncTracks = false
    private var pipRequest: Bool?
    private var inPiP = false
    private var pipDisabled = false
    private var nativeCaptions = false

    init(request: MediaRequest, waker: WakerSlot = WakerSlot(), frameWaker: VideoWindowWakes = VideoWindowWakes(),
         runtime: WebVideoRuntime = .shared) {
        self.frameWaker = frameWaker
        self.runtime = runtime
        self.waker = waker
        id = runtime.nextID()
        if case .stream(let source) = request.source { stream = source } else { stream = nil }
        var control = VideoPhases.PhaseControl(kind: request.kind, muted: request.muted, rate: request.rate,
                                               looping: request.looping, volume: request.volume)
        control.setOutputDevice(request.outputDevice)
        if let seek = request.seek {
            _ = VideoPhases.phaseStep(&control, request.seekExact ? .seek(seek.time) : .seekFast(seek.time))
        }
        if request.playing { _ = VideoPhases.phaseStep(&control, .play) }
        clip = WebVideoClip(id: id, source: request.source, headers: request.headers, kind: request.kind,
                            control: control, rvfcSupported: false)
        _ = clip.created()
        runtime.register(self)
    }

    fileprivate func enable(_ flags: WebVideoRuntime.Capabilities) {
        guard flags.contains(.enabled) else { return }
        clip.configureDOM(rvfcSupported: flags.contains(.videoFrameCallback))
        _ = clip.apply(now: WebVideoRuntime.now, playbackEnabled: true)
    }

    var state: VideoPhases.PhaseControl { clip.snapshot }

    var meta: VideoMeta {
        let c = state
        return VideoMeta(kind: c.kind, duration: c.duration, size: c.size, hasSound: c.meta?.sound ?? false,
                         frameDuration: c.meta?.frame ?? VIDEO_DEFAULT_FRAME,
                         reportedFrameDuration: nil)
    }

    func snapshot() -> VideoSnapshot {
        let c = state
        return VideoSnapshot(kind: c.kind == .audio ? .audio : .video, state: c.state, time: c.time,
                             duration: c.duration, size: c.size, rate: c.rate, looping: c.looping, muted: c.muted)
    }

    func send(_ event: VideoPhases.PhaseEvent) {
        clip.send(event)
        _ = clip.apply(now: WebVideoRuntime.now, playbackEnabled: runtime.enabled)
        wake()
    }

    func edit(_ body: (inout VideoPhases.PhaseControl) -> Void) {
        clip.edit(body)
        _ = clip.apply(now: WebVideoRuntime.now, playbackEnabled: runtime.enabled)
        wake()
    }

    @discardableResult
    func createElement() -> UInt32? {
        switch WebVideo.classifyElementAccess(playbackEnabled: runtime.enabled, failed: state.isFailed,
                                              hasElement: clip.hasElement) {
        case .unavailable: return nil
        case .ready: return id
        case .create:
            clip.drive(now: WebVideoRuntime.now)
            wake()
            return clip.hasElement ? id : nil
        }
    }

    func pull(wake: (@Sendable () -> Void)?,
              push: @escaping (WebVideoFrame, UInt64) -> Result<Void, PhaseErrorMessage>) -> VideoPullResult {
        if let wake { frameWaker.set(wake) }
        guard runtime.enabled else { return VideoPullResult(active: false, generation: state.generation) }
        let now = WebVideoRuntime.now
        let active = clip.pull(now: now, push: push)
        waker.tell(state.generation)
        let due = clip.due(now: now).map { ContinuousClock.now.advanced(by: .seconds(max(0, $0 - now))) }
        return VideoPullResult(active: active, generation: state.generation, due: due)
    }

    @discardableResult
    fileprivate func receive(_ event: WebVideoPageEvent) -> Bool {
        let now = WebVideoRuntime.now
        var changed: Bool
        switch event.kind {
        case "state":
            guard let values = event.fields, values.count == WebVideoReport.fieldCount else { return false }
            var fields = values.map { $0 ?? .nan }
            if event.infiniteDuration == true { fields[WebVideoReport.Field.duration.rawValue] = .infinity }
            guard let report = WebVideoReport(fields: fields, errorMessage: event.message ?? ""), report.id == id,
                  clip.ingest(report) else { return false }
            let before = state.generation
            clip.drive(now: now)
            changed = clip.kind == .video || before != state.generation
            if let disabled = event.disabled {
                lock.withLock {
                    if pipDisabled != disabled { pipDisabled = disabled; changed = true }
                }
            }
        case "playError":
            guard let playID = event.playID, clip.playRejected(playId: playID, name: event.name ?? "",
                                                               message: event.message ?? "") else { return false }
            clip.drive(now: now)
            changed = true
        case "cues":
            guard let trackID = event.trackID, let revision = event.revision else { return false }
            changed = lock.withLock {
                guard registry.active == trackID, registry.hasRevision(trackID, revision: revision) else { return false }
                return registry.setActiveCues(event.cues ?? [])
            }
        case "pip":
            guard clip.kind == .video, let active = event.active else { return false }
            changed = lock.withLock { WebVideo.applyPiPState(&inPiP, active: active) }
        default: return false
        }
        if changed {
            if event.kind == "cues" || event.kind == "pip" { notifyViewChange() }
            else { wake() }
        }
        return changed
    }

    fileprivate func commands() -> WebVideoPageCommand? {
        let pending = clip.takeCommands()
        var batch = WebVideoPageCommand(id: id, commands: pending)
        let created = pending.contains { if case .create = $0 { return true } else { return false } }
        if created, let stream { batch.stream = .init(length: stream.length, mime: stream.mime) }
        let attached = clip.hasElement
        return lock.withLock {
            if attached, syncTracks || (created && (!registry.isEmpty || nativeCaptions)) {
                batch.tracks = registry.tracks
                batch.activeTrack = registry.active
                batch.pipNativeCaptions = nativeCaptions
                syncTracks = false
            }
            if attached { batch.requestPiP = pipRequest; pipRequest = nil }
            guard !pending.isEmpty || batch.tracks != nil || batch.requestPiP != nil else { return nil }
            return batch
        }
    }

    var activeTextTrack: UInt64? { lock.withLock { registry.active } }
    var activeTextCues: [String] { lock.withLock { registry.activeCues } }
    var activeTextCue: String? { lock.withLock { registry.activeCue } }
    var isPictureInPicture: Bool { clip.hasElement && lock.withLock { inPiP } }
    var pipNativeCaptions: Bool { lock.withLock { nativeCaptions } }

    func addTextTrack(_ url: String, language: String, label: String?) -> UInt64? {
        guard !state.isFailed else { return nil }
        let result = lock.withLock {
            let result = registry.add(url, language: language, label: label)
            if result != nil { syncTracks = true }
            return result
        }
        if result?.viewDirty == true { notifyViewChange() }
        return result?.id
    }

    func replaceTextTrack(_ id: UInt64, url: String, language: String, label: String?) -> Bool {
        guard !state.isFailed else { return false }
        let result = lock.withLock {
            let result = registry.replace(id, url: url, language: language, label: label)
            if result?.domDirty == true { syncTracks = true }
            return result
        }
        if result?.viewDirty == true { notifyViewChange() }
        return result != nil
    }

    func removeTextTrack(_ id: UInt64) -> Bool {
        let dirty = lock.withLock {
            let result = registry.remove(id)
            if result != nil { syncTracks = true }
            return result
        }
        if dirty == true { notifyViewChange() }
        return dirty != nil
    }

    func clearTextTracks() {
        let dirty = lock.withLock {
            let result = registry.clear()
            if result.domDirty { syncTracks = true }
            return result.viewDirty
        }
        if dirty { notifyViewChange() }
    }

    func selectTextTrack(_ id: UInt64?) -> Bool {
        let changed = lock.withLock {
            let result = registry.select(id)
            if result == true { syncTracks = true }
            return result
        }
        if changed == true { notifyViewChange() }
        return changed != nil
    }

    func setPiPNativeCaptions(_ value: Bool) {
        guard clip.kind == .video else { return }
        let changed = lock.withLock {
            guard nativeCaptions != value else { return false }
            nativeCaptions = value
            syncTracks = true
            return true
        }
        if changed { notifyViewChange() }
    }

    var canEnterPictureInPicture: Bool {
        let caps = runtime.capabilities
        return WebVideo.canEnterPiP(kind: clip.kind, playbackEnabled: caps.contains(.enabled),
                                    failed: state.isFailed, documentEnabled: caps.contains(.documentPiP),
                                    videoDisabled: lock.withLock { pipDisabled },
                                    hasRequestMethod: caps.contains(.requestPiP))
    }

    func requestPiP(_ active: Bool) {
        guard clip.kind == .video, runtime.enabled else { return }
        if active {
            guard createElement() != nil else { return }
        } else if !clip.hasElement { return }
        lock.withLock { pipRequest = active }
        wake()
    }
}
