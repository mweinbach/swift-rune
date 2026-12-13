#if os(Linux)
import CRuneDesktopServices
import Foundation
import RuneMotion

extension Runtime {
    /// Wayland can change the selected action or keyboard state without
    /// delivering another drag motion. Keep hover callbacks in sync even
    /// when the app has no explicit modifier handler.
    @discardableResult
    func dispatchLinuxModifiers(_ mods: Mods, refreshDrag: Bool, at now: Double) -> Bool {
        dispatchModifiers(mods, at: now)
        return refreshDrag && updateDragMods(mods, at: now)
    }
}

/// One destination per SDL window. The native queue owns protocol objects and
/// nonblocking pipes. The Swift reducer decides what to request and when it is
/// valid to finish the chosen operation.
final class LinuxWaylandFileDrops {
    typealias Machine = WaylandDropMachine
    private var seq = Seq()
    private var state: Machine.State = .idle
    private var waiting: FileDragId?
    private var token: UInt64 = 0
    private var bindingSeq = Seq()
    private(set) var binding = WaylandDropBinding.State.initial
    private let updateBinding: (UInt32, Bool) -> Bool

    init(updateBinding: @escaping (UInt32, Bool) -> Bool = {
        rune_wayland_drop_bind($0, $1 ? 1 : 0) != 0
    }) {
        self.updateBinding = updateBinding
    }

    /// The existing clipboard device and surface identity serve other input
    /// protocols. Only enable file and text offers while this tree needs them.
    func ready<State>(windowID: UInt32, runtime: Runtime<State>, at now: Double) {
        transition(.windowReady, windowID, runtime, now)
    }

    func sync<State>(windowID: UInt32, runtime: Runtime<State>, at now: Double, wall: Double) {
        guard runtime.viewCommitCount != 0, binding != .unavailable else { return }
        let active = runtime.activeDragOut != nil || runtime.pendingDragOutStart != nil ||
            runtime.hasPendingDropFinish() || runtime.appDragState.store.peek() != nil || state != .idle
        let key = WaylandDropBinding.SyncKey(
            commit: UInt64(runtime.viewCommitCount),
            modal: runtime.activeModalPath.flatMap(runtime.currentNodeIndex), activeDrag: active)
        if binding.needsSync(key) {
            let targets = active || runtime.onAppFileDrop != nil || runtime.onFileDrop != nil ||
                runtime.hasDropTargets() || runtime.hasDragOut()
            transition(.treeSynced(key: key, hasTargets: targets, now: wall), windowID, runtime, now)
        }
        if let deadline = binding.deadline, wall >= deadline, let attempt = binding.graceAttempt {
            transition(.graceDue(attempt: attempt, now: wall), windowID, runtime, now)
        }
    }

    private func transition<State>(_ event: WaylandDropBinding.Event, _ window: UInt32,
                                   _ runtime: Runtime<State>, _ now: Double) {
        let effects = WaylandDropBinding.step(seq: &bindingSeq, state: &binding, event: event)
        for effect in effects {
            switch effect {
            case .bind:
                if !updateBinding(window, true) {
                    _ = WaylandDropBinding.step(seq: &bindingSeq, state: &binding, event: .bindFailed)
                }
            case .leaveRuntimeDrag:
                reset(window, runtime, now)
            case .wakeAt:
                break // LinuxWindowSession waits on binding.deadline.
            case .unbind:
                _ = updateBinding(window, false)
            }
        }
    }

    private func reset<State>(_ window: UInt32, _ runtime: Runtime<State>, _ now: Double) {
        runtime.cancelPendingAsk()
        _ = runtime.takeDropFinishes()
        waiting = nil
        drive(.gone, window, runtime, .none, now)
        if runtime.fileDragSession.payload != nil || runtime.fileDropState.isHovering {
            _ = runtime.nativeDrop(.leave, at: .zero, at: now)
        }
    }

    func take<State>(windowID: UInt32, runtime: Runtime<State>, shown: Bool, mods: Mods, at now: Double) {
        switch binding {
        case .bound, .tearingDown: break
        default: return
        }
        if !shown && state != .idle { reset(windowID, runtime, now) }
        finishAsk(windowID, runtime, mods, now)
        var native = RuneWaylandDropEvent()
        for _ in 0..<128 {
            guard rune_wayland_drop_poll(windowID, &native) != 0 else { break }
            defer { rune_mime_free(native.payload) }
            if native.kind == RuneDropDisconnected {
                transition(.displayLost, windowID, runtime, now)
                break
            }
            if native.kind == RuneDropReset {
                reset(windowID, runtime, now)
                continue
            }
            if native.kind == RuneDropEnter {
                if !shown { native.muted = 1 }
                token = native.token
                waiting = nil
                runtime.cancelPendingAsk()
            }
            guard token == native.token, let event = Self.event(native, windowID) else { continue }
            drive(event, windowID, runtime, mods, now)
            finishAsk(windowID, runtime, mods, now)
        }
    }

    func close<State>(windowID: UInt32, runtime: Runtime<State>, at now: Double) {
        transition(.windowClosed, windowID, runtime, now)
    }

    func mayUseSDL(windowID: UInt32) -> Bool {
        // A detached tree (including the teardown grace period) cannot
        // inherit a drop if a view with targets mounts between begin and end.
        switch binding {
        case .readyUnbound, .tearingDown: return false
        default: return rune_wayland_owns_drop(windowID) == 0
        }
    }

    static func pending(windowID: UInt32) -> Bool {
        rune_wayland_drop_pending(windowID) != 0
    }

    private static func event(_ input: RuneWaylandDropEvent, _ window: UInt32) -> Machine.Event? {
        let attempt = AttemptToken(input.attempt)
        switch input.kind {
        case RuneDropEnter:
            var info = Machine.OfferInfo(
                id: input.offer, version: input.version,
                selectedAction: .fromWaylandMask(input.selected),
                sourceActions: input.has_allowed != 0 ? Machine.dragOperations(fromWaylandMask: input.allowed) : nil
            )
            for index in 0..<rune_mime_count(input.payload) {
                if let name = rune_mime_type(input.payload, index) { info.addMime(String(cString: name)) }
            }
            return .enter(serial: input.serial, surface: window, target: input.muted == 0 ? input.token : nil,
                          x: input.x, y: input.y, offer: info)
        case RuneDropMotion: return .motion(x: input.x, y: input.y)
        case RuneDropLeave: return .leave
        case RuneDropRelease: return .drop
        case RuneDropSelected: return .offerAction(offer: input.offer, action: .fromWaylandMask(input.selected))
        case RuneDropAllowed:
            return .offerSourceActions(offer: input.offer, actions: Machine.dragOperations(fromWaylandMask: input.allowed))
        case RuneDropReadTimeout: return .readComplete(attempt: attempt, outcome: .timedOut)
        case RuneDropReadError: return .readComplete(attempt: attempt, outcome: .error)
        case RuneDropReadTooLarge: return .readComplete(attempt: attempt, outcome: .tooLarge)
        case RuneDropReadBytes:
            var count = 0
            guard let data = rune_mime_bytes(input.payload, 0, &count) else {
                return .readComplete(attempt: attempt, outcome: .error)
            }
            return .readComplete(attempt: attempt, outcome: .bytes(Array(UnsafeBufferPointer(start: data, count: count))))
        case RuneDropDisconnected: return .gone
        default: return nil
        }
    }

    private func finishAsk<State>(_ window: UInt32, _ runtime: Runtime<State>, _ mods: Mods, _ now: Double) {
        for (id, action) in runtime.takeDropFinishes() where id == waiting {
            waiting = nil
            drive(.finishAsk(surface: window, token: token, action: action), window, runtime, mods, now)
        }
    }

    private func drive<State>(_ event: Machine.Event, _ window: UInt32, _ runtime: Runtime<State>,
                              _ mods: Mods, _ now: Double) {
        var response: Machine.Event?
        var claimed = true
        let effects = Machine.step(seq: &seq, state: &state, event: event)
        for effect in effects {
            switch effect {
            case .acceptOffer(let id, let serial, let mime):
                rune_wayland_drop_accept(window, id, serial, mime)
            case .setActions(let id, let copy):
                rune_wayland_drop_actions(window, id, copy ? 1 : 0, copy ? 1 : 0)
            case .setActionMask(let id, let actions, let preferred):
                rune_wayland_drop_actions(window, id, actions, preferred)
            case .startRead(let id, let attempt, let phase):
                rune_wayland_drop_read(window, id, attempt.rawValue, Machine.uriListMime,
                                       Machine.maxUriListBytes, UInt32(phase.timeout * 1000))
            case .startTextRead(let id, let mime, let attempt):
                rune_wayland_drop_read(window, id, attempt.rawValue, mime,
                                       Machine.maxTextDropBytes, UInt32(Machine.dropReadTimeout * 1000))
            case .cancelRead(let attempt): rune_wayland_drop_cancel_read(window, attempt.rawValue)
            case .finishOffer(let id):
                if claimed { rune_wayland_drop_finish(window, id) }
            case .destroyOffer(let id): rune_wayland_drop_destroy(window, id)
            case .flush: rune_wayland_drop_flush(window)
            case .enqueueStep(let surface, let generation, let step):
                guard surface == window, generation == token else { continue }
                let (phase, op) = Self.route(step, runtime: runtime, mods: mods, at: now)
                if phase == .enter || phase == .move {
                    let feedback = runtime.dropFeedback ?? DropFeedback(operation: op)
                    let mask = Machine.waylandActions(from: feedback)
                    response = .setFeedback(surface: surface, token: generation, accepted: op != nil,
                                            actions: mask.actions, preferred: mask.preferred)
                } else if phase == .drop {
                    claimed = op != nil
                    if case .awaitingFinish = state {
                        if claimed, runtime.hasPendingDropFinish() {
                            waiting = FileDragId(nonZero: runtime.fileDragSession.nextId)
                        } else {
                            response = .finishAsk(surface: window, token: generation, action: nil)
                        }
                    }
                }
            }
        }
        if let response { drive(response, window, runtime, mods, now) }
    }

    static func route<State>(_ step: Machine.FileStep, runtime: Runtime<State>, mods: Mods,
                             at now: Double) -> (NativeDropPhase, DragOperation?) {
        func send(_ phase: NativeDropPhase, _ location: Machine.Location, _ files: [URL] = [],
                  text: String? = nil) -> (NativeDropPhase, DragOperation?) {
            let point = runtime.inputPoint(fromWindow: Vec2(location.x, location.y))
            let op = runtime.nativeDrop(
                phase, at: point, files: files.map { DroppedFile(url: $0) }, text: text,
                meta: FileDragMeta(mods: mods, allowed: location.allowed, selected: location.operation), at: now
            )
            return (phase, op)
        }
        func copy(_ x: Float, _ y: Float) -> Machine.Location {
            .init(x: x, y: y, allowed: .copy, operation: nil)
        }
        switch step {
        case .enter(let paths, let x, let y): return send(.enter, copy(x, y), paths.map { URL(fileURLWithPath: $0) })
        case .move(let x, let y): return send(.move, copy(x, y))
        case .drop(let paths, let x, let y): return send(.drop, copy(x, y), paths.map { URL(fileURLWithPath: $0) })
        case .enterWith(let urls, let location): return send(.enter, location, urls)
        case .enterTextWith(let location): return send(.enter, location, text: "")
        case .moveWith(let location): return send(.move, location)
        case .dropWith(let urls, let location): return send(.drop, location, urls)
        case .dropTextWith(let text, let location): return send(.drop, location, text: text)
        case .leave: return send(.leave, copy(0, 0))
        }
    }
}
#endif
