import Foundation

extension Runtime {
    /// A real grab owns raw deltas. Headless Swift callers also use this
    /// event to exercise a declarative handler on hosts without a grab.
    func scriptPointerMotion(dx: Float, dy: Float, at now: Double) {
        if wallStart != nil || sync2921.pointerLock.wantsRawMotion {
            pointerMotion(dx: dx, dy: dy, at: now)
            return
        }
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        func preferred(_ path: String?) -> Int? {
            guard let path, let index = nodeByPath[path], pointerLockEligible(index) else { return nil }
            return index
        }
        guard let index = preferred(pressedPath) ?? preferred(focusedPath)
                ?? flatNodes.indices.first(where: pointerLockEligible),
              let handler = flatNodes[index].el.handlers.pointerLockHandler else { return }
        update(at: now) { state, tx in handler(&state, Vec2(dx, dy), &tx) }
    }

    func scriptMove(to point: Vec2, at now: Double) {
        let outside = viewport.x > 0 && viewport.y > 0 &&
            !(point.x >= 0 && point.y >= 0 && point.x < viewport.x && point.y < viewport.y)
        if outside && !pointerCaptured && !isAppDragging() { pointerLeave(at: now) }
        else { pointerMove(to: point, at: now) }
    }

    func scriptScroll(dx: Float, dy: Float, at point: Vec2, now: Double, scriptTime: Double?) {
        guard dx != 0 || dy != 0 else { return }
        scriptWheel(WheelEvent(dx: dx, dy: dy, precise: false), at: point, now: now, scriptTime: scriptTime)
    }

    func scriptWheel(_ input: WheelEvent, at point: Vec2, now: Double, scriptTime: Double? = nil) {
        var event = input
        // A script's own time follows the virtual clock. Live windows stamp
        // on the window's epoch, which can start well before its first frame.
        if wallStart == nil, event.time == nil, let scriptTime, scriptTime.isFinite {
            event.time = scriptTime
        }
        let scale = zoom()
        event.dx /= scale
        event.dy /= scale
        event.unroutedDy = event.unroutedDy.map { $0 / scale }
        InputTime.withVirtualInput(wallStart == nil) {
            wheel(event, at: point, now: now)
        }
    }
}

/// A menu item or shortcut belongs to the first application in probe order
/// that recognizes it. Disabled or ambiguous items still report their error.
func fireScriptMenu(_ item: String, through targets: [(_ item: String) throws -> Void]) throws {
    for fire in targets {
        do { try fire(item); return }
        catch MenuError.unknownItem, MenuError.notRunning, MenuError.unsupported { continue }
    }
    throw MenuError.unknownItem(item)
}

/// Pointer anchors are local to a window and survive across inspector batches.
/// Scripted and live events use the same zoom, drag, wheel and key handling.
struct ScriptPointer {
    var lastDown: Vec2 = .zero
    var dragTarget: Vec2?
    var resizeFrom: Vec2

    mutating func point<State>(in runtime: Runtime<State>, _ step: ScriptStep) throws -> Vec2 {
        if case .down = step.action { dragTarget = nil }
        let point: Vec2
        switch step.position {
        case .key(let k):
            point = try runtime.findShown(k)
        case let .toward(k, fraction):
            if dragTarget == nil {
                dragTarget = try runtime.findShown(k)
            }
            let target = dragTarget ?? lastDown
            point = Vec2(lastDown.x + (target.x - lastDown.x) * fraction, lastDown.y + (target.y - lastDown.y) * fraction)
        case let .xy(x, y):
            let zoom = runtime.zoom()
            point = Vec2(x / zoom, y / zoom)
        case .relative where step.action.usesCurrentPointer:
            point = runtime.pointer() ?? .zero
        case let .relative(dx, dy):
            point = Vec2(lastDown.x + dx, lastDown.y + dy)
        }
        switch step.action {
        case .down: lastDown = point
        case .up: dragTarget = nil
        default: break
        }
        return point
    }

    mutating func input<State>(in runtime: Runtime<State>, _ step: ScriptStep, at p: Vec2, scale: Float) {
        input(in: runtime, step, at: p, scale: scale, scriptTime: nil)
    }

    mutating func input<State>(in runtime: Runtime<State>, _ step: ScriptStep, at p: Vec2, scale: Float, scriptTime: Double?) {
        InputTime.withVirtualInput(runtime.wallStart == nil) {
            dispatch(in: runtime, step, at: p, scale: scale, scriptTime: scriptTime)
        }
    }

    private mutating func dispatch<State>(in runtime: Runtime<State>, _ step: ScriptStep, at p: Vec2, scale: Float, scriptTime: Double?) {
        // Input reaches the clock of the window's last drawn frame (`script_input`).
        let now = runtime.currentTime
        switch step.action {
        case .move:
            runtime.scriptMove(to: p, at: now)
        case .pointerLeave:
            runtime.pointerLeave(at: now)
        case let .down(button, mods):
            runtime.pointerDown(at: p, button: button, mods: mods, at: now)
        case let .up(button, mods):
            runtime.pointerUp(at: p, button: button, mods: mods, at: now)
        case let .pointerMotion(dx, dy):
            runtime.scriptPointerMotion(dx: dx, dy: dy, at: now)
        case .keyDown(let ev):
            runtime.keyDown(ev, at: now)
        case .keyRepeat(let ev):
            runtime.keyDown(ev, isRepeat: true, at: now)
        case .keyUp(let ev):
            _ = runtime.keyUp(ev, at: now)
        case .physical(let phys):
            _ = runtime.physicalInput(phys, at: now)
        case let .physicalKey(phys, fallback, baseChar):
            _ = runtime.physicalInput(phys, fallbackKey: fallback, baseChar: baseChar, at: now)
        case .paste(let clip):
            runtime.paste(clip, at: now)
        case .ime(let ev):
            _ = runtime.ime(ev, at: now)
        case let .scroll(dx, dy):
            runtime.scriptScroll(dx: dx, dy: dy, at: p, now: now, scriptTime: scriptTime)
        case .wheel(let ev):
            runtime.scriptWheel(ev, at: p, now: now, scriptTime: scriptTime)
        case .magnify(let ev):
            runtime.magnify(ev, at: p, now: now)
        case .rotate(let ev):
            runtime.rotate(ev, at: p, now: now)
        case .smartMagnify:
            runtime.smartMagnify(at: p, now: now)
        case let .fling(vx, vy):
            let zoom = runtime.zoom()
            runtime.fling(vx: vx / zoom, vy: vy / zoom, at: p, now: now)
        case .resize(let size):
            resizeFrom = size
            runtime.setViewport(size, pixelScale: scale)
        case let .resizeDelta(dw, dh):
            if dw == 0.0 && dh == 0.0 { resizeFrom = runtime.windowViewport() }
            runtime.setViewport(Vec2(max(1.0, resizeFrom.x + dw), max(1.0, resizeFrom.y + dh)), pixelScale: scale)
        case .windowFocus(let focused):
            runtime.windowFocus(focused, at: now)
        case .prefer(let prefs):
            prefs.apply(to: runtime)
        case .textScale(let scale):
            runtime.setSystemTextScale(scale)
        case let .focusKey(key, ring):
            runtime.scriptFocusKey(key, ring: ring, at: now)
        case .dragFiles(let urls):
            runtime.dragFiles(urls, at: p, at: now)
        case .dropFiles(let urls):
            runtime.dropFiles(urls, at: p, at: now)
        case .dragFilesLeave:
            runtime.fileDrop(.exited, at: now)
        case .menu, .shortcut, .mark, .awaitKey, .reopen, .power, .closeRequest, .quitRequest, .quitRequestWithReason,
             .clipboardChange, .service, .share, .openUrl, .openFiles, .popupPick, .fileDialogAnswer, .fileDialogFiles, .userPresence, .selectWindow:
            // Pool-level events (`run_headless_pool`): never reach one window's input.
            break
        }
    }
}
