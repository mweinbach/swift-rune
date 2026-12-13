#if !os(WASI)
import Foundation

/// UI-thread half of the inspection server. The mailbox and writer isolate
/// network and disk latency from the frame loop. Timeouts use host uptime,
/// including for windows whose animation clock is deliberately held.
final class InspectionSession {
    let headless: Bool
    private let defaultKey: String?
    private let server: InspectionServer?
    private var mobilePages: [MobileInspectionPage]?
    var mobile: Bool { server?.boundEndpoint != nil }
    let writer = InspectionWriter()
    private var waits: [InspectionPending] = []
    var batches: [InspectionBatch] = []
    private var recordings: [TextUTF8Key: InspectionRecorder] = [:]
    private var detached: [InspectionRecorder] = []
    private(set) var windows: [InspectionWindow] = []
    private(set) var backgroundLocked: Bool
    private(set) var quitting = false
    private(set) var stopped = false
    @MainActor static weak var currentNative: InspectionSession?
    private var dialogTicket: DesktopDialogActivity.Ticket?
    var requestQuit: ((QuitReason) -> Bool)?
    var applyPreferences: ((HeadlessLivePreferences) -> Void)?

    init(server: InspectionServer? = nil, defaultKey: String? = nil,
         headless: Bool, backgroundLocked: Bool = false) {
        self.server = server
        self.defaultKey = defaultKey
        self.headless = headless
        self.backgroundLocked = !headless && backgroundLocked
    }

    var nextDeadline: Double? {
        var nearest: Double?
        func include(_ value: Double?) {
            if let value { nearest = min(nearest ?? value, value) }
        }
        for wait in waits {
            include(wait.deadline)
            include(wait.fallback)
        }
        for batch in batches { include(batch.due) }
        for recorder in recordings.values where !recorder.stopped { include(recorder.nextTick) }
        for window in windows { include(window.fallback) }
        return nearest
    }

    var open: [InspectionWindow] { windows.filter { !$0.closed } }

    func register(_ window: InspectionWindow) {
        windows.removeAll { $0.closed }
        guard !windows.contains(where: { $0 === window }) else { return }
        window.backgroundLocked = backgroundLocked
        // An overlay can be built before its owning window finishes setup.
        // Keep the normal application window as the implicit request target.
        if let firstOverlay = windows.firstIndex(where: { $0.overlay != nil }) {
            windows.insert(window, at: firstOverlay)
        } else {
            windows.append(window)
        }
    }

    /// Reconcile by runtime identity. A detached Android page can reopen with
    /// the same key, in which case its cursor and semantic history start over.
    func updateMobilePages(_ pages: [MobileInspectionPage], wake: Waker) {
        guard mobile else { return }
        mobilePages = pages
        let previous = windows
        windows = pages.compactMap { page in
            guard let target = page.target else { return nil }
            let window = previous.first {
                !$0.closed && $0.target === target && TextUTF8Key.equalBytes($0.key, page.key)
            } ?? InspectionWindow(key: page.key, target: target, inputDenied: page.inputDenied, headless: false)
            window.mobile = true
            window.inputDenied = page.inputDenied
            window.visible = page.visible
            window.setScheme = page.setScheme
            window.onRedraw = { wake.wake() }
            if let count = page.frame, count > window.frame {
                window.surface.presents = count
                window.redraw = false
            }
            return window
        }
        for old in previous where !windows.contains(where: { old === $0 }) { old.finish() }
    }

    /// Include lazily mounted mobile pages in the batch permission check.
    /// Consulting this table must never instantiate a page just to query it.
    func deniesInspectionInput(_ key: String) -> Bool? {
        if let pages = mobilePages {
            return pages.first { TextUTF8Key.equalBytes($0.key, key) }?.inputDenied
        }
        return window(key)?.inputDenied
    }

    func window(_ key: String?) -> InspectionWindow? {
        guard let key = key ?? defaultKey ?? mobilePages?.first?.key else { return windows.first { !$0.closed } }
        return windows.first { !$0.closed && TextUTF8Key.equalBytes($0.key, key) }
    }

    private func summary(hello: Bool) -> InspectionObject {
        let current = open
        let chosen = window(nil) ?? current.first
        let key = mobilePages?.first?.key ?? chosen?.key ?? defaultKey
        let frame = chosen?.frame ?? 0
        var rows = current.map { window -> InspectionObject in
            var row: InspectionObject = [
                "key": window.key, "frame": window.frame, "revision": window.target.inspectRevision,
                "idle": window.idle, "shown": window.shown, "occluded": window.occluded,
                "inputDenied": window.inputDenied, "backgroundLocked": window.backgroundLocked,
                "recording": recordings[TextUTF8Key(window.key)]?.stopped == false,
                "clockMode": window.clock.mode.rawValue,
            ]
            if window.overlay != nil {
                row["overlay"] = true
                row["suspended"] = window.overlaySuspended
            }
            return row
        }
        if let pages = mobilePages {
            var live = rows.makeIterator()
            rows = pages.map { page -> InspectionObject in
                if page.target != nil, let row = live.next() { return row }
                return [
                    "key": page.key, "frame": page.frame ?? 0, "revision": 0, "idle": false,
                    "shown": page.visible, "occluded": false, "inputDenied": page.inputDenied,
                    "backgroundLocked": false, "recording": false, "clockMode": "wall"
                ]
            }
        }
        if hello {
            return InspectionWire.hello(defaultWindow: key, windows: rows, frame: frame,
                                        stdin: server?.stdin ?? false, backgroundLocked: backgroundLocked,
                                        transport: server?.boundEndpoint?.transport)
        }
        return ["windows": rows, "defaultWindow": key as Any, "frame": frame]
    }

    func drain(at now: Double) {
        guard !stopped else { return }
        for window in windows { window.updateOverlay() }
        defer {
            // Physical presenters own their activity directly. Under an
            // inspector regular windows leave their pickers entirely virtual.
            if !headless && !mobile && !stopped &&
                windows.contains(where: { !$0.closed && $0.overlay == nil && $0.target.inspectFileDialog }) {
                if dialogTicket == nil { dialogTicket = .init() }
            } else { dialogTicket = nil }
        }
        if server?.mailbox.takeIdleDisconnect() == true {
            for window in open { window.semantics.trimIdle() }
        }
        for item in server?.mailbox.take() ?? [] {
            if quitting { break }
            dispatch(item, at: now)
        }
        pollInput(at: now)
        for recorder in recordings.values where !recorder.stopped {
            if let target = window(recorder.window) { recorder.tick(at: now, window: target) }
            else { recorder.stop() }
        }
        detached.removeAll { $0.finished }
    }

    func poll(at now: Double) {
        guard !stopped else { return }
        for window in open where window.fallback.map({ $0 <= now }) == true {
            window.drawOffscreen(at: now)
        }
        let pending = waits
        waits.removeAll(keepingCapacity: true)
        for var item in pending {
            guard let window = window(item.window) else {
                item.reply.failure(.window, "window \(item.window.debugDescription) closed while waiting",
                                   data: ["window": item.window, "frame": 0])
                continue
            }
            if !window.target.inspectMatches(item.condition, window: window),
               let fallback = item.fallback, fallback <= now {
                window.drawOffscreen(at: now)
                item.fallback = now + InspectionWindow.fallbackDelay
            }
            if window.target.inspectMatches(item.condition, window: window) {
                item.reply.success(item.ack.result(window, presented: true))
            } else if item.deadline <= now {
                let seconds = String(format: "%.3f", item.timeout)
                item.reply.failure(.timeout, "timed out after \(seconds)s waiting on window \(item.window.debugDescription)",
                                   data: ["window": item.window, "frame": window.frame, "idle": window.idle])
            } else {
                waits.append(item)
            }
        }
    }

    func shutdown() {
        guard !stopped else { return }
        stopped = true
        dialogTicket = nil
        for item in waits {
            item.reply.failure(.shutdown, "application exited before inspector wait completed", data: ["window": item.window])
        }
        waits.removeAll()
        for batch in batches {
            batch.reply.failure(.shutdown, "application exited before paced input completed", data: ["window": batch.key])
        }
        batches.removeAll()
        for window in windows.reversed() { window.finish() }
        windows.removeAll()
        mobilePages = nil
        for recording in recordings.values { recording.shutdown() }
        for recording in detached { recording.shutdown() }
        recordings.removeAll()
        detached.removeAll()
        writer.shutdown()
        server?.shutdown()
    }

    deinit { shutdown() }

    func quit(_ reason: QuitReason) {
        if !quitting { quitting = requestQuit?(reason) ?? true }
    }

    func acknowledge(_ ack: InspectionAcknowledgement, window: InspectionWindow, awaitFrame: Bool,
                     now: Double, timeout: Double, reply: InspectionReply) {
        guard reply.expectsResponse else { return }
        if awaitFrame && window.canPresent && !quitting {
            wait(for: .init(frame: window.frame &+ 1), in: window, now: now, timeout: timeout, ack: ack, reply: reply)
        } else {
            reply.success(ack.result(window, presented: false))
        }
    }

    private func wait(for condition: InspectionWait, in window: InspectionWindow, now: Double, timeout: Double,
                      ack: InspectionAcknowledgement, reply: InspectionReply) {
        let max = RuneInspectionProtocol.maxPendingWaits
        guard waits.count < max else {
            reply.failure(.overloaded, "too many pending inspector waits (limit \(max))", data: ["window": window.key])
            return
        }
        let fallback = window.canFallback ? now + (window.occluded ? 0 : InspectionWindow.fallbackDelay) : nil
        waits.append(InspectionPending(window: window.key, condition: condition, deadline: now + timeout,
                                      timeout: timeout, fallback: fallback, ack: ack, reply: reply))
    }

    private func requireShown(_ window: InspectionWindow, reply: InspectionReply) -> Bool {
        guard window.canPresent else {
            reply.failure(.window, "window \(window.key.debugDescription) is not currently shown", data: window.metadata)
            return false
        }
        return true
    }

    func dispatch(_ item: InspectionIncoming, at now: Double) {
        let req = item.request, reply = item.reply
        guard !stopped else { reply.failure(.shutdown, "application exited"); return }
        if mobile {
            switch req.method {
            case .resize:
                reply.failure(.window, "window.resize is not supported on mobile hosts")
                return
            case .foreground:
                reply.failure(.window, "window.foreground is not supported on mobile hosts")
                return
            case .recordStart, .recordStop:
                reply.failure(.recording, "live video recording is not supported on mobile hosts. Use snap or capture.save")
                return
            case .quit(true):
                reply.failure(.window, "quit is managed by the mobile OS lifecycle")
                return
            default: break
            }
        }
        switch req.method {
        case .hello: reply.success(summary(hello: true)); return
        case .windows: reply.success(summary(hello: false)); return
        case .quit(let confirm):
            guard confirm else {
                reply.failure(.guardRequired, "quit requires {\"confirm\": true} to terminate the application")
                return
            }
            reply.success(["quitting": true])
            quit(.user)
            return
        case .recordStop:
            let selected = req.window ?? defaultKey ?? open.first?.key
            guard let selected else { reply.failure(.recording, "no active recording found"); return }
            guard let recorder = recordings.removeValue(forKey: TextUTF8Key(selected)) else {
                reply.failure(.recording, "no active recording for window \(selected.debugDescription)", data: ["window": selected])
                return
            }
            detached.append(recorder)
            recorder.stop(reply)
            return
        default: break
        }
        guard let window = window(req.window) else {
            if let pages = mobilePages,
               let key = req.window ?? pages.first?.key,
               let page = pages.first(where: { TextUTF8Key.equalBytes($0.key, key) }) {
                if page.inputDenied {
                    switch req.method {
                    case .action, .input:
                        reply.failure(.inputDenied, "window \(key.debugDescription) denies synthetic inspector input")
                        return
                    default: break
                    }
                }
                reply.failure(.window, "window \(key.debugDescription) runtime is not initialized yet")
                return
            }
            let keys = mobilePages?.map(\.key) ?? open.map(\.key)
            let message = (req.window ?? defaultKey).map {
                "window \($0.debugDescription) not found (open: \(keys.joined(separator: ", ")))"
            } ?? "no open window available"
            reply.failure(.window, message, data: ["windows": keys, "frame": 0])
            return
        }
        let target = window.target
        func ack(_ result: InspectionAcknowledgement) {
            window.requestDraw()
            acknowledge(result, window: window, awaitFrame: req.awaitFrame, now: now, timeout: req.timeout, reply: reply)
        }
        switch req.method {
        case .tree: reply.success(target.inspectTree(window))
        case let .treeDiff(since, keys): reply.success(target.inspectDiff(window, since: since, allowKeys: keys))
        case let .find(query): reply.success(target.inspectFind(query, window: window))
        case let .action(action):
            guard !window.inputDenied else {
                reply.failure(.inputDenied, "window \(window.key.debugDescription) denies synthetic inspector actions",
                              data: window.metadata)
                return
            }
            guard !req.awaitFrame || requireShown(window, reply: reply) else { return }
            do {
                try target.inspectAction(action, window: window)
                ack(.action(action))
            } catch {
                let code = (error as? InspectionFailure)?.code ?? .actionRejected
                var data = window.metadata
                if code == .staleRevision {
                    data["expectedRevision"] = action.revision
                    data["currentRevision"] = target.inspectRevision
                    if action.revision == target.inspectRevision { data["pendingChanges"] = true }
                } else {
                    data["revision"] = action.revision
                    data["action"] = action.kind.rawValue
                }
                reply.failure(code, error.localizedDescription, data: data)
            }
        case let .captureSave(path, maxBytes, keys, buildID):
            let options = Runecap.Options(maxBytes: maxBytes, privacy: keys.isEmpty ? .strict : .allowlist(keys: keys),
                                          buildID: buildID)
            writer.save(window, path: path, options: options, reply: reply)
        case let .snap(path, rect):
            if requireShown(window, reply: reply) { writer.snap(window, path: path, rect: rect, reply: reply) }
        case let .input(events, paced):
            input(events, paced: !headless && !mobile && paced, window: window, now: now, awaitFrame: req.awaitFrame,
                  timeout: req.timeout, reply: reply)
        case let .wait(condition):
            guard reply.expectsResponse else { return }
            if target.inspectMatches(condition, window: window) {
                reply.success(["frame": window.frame, "window": window.key, "idle": window.idle, "matched": true])
            } else if req.timeout == 0 {
                reply.failure(.timeout, "wait condition not satisfied on window \(window.key.debugDescription)",
                              data: ["frame": window.frame, "window": window.key, "idle": window.idle])
            } else {
                wait(for: condition, in: window, now: now, timeout: req.timeout, ack: .matched, reply: reply)
            }
        case let .clock(mode, advance):
            if let mode {
                window.clock.set(mode)
                if mode == .wall {
                    window.lastWall = now
                    if !headless { window.nativeAnchor = (now, target.inspectClock) }
                    if window.animating && window.shown { window.requestDraw() }
                }
            }
            if let advance {
                do { try window.clock.queue(advance) }
                catch { reply.failure(.clock, error.localizedDescription, data: window.metadata); return }
                guard !req.awaitFrame || requireShown(window, reply: reply) else { return }
                if mobile { target.inspectStep(by: window.clock.take() ?? advance) }
                ack(.clock(advance))
            } else {
                reply.success(InspectionAcknowledgement.clock(nil).result(window, presented: false))
            }
        case let .resize(width, height):
            let size = Vec2(width, height)
            if let onResize = window.onResize { onResize(size) } else { target.inspectResize(size) }
            ack(.resize(size))
        case let .appearance(patch):
            target.inspectAppearance(patch, window: window)
            ack(.appearance)
        case .foreground(let confirm):
            if headless {
                reply.success(["window": window.key, "frame": window.frame, "foreground": false, "headless": true])
            } else if (backgroundLocked || window.backgroundLocked) && !confirm {
                reply.failure(.guardRequired, "window.foreground requires {\"confirm\": true} to release background activation lock",
                              data: ["window": window.key, "backgroundLocked": true])
            } else {
                backgroundLocked = false
                window.backgroundLocked = false
                window.foreground?()
                reply.success(["window": window.key, "frame": window.frame, "foreground": true, "backgroundLocked": false])
            }
        case let .recordStart(config):
            recordings = recordings.filter { _, value in
                if value.stopped && !value.finished { detached.append(value) }
                return !value.stopped
            }
            let recordingKey = TextUTF8Key(window.key)
            if recordings[recordingKey] != nil {
                reply.failure(.recording, "recording is already active for window \(window.key.debugDescription)", data: window.metadata)
            } else if recordings.count >= InspectionRecorder.maxSessions {
                reply.failure(.recording, "maximum of \(InspectionRecorder.maxSessions) concurrent recordings reached",
                              data: window.metadata)
            } else if requireShown(window, reply: reply) {
                do {
                    let recorder = try InspectionRecorder(window: window.key, size: target.inspectSize, scale: target.inspectScale,
                                                          config: config, now: now)
                    recordings[recordingKey] = recorder
                    recorder.start(reply)
                } catch {
                    reply.failure(.recording, error.localizedDescription, data: window.metadata)
                }
            }
        case .quit, .recordStop, .hello, .windows: break
        }
    }
}

private struct InspectionPending {
    let window: String
    let condition: InspectionWait
    let deadline: Double
    let timeout: Double
    var fallback: Double?
    let ack: InspectionAcknowledgement
    let reply: InspectionReply
}

enum InspectionAcknowledgement {
    case matched
    case input(Int)
    case action(InspectionAction)
    case clock(Double?)
    case resize(Vec2)
    case appearance

    func result(_ window: InspectionWindow, presented: Bool) -> InspectionObject {
        var row = window.metadata
        if presented && !window.headless { row["offscreen"] = window.offscreen }
        switch self {
        case .matched:
            row["idle"] = window.idle
            row["matched"] = true
            return row
        case .input(let count): row["dispatched"] = count
        case let .action(action):
            row["dispatched"] = true
            row["action"] = action.kind.rawValue
            row["revision"] = action.revision
            if presented { row["newRevision"] = window.target.inspectRevision }
        case let .clock(advance):
            row["mode"] = window.clock.mode.rawValue
            row["t"] = window.target.inspectClock
            row["anim_t"] = window.target.inspectAnimationTime
            guard let advance else { return row }
            row["advanced"] = advance
        case let .resize(size):
            row["width"] = size.x
            row["height"] = size.y
        case .appearance: row["dark"] = window.target.inspectDark
        }
        row["presented"] = presented
        return row
    }
}
#endif
