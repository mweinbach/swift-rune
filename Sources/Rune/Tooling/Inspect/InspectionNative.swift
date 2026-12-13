#if os(macOS) || os(Windows) || os(Linux)
import Foundation

extension InspectionSession {
    @MainActor
    static func native(_ args: ToolingArgs, wake: @escaping @Sendable () -> Void) throws -> InspectionSession? {
        guard let path = args.inspectSocket else { return nil }
        try args.validateInspectionArguments()
        let server = try InspectionServer(path: path, wake: Waker(wake))
        let session = InspectionSession(server: server, defaultKey: args.windowName, headless: false,
                                        backgroundLocked: args.inspectBackground)
        currentNative = session
        return session
    }

    @discardableResult
    func attachNative<State>(key: String, runtime: Runtime<State>, shared: AppShared<State>?,
                             options: WindowOptions, compositor: AnyCompositor<State>? = nil,
                             acquire: @escaping () throws -> OffscreenGPURenderer? = {
                                 try OffscreenGPURenderer.selected(for: ToolingArgs())
                             }, restoreContext: @escaping () -> Void = {},
                             redraw: @escaping () -> Void,
                             resize: @escaping (Vec2) -> Void, foreground: @escaping () -> Void) -> InspectionWindow {
        let window = InspectionWindow(key: key, target: runtime,
                                      inputDenied: options.inspectDenyInput, headless: false)
        // Inspectors can pause wall time, so event handlers use the frame
        // clock instead of reconstructing it from an absolute wall origin.
        runtime.wallStart = nil
        let surface = InspectionSurface(runtime, compositor: compositor, acquire: acquire)
        window.compositorAnimating = { surface.animating }
        window.drawSurface = { now, dt, readback in
            defer { restoreContext() }
            return try surface.draw(at: now, dt: dt, readback: readback)
        }
        window.visible = options.visible
        window.onResize = resize
        window.onRedraw = redraw
        window.foreground = foreground
        if let shared {
            window.fireMenu = { try AppMenuBridge.fire($0, for: shared) }
            window.setScheme = { shared.requestColorScheme($0) }
        }
        register(window)
        return window
    }
}

extension OverlayHandle {
    /// Native overlay requests stay in the runtime during inspection. In
    /// particular the server can answer them while the panel is suspended.
    @MainActor
    func attachOverlayInspectionIfNeeded(_ requested: InspectionSession? = nil) {
        guard fileDialogs.inspector == nil, let session = requested ?? InspectionSession.currentNative,
              !session.stopped, isConnected else { return }
        let wake = runtime.waker
        let inspected = session.attachNative(
            key: name, runtime: runtime, shared: nil, options: .init(visible: isVisible),
            redraw: { wake.wake() },
            resize: { [weak self] in self?.resize($0) },
            foreground: {})
        inspected.overlay = { [weak self] in
            guard let self, self.isConnected else { return nil }
            return self.withLockedRuntime { _ in
                InspectionWindow.OverlaySnapshot(frame: self.surfaceStats.frameCount, shown: self.isVisible,
                    suspended: self.fileDialogs.suspended, idle: self.isIdle)
            }
        }
        inspected.onEvent = { [weak self] step in
            let files: [URL]?
            switch step.action {
            case .fileDialogAnswer(let url): files = url.map { [$0] }
            case .fileDialogFiles(let urls): files = urls
            default: return false
            }
            guard let self, self.isConnected, self.withLockedRuntime({ runtime in
                (self.isVisible || self.fileDialogs.suspended) &&
                self.fileDialogs.answerFromInspector(files, on: runtime)
            }) else { throw FileDialogError("no file dialog is open") }
            return true
        }
        fileDialogs.inspector = inspected
    }
}

#endif

#if !os(WASI)
/// A native or mobile host can sleep indefinitely. Timed waits and paced
/// input need one independent wall-clock wake, including when the inspected
/// window is hidden or its own animation clock is frozen.
final class InspectionWakeDeadline {
    private var due: Double?
    private var task: Task<Void, Never>?

    func schedule(_ deadline: Double?, wake: @escaping @Sendable () -> Void) {
        let now = RuneExecutionContext.hostUptime
        if let due, let deadline, due <= deadline, due > now { return }
        task?.cancel()
        task = nil
        due = deadline
        guard let deadline else { return }
        let ns = UInt64(min(max(0, deadline - now), 86_400) * 1e9)
        task = Task.detached {
            do { try await Task.sleep(nanoseconds: ns) }
            catch { return }
            if !Task.isCancelled { wake() }
        }
    }

    deinit { task?.cancel() }
}
#endif
