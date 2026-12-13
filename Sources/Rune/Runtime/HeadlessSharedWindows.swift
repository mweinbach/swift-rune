// crates/rune/src/runtime/shared_state/headless.rs
import Foundation

/// Secondary runtimes have their own clocks, trees and input state. Only
/// their model and invalidation revision are shared with their parent.
final class HeadlessWindow<State> {
    let key: String
    let handle: WindowHandle
    let runtime: Runtime<State>
    let keepRunning: Bool
    let releasesGpuWhenClosed: Bool
    let onCloseRequest: ((inout State, inout Tx) -> CloseResponse)?
    var hidden: Bool
    var closing = false

    init?(_ window: AnyWindowSpec, parent: Runtime<State>) {
        guard window.isShared, let entry = window.nativeHostEntry as? TypedHostedWindowEntry<State> else { return nil }
        let spec = entry.spec, options = spec.options
        key = window.key
        handle = window.handle
        keepRunning = spec.keepRunning
        releasesGpuWhenClosed = spec.releasesGpuWhenClosed && !spec.macosWindow.launcher
        onCloseRequest = spec.onCloseRequest
        hidden = !options.visible
        let scale = parent.pixelScale
        let size = options.physicalSize.map { Vec2(Float($0.0) / scale, Float($0.1) / scale) } ?? window.size
        let rt = Runtime(state: parent.state, viewport: size, pixelScale: scale,
                         systemDark: parent.systemDark, reducedMotion: parent.reducedMotion,
                         onKey: spec.appSpec.onKey, view: spec.appSpec.view)
        runtime = rt
        rt.headlessLifecycle = HeadlessLifecycle(secondary: true)
        rt.setWindowKey(window.key)
        rt.windowTitle = window.title
        rt.windowFocused = false
        rt.turnScope = parent.turnScope
        rt.motionNeedsCause = true
        rt.turnHooks = parent.turnHooks
        rt.fitHeight = spec.fitContentHeight
        rt.fitWindowState.anchor = spec.options.resizeAnchor
        rt.poll = spec.appSpec.poll
        rt.setOnClockChange(spec.appSpec.onClockChange)
        rt.setWindowPixels(options.position)
        rt.nativeMaterials = options.transparent
        rt.setMaxNativeMaterials(spec.maxNativeMaterials)
        rt.gpuLossPolicy = spec.gpuLossPolicy
        rt.setLiveVisible(!hidden)
        handle.updateVisibility(!hidden)
        rt.setHeadlessChrome(spec.chrome, titlebar: spec.titlebar,
                             borderless: options.borderless || spec.chrome.borderless)
        spec.configureRuntime?(rt)
        rt.sharedWindowSettings = SharedWindowSettings(spec)
        rt.seedSystemChrome(spec.systemChrome)
        rt.attachSystemChromeHandle(handle)
        rt.onWindowEvent = spec.onWindowEvent
        rt.installPointerMap(spec.pointerMap)
        rt.installPopupMenus(from: spec)
        if let keymap = spec.initialKeymap { rt.setKeymap(keymap) }
        rt.onEdrHeadroom = spec.onEdrHeadroom
        rt.onFrameLanded = spec.onFrameLanded
    }
}

extension HeadlessLifecycle {
    func attach(_ rt: Runtime<State>, startup: [AnyWindowSpec]) {
        rt.linkPrimarySharedState(owner: owner, waker: Waker())
        for spec in startup { _ = open(rt, spec) }
        drain(rt)
    }

    private func open(_ rt: Runtime<State>, _ spec: AnyWindowSpec) -> Bool {
        guard spec.isShared else { return false }
        let taken = TextUTF8Key.equalBytes(spec.key, rt.windowKey ?? "main")
            || windows.contains { TextUTF8Key.equalBytes($0.key, spec.key) }
        guard spec.admitOpen(keyTaken: taken),
              let window = HeadlessWindow(spec, parent: rt) else { return false }
        windows.append(window)
        return true
    }

    func window(_ key: String) -> HeadlessWindow<State>? {
        windows.first { !$0.hidden && TextUTF8Key.equalBytes($0.key, key) }
    }

    /// Hooks may themselves request focus, a close or another window.
    /// Bound the loop so that competing focus hooks yield to the next turn.
    func drain(_ rt: Runtime<State>) {
    guard rt.turnDepth == 0 else { return }
        guard let owner, !draining, !changingFocus else { return }
        draining = true
        defer { draining = false }
        for _ in 0..<8 {
            var changed = false
            if rt.sharedState == nil { rt.linkPrimarySharedState(owner: owner, waker: Waker()) }
            for pending in rt.takePendingSharedWindows() {
                if open(rt, pending) { changed = true }
            }
            for win in windows {
                for (_, request) in win.handle.takeHeadless() {
                    if handle(request, in: win, parent: rt) { changed = true }
                    if win.hidden && !win.keepRunning && request == .close { break }
                }
            }
            for win in windows where !win.hidden {
                switch win.runtime.takeHeadlessShell() {
                case .close:
                    close(rt, win)
                    changed = true
                case .quit:
                    rt.forwardHeadlessShell(.quit)
                    changed = true
                case .relaunch:
                    rt.forwardHeadlessShell(.relaunch)
                    changed = true
                case nil:
                    if win.runtime.takeUserCloseRequest() {
                        if requestClose(rt, win) { changed = true }
                    }
                }
            }
            for win in windows {
                if let request = win.runtime.takeFocusWindow() { rt.queueFocusWindow(request) }
            }
            if let request = rt.takeFocusWindow(), focus(rt, key: request.key) { changed = true }
            if !changed { break }
        }
    }

    private func handle(_ request: WindowHandleRequest, in win: HeadlessWindow<State>,
                        parent rt: Runtime<State>) -> Bool {
        switch request {
        case .open, .show:
            guard win.hidden else { return false }
            win.hidden = false
            win.handle.updateVisibility(true)
            win.runtime.setLiveVisible(true)
            win.runtime.markNeedsCommit(settle: true)
        case .hide:
            guard !win.hidden else { return false }
            hide(win)
        case .close:
            guard !win.hidden else { return false }
            close(rt, win)
        case .focus: return !win.hidden && focus(rt, key: win.key)
        case .setPosition(let x, let y): win.runtime.setWindowPixels((x, y))
        case .resize(let w, let h, _):
            win.runtime.setViewport(Vec2(w, h))
            win.runtime.noteHeadlessFrameLanded()
        case .center:
            win.runtime.noteHeadlessFrameLanded()
        case .setOuterFrame(let x, let y, let width, let height):
            win.runtime.setViewport(Vec2(width, height))
            _ = win.runtime.setWindowOrigin(Vec2(Float(x), Float(y)))
        case .setFrame(let request):
            if let size = request.size { win.runtime.setViewport(Vec2(size.0, size.1)) }
            if let origin = request.origin { _ = win.runtime.setWindowOrigin(Vec2(origin.0, origin.1)) }
            if request.notifies { win.runtime.noteHeadlessFrameLanded() }
        case .setTitle(let title): win.runtime.windowTitle = title
        case .opacity(let request): win.handle.setOpacityState(request.target)
        case .bindOpacity(let binding):
            if let initial = binding.peekF32() { win.handle.setOpacityState(initial) }
        case .setTransparent(let on):
            win.runtime.windowEffects.pendingTransparent = on
            win.runtime.applyOffscreenAppearance()
        default: return false
        }
        return true
    }

    private func hide(_ win: HeadlessWindow<State>) {
        win.runtime.retireHeadlessWindow()
        win.runtime.windowFocused = false
        win.hidden = true
        if win.releasesGpuWhenClosed { win.runtime.releaseHidden() }
        else { win.runtime.dropImages() }
        win.handle.updateVisibility(false)
        if let focused, TextUTF8Key.equalBytes(focused, win.key) { self.focused = nil }
    }

    func requestClose(_ rt: Runtime<State>, _ win: HeadlessWindow<State>) -> Bool {
        guard !win.hidden && !win.closing else { return false }
        if let request = win.onCloseRequest {
            var decision = CloseResponse.close
            win.runtime.update { state, tx in decision = request(&state, &tx) }
            if decision == .defer && win.runtime.slice2State.lastShellRequest != .close { return false }
        }
        close(rt, win)
        return true
    }

    func close(_ rt: Runtime<State>, _ win: HeadlessWindow<State>) {
        guard !win.hidden && !win.closing else { return }
        win.closing = true
        defer { win.closing = false }
        _ = win.runtime.dispatchClose()
        hide(win)
        if let request = win.runtime.takeFocusWindow() { rt.queueFocusWindow(request) }
        if let shell = win.runtime.takeHeadlessShell(), shell != .close { rt.forwardHeadlessShell(shell) }
        _ = win.runtime.takeUserCloseRequest()
        if !win.keepRunning {
            win.handle.markClosed()
            win.runtime.unlinkSharedState()
            windows.removeAll { $0 === win }
        }
    }

    func synchronizeFocus(_ rt: Runtime<State>, focused active: Bool, child: HeadlessWindow<State>? = nil) {
        guard owner != nil && !changingFocus else { return }
        let key = child?.key ?? rt.windowKey ?? "main"
        if active { _ = focus(rt, key: key) }
        else if let focused, TextUTF8Key.equalBytes(focused, key) { self.focused = nil }
    }

    private func focus(_ rt: Runtime<State>, key: String) -> Bool {
        guard !key.isEmpty, !changingFocus else { return false }
        let target: Runtime<State>
        if TextUTF8Key.equalBytes(key, rt.windowKey ?? "main") {
            guard !closed && reason == nil && rt.liveVisible else { return false }
            target = rt
        } else if let win = window(key) {
            target = win.runtime
        } else { return false }
        changingFocus = true
        defer { changingFocus = false }
        var changed = false
        if target !== rt && !closed && reason == nil && rt.windowFocused {
            rt.dispatchFocus(false)
            changed = true
        }
        for win in windows where !win.hidden && win.runtime !== target && win.runtime.windowFocused {
            win.runtime.dispatchFocus(false)
            changed = true
        }
        if !target.windowFocused {
            target.dispatchFocus(true)
            changed = true
        }
        focused = key
        return changed
    }
}

extension Runtime {
    public func sharedWindowKeys() -> [String] {
        headlessLifecycle?.windows.compactMap { $0.hidden ? nil : $0.key } ?? []
    }

    public func focusedWindowKey() -> String? {
        guard let host = headlessLifecycle, host.owner != nil else { return windowFocused ? windowKey : nil }
        if let key = host.focused, let window = host.window(key), window.runtime.windowFocused { return key }
        if let win = host.windows.first(where: { !$0.hidden && $0.runtime.windowFocused }) { return win.key }
        return !windowClosed && !quitted && liveVisible && windowFocused ? windowKey ?? "main" : nil
    }

    public func withWindow<R>(_ key: String, _ body: (Runtime<State>) throws -> R) rethrows -> R? {
        guard let host = headlessLifecycle else { return nil }
        host.drain(self)
        guard let win = host.window(key) else { return nil }
        let before = win.runtime.windowFocused
        win.runtime.syncSharedStateRevision()
        let peer = win.runtime.sharedStateLink as? SharedStatePeer<State>
        let alreadyBorrowed = peer?.borrowed ?? false
        peer?.borrowed = true
        defer {
            peer?.borrowed = alreadyBorrowed
            if before != win.runtime.windowFocused {
                host.synchronizeFocus(self, focused: win.runtime.windowFocused, child: win)
            }
            host.drain(self)
        }
        return try body(win.runtime)
    }

    @discardableResult public func requestCloseWindow(_ key: String) -> Bool {
        guard let host = headlessLifecycle else { return false }
        host.drain(self)
        guard let win = host.window(key) else { return false }
        defer { host.drain(self) }
        return host.requestClose(self, win)
    }

    func takeHeadlessShell() -> Shell? { takeShellRequest() }

    /// Takes the strongest pending close, quit or relaunch request once.
    public func takeShellRequest() -> Shell? {
        let shell = slice2State.lastShellRequest
        slice2State.lastShellRequest = nil
        closeWindowRequested = false
        quitRequested = false
        relaunchRequested = false
        return shell
    }

    func forwardHeadlessShell(_ shell: Shell) {
        slice2State.lastShellRequest = max(slice2State.lastShellRequest ?? shell, shell)
        if shell == .close { closeWindowRequested = true }
        else { quitRequested = true }
        if shell == .relaunch { relaunchRequested = true }
    }
}
