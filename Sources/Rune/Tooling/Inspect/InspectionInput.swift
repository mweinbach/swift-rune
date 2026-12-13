#if !os(WASI)
import Foundation

/// An outbound drag is scoped to one input request. The originating app's
/// sink completes the gesture on its next turn, including on cancellation.
private final class InspectionDrag {
    let source: InspectionWindow
    let item: DragItem
    let sink: DragEndSink
    var hovered: InspectionWindow?
    var point: Vec2?

    init(source: InspectionWindow, item: DragItem, sink: DragEndSink) {
        self.source = source
        self.item = item
        self.sink = sink
    }

    func leave() {
        hovered?.target.inspectDragLeave()
        hovered?.requestDraw()
        hovered = nil
        point = nil
    }

    func finish(_ outcome: DragOutcome, delivered: Bool = false) {
        if !delivered { leave() }
        sink.push(outcome)
        source.requestDraw()
    }
}

/// One live batch keeps its pointer state across select-window events and
/// deadline ticks. Timestamps are relative to the batch's first event.
final class InspectionBatch {
    var key: String
    let events: [ScriptStep]
    let start: Double
    let deadline: Double
    let awaitFrame: Bool
    let reply: InspectionReply
    var index = 0
    var dispatched = 0
    fileprivate var drag: InspectionDrag?
    let priorAppDrag: AppDragId?

    init(window: InspectionWindow, events: [ScriptStep], now: Double, timeout: Double,
         awaitFrame: Bool, reply: InspectionReply) {
        self.key = window.key
        self.events = events
        self.start = now
        self.deadline = now + timeout
        self.awaitFrame = awaitFrame
        self.reply = reply
        self.priorAppDrag = window.target.inspectAppDrag
    }

    var due: Double {
        guard index < events.count else { return deadline }
        return min(deadline, start + max(0, events[index].t - events[0].t))
    }

    func cancelDrag() {
        drag?.finish(.cancelled)
        drag = nil
    }
}

extension InspectionTarget {
    var inspectAppDrag: AppDragId? { inspectionRuntime.activeAppDrag()?.id() }

    func inspectCancelDrag(_ previous: AppDragId?) {
        if let id = inspectAppDrag, id != previous {
            _ = inspectionRuntime.cancelAppDragWith(escaped: false)
        }
    }

    func inspectLeaveWindow() -> Bool {
        let rt = inspectionRuntime
        guard rt.isAppDragging() || rt.hasAppDragHover else { return false }
        rt.pointerLeave(at: rt.currentTime)
        return true
    }

    func inspectDragLeave() {
        inspectionRuntime.dragFilesLeave(at: inspectClock)
    }

    func inspectShortcut(_ chord: Chord) -> Bool {
        let rt = inspectionRuntime
        guard rt.activeModalPath == nil, let registry = rt.shortcutRegistry else { return false }
        guard registry.dispatch(.init(key: chord.key, mods: chord.mods)) != .unhandled else { return false }
        rt.dirtyCommit(at: inspectClock, why: CommitWhy.input)
        return true
    }

    func inspectPreference(_ patch: HeadlessLivePreferences) {
        patch.apply(to: inspectionRuntime)
    }

    private func inspectDrag(_ drag: InspectionDrag, window: InspectionWindow, action: ScriptStep.Action,
                             point: Vec2, batch: InspectionBatch) -> Bool {
        let rt = inspectionRuntime
        let inside = rt.viewport.x <= 0 || rt.viewport.y <= 0
            || (point.x >= 0 && point.y >= 0 && point.x < rt.viewport.x && point.y < rt.viewport.y)
        let (files, allowed) = (drag.item.files, drag.item.operations)
        switch action {
        case .pointerLeave:
            drag.leave()
            rt.pointerLeave(at: inspectClock)
        case .move:
            if inside {
                switch (files.isEmpty, drag.item.text != nil) {
                case (false, true): rt.dragFilesAndText(files, at: point, allowed: allowed, at: inspectClock)
                case (false, false): rt.dragFiles(files, at: point, mods: .none, allowed: allowed, at: inspectClock)
                case (true, true): rt.dragText(at: point, allowed: allowed, at: inspectClock)
                case (true, false): break
                }
                drag.hovered = window
                drag.point = point
            } else {
                drag.leave()
            }
        case .up:
            batch.drag = nil
            guard inside else { drag.finish(.notAccepted); return true }
            switch (files.isEmpty, drag.item.text) {
            case (false, let text?):
                rt.dropFilesAndText(files, text: text, at: point, allowed: allowed, at: inspectClock)
            case (false, nil):
                rt.dropFiles(files, at: point, mods: .none, allowed: allowed, operation: nil, at: inspectClock)
            case (true, let text?):
                rt.dropText(text, at: point, allowed: allowed, at: inspectClock)
            case (true, nil):
                drag.finish(.notAccepted)
                return true
            }
            let outcome: DragOutcome
            switch drag.item.operations.resolve(.none) {
            case .move: outcome = .moved
            case .link: outcome = .linked
            case nil: outcome = .notAccepted
            default: outcome = .copied
            }
            drag.finish(outcome, delivered: true)
        case let .keyDown(event) where event.key == .escape:
            drag.finish(.escaped)
            batch.drag = nil
        default: return false
        }
        return true
    }

    func inspectEvent(_ step: ScriptStep, window: InspectionWindow, batch: InspectionBatch) throws {
        if try window.onEvent?(step) == true { return }
        let rt = inspectionRuntime
        switch step.action {
        case .menu(let selector):
            guard let fire = window.fireMenu else { throw MenuError.notRunning }
            try fire(selector)
        case .popupPick(let picked):
            try rt.resolvePopup(picked)
        case .fileDialogAnswer(let url):
            if rt.hasOpenFilesDialog() {
                try rt.resolveFileDialogFiles(url.map { [$0] }, at: inspectClock)
            } else if let pending = rt.takeFileDialog() {
                rt.answerFileDialog(pending.id, .success(url))
            } else {
                try rt.resolveFileDialog(url)
            }
        case .fileDialogFiles(let urls):
            try rt.resolveFileDialogFiles(urls, at: inspectClock)
        case .userPresence(let answer):
            try rt.resolveUserPresence(answer.result)
        case .prefer(let preferences):
            preferences.apply(to: rt)
        case .textScale(let scale):
            rt.setSystemTextScale(scale)
        case .selectWindow, .mark, .awaitKey:
            break
        case .power, .reopen, .clipboardChange, .service, .share, .quitRequest, .quitRequestWithReason,
             .closeRequest, .shortcut, .openFiles, .openUrl:
            throw InspectionFailure("live inspector does not support this input event", code: .input)
        default:
            var point = try window.pointer.point(in: rt, step)
            if case .up = step.action, case .relative(0, 0) = step.position {
                if let drag = batch.drag, drag.hovered === window, let at = drag.point { point = at }
                else if rt.isAppDragging(), !rt.ownsActiveAppDrag, let at = rt.pointer() { point = at }
            }
            if let drag = batch.drag, inspectDrag(drag, window: window, action: step.action, point: point, batch: batch) {
                return
            }
            window.pointer.input(in: rt, step, at: point, scale: rt.pixelScale)
            if batch.drag == nil, let start = rt.takeDragOut() {
                batch.drag = InspectionDrag(source: window, item: start.item, sink: rt.dragEndSink())
            }
        }
    }
}

extension InspectionSession {
    /// Deny the whole batch before a write reaches any window. Selection
    /// by itself and script control markers are non-mutating.
    func input(_ events: [ScriptStep], paced: Bool, window initial: InspectionWindow, now: Double,
               awaitFrame: Bool, timeout: Double, reply: InspectionReply) {
        var selected = initial.key, denied = initial.inputDenied, hasSwitch = false
        for event in events {
            switch event.action {
            case .mark, .awaitKey: continue
            case .selectWindow(let key):
                if let policy = deniesInspectionInput(key) {
                    selected = key
                    denied = policy
                }
                hasSwitch = true
            default:
                if denied {
                    reply.failure(.inputDenied, "window \(selected.debugDescription) denies synthetic inspector input",
                                  data: ["window": selected, "frame": initial.frame])
                    return
                }
            }
        }
        guard !awaitFrame || events.isEmpty || hasSwitch || initial.canPresent else {
            reply.failure(.window, "window \(initial.key.debugDescription) is not currently shown", data: initial.metadata)
            return
        }
        let batch = InspectionBatch(window: initial, events: events, now: now, timeout: timeout,
                                    awaitFrame: awaitFrame, reply: reply)
        if paced && !events.isEmpty {
            let max = RuneInspectionProtocol.maxPacedBatches
            guard batches.count < max else {
                reply.failure(.overloaded, "too many active paced input batches (limit \(max))", data: initial.metadata)
                return
            }
            batches.append(batch)
            pollInput(at: now)
        } else {
            dispatchBatch(batch, paced: false, now: now)
        }
    }

    func pollInput(at now: Double) {
        let pending = batches
        batches.removeAll(keepingCapacity: true)
        for batch in pending {
            if now >= batch.due { dispatchBatch(batch, paced: true, now: now) }
            else { batches.append(batch) }
        }
    }

    private func dispatchBatch(_ batch: InspectionBatch, paced: Bool, now: Double) {
        guard var current = window(batch.key) else {
            batch.cancelDrag()
            batch.reply.failure(.window, "window \(batch.key.debugDescription) closed during input", data: ["window": batch.key])
            return
        }
        do {
            while batch.index < batch.events.count {
                let step = batch.events[batch.index]
                if paced && step.t - batch.events[0].t > now - batch.start + 1e-9 { break }
                switch step.action {
                case .mark, .awaitKey: break
                case .selectWindow(let key):
                    guard let next = window(key) else {
                        let keys = open.map(\.key).joined(separator: ", ")
                        throw InspectionFailure("window \(key.debugDescription) not found (open: \(keys))", code: .input)
                    }
                    if current !== next {
                        batch.drag?.leave()
                        if current.target.inspectLeaveWindow() { current.requestDraw() }
                        current = next
                        batch.key = key
                    }
                default:
                    guard !current.inputDenied else {
                        throw InspectionFailure("window \(current.key.debugDescription) denies synthetic inspector input",
                                                code: .inputDenied)
                    }
                    try dispatchStep(step, target: current, batch: batch)
                    batch.dispatched += 1
                }
                batch.index += 1
                if quitting || current.closed { break }
            }
        } catch {
            batch.cancelDrag()
            current.target.inspectCancelDrag(batch.priorAppDrag)
            let code = (error as? InspectionFailure)?.code ?? .input
            batch.reply.failure(code, "event \(batch.index): \(error.localizedDescription)", data: current.metadata)
            return
        }
        if !quitting && !current.closed && batch.index < batch.events.count {
            if now >= batch.deadline {
                batch.cancelDrag()
                current.target.inspectCancelDrag(batch.priorAppDrag)
                let seconds = String(format: "%.3f", batch.deadline - batch.start)
                batch.reply.failure(.timeout, "paced input timed out after \(seconds)s on window \(current.key.debugDescription)",
                                    data: ["window": batch.key, "dispatched": batch.dispatched])
            } else {
                batches.append(batch)
            }
            return
        }
        batch.cancelDrag()
        if batch.dispatched == 0 {
            batch.reply.success(["window": current.key, "frame": current.frame, "dispatched": 0, "presented": true])
        } else {
            current.requestDraw()
            acknowledge(.input(batch.dispatched), window: current, awaitFrame: batch.awaitFrame, now: now,
                        timeout: max(0, batch.deadline - now), reply: batch.reply)
        }
    }

    private func dispatchStep(_ event: ScriptStep, target: InspectionWindow, batch: InspectionBatch) throws {
        func send(_ window: InspectionWindow) throws {
            try window.target.inspectEvent(event, window: window, batch: batch)
            window.requestDraw()
        }
        guard headless else {
            switch event.action {
            case .resize, .resizeDelta:
                guard !mobile && !target.mobile else {
                    throw InspectionFailure("resize is not supported on mobile hosts", code: .input)
                }
                switch event.action {
                case let .resizeDelta(dw, dh):
                    target.resizeStep(dw: dw, dh: dh)
                case let .resize(size):
                    guard size.x.isFinite, size.y.isFinite, (1...16_384).contains(size.x),
                          (1...16_384).contains(size.y) else {
                        throw InspectionFailure("window size must be between 1 and 16384", code: .input)
                    }
                    target.resizeExplicitly(size)
                default: break
                }
                target.requestDraw()
            default: try send(target)
            }
            return
        }
        let patch: HeadlessLivePreferences
        switch event.action {
        case .reopen, .power, .clipboardChange:
            for window in open { try send(window) }
            return
        case .quitRequest: quit(.user); return
        case .quitRequestWithReason(let reason): quit(reason); return
        case .prefer(let prefs): patch = .init(prefer: prefs)
        case .textScale(let scale): patch = .init(textScale: scale)
        case .shortcut(let chord):
            let order = [target] + open.filter { $0 !== target }
            guard let owner = order.first(where: { !$0.inputDenied && $0.target.inspectShortcut(chord) }) else {
                throw InspectionFailure("shortcut not found", code: .input)
            }
            owner.requestDraw()
            return
        case .menu(let selector):
            let order = [target] + open.filter { $0 !== target && !$0.inputDenied }
            try fireScriptMenu(selector, through: order.compactMap(\.fireMenu))
            for owner in order { owner.requestDraw() }
            return
        case .popupPick:
            try send(open.first { !$0.inputDenied && $0.target.inspectPopup } ?? target)
            return
        case .userPresence:
            try send(open.first { !$0.inputDenied && $0.target.inspectUserPresence } ?? target)
            return
        case .fileDialogAnswer, .fileDialogFiles:
            try send(open.first { !$0.inputDenied && $0.target.inspectFileDialog } ?? target)
            return
        default: try send(target); return
        }
        if let applyPreferences { applyPreferences(patch) }
        else { for window in open { window.target.inspectPreference(patch) } }
        for window in open { window.requestDraw() }
    }
}
#endif
