#if os(macOS)
import AppKit
import Foundation

/// AppKit runs one event queue even for windows whose state types differ.
/// All inspection requests and callbacks run there. A request wakes an
/// idle application without ordering any of its windows to the front.
@MainActor
final class MacOSInspectionHost {
    private struct Entry {
        weak var window: NSWindow?
        weak var inspected: InspectionWindow?
    }
    private var entries: [Entry] = []
    private let deadline = InspectionWakeDeadline()
    private let gate = WakeGate()
    private var session: InspectionSession?
    private var terminating = false
    private var restorePolicy: NSApplication.ActivationPolicy?
    private var wake: @Sendable () -> Void = {}
    var backgroundLocked: Bool { session?.backgroundLocked == true }

    static func start(_ args: ToolingArgs, accessory: Bool) throws -> MacOSInspectionHost? {
        guard args.inspectSocket != nil else { return nil }
        let host = MacOSInspectionHost()
        let gate = host.gate
        let wake: @Sendable () -> Void = { [weak host] in
            gate.wake {
                DispatchQueue.main.async { [weak host] in
                    gate.clear()
                    host?.pump()
                }
                return true
            }
        }
        host.wake = wake
        host.session = try InspectionSession.native(args, wake: wake)
        if host.backgroundLocked { host.restorePolicy = accessory ? .accessory : .regular }
        return host
    }

    func attach<State>(key: String, runtime: Runtime<State>, shared: AppShared<State>?,
                       options: WindowOptions, window: NSWindow, compositor: AnyCompositor<State>?,
                       externalGpu: ExternalGpu?,
                       redraw: @escaping @MainActor () -> Void) -> InspectionWindow? {
        guard let session else { return nil }
        let inspected = session.attachNative(
            key: key, runtime: runtime, shared: shared, options: options, compositor: compositor,
            acquire: {
                if let externalGpu { return try OffscreenGPURenderer(gpu: externalGpu) }
                return try OffscreenGPURenderer.selected(for: ToolingArgs())
            },
            redraw: { [weak window] in
                guard let window, window.isVisible, !WindowCoverWatch.occluded(window) else { return }
                DispatchQueue.main.async { redraw() }
            },
            resize: { [weak window] size in
                window?.setContentSize(NSSize(width: CGFloat(size.x), height: CGFloat(size.y)))
            },
            foreground: { [weak self, weak window] in
                guard let window else { return }
                if let self, let policy = self.restorePolicy {
                    self.restorePolicy = nil
                    let app = NSApplication.shared
                    app.setActivationPolicy(policy)
                    if policy == .regular { RuneDefaultMacMenus.promote(app) }
                }
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
                NSApplication.shared.activate(ignoringOtherApps: true)
            })
        entries.append(.init(window: window, inspected: inspected))
        wake()
        return inspected
    }

    func presented(_ window: InspectionWindow?) {
        guard let window, !window.closed, let session else { return }
        let wall = RuneExecutionContext.hostUptime
        window.presented(at: wall)
        session.poll(at: wall)
        deadline.schedule(session.nextDeadline, wake: wake)
    }

    private func pump() {
        guard let session, !terminating, !entries.isEmpty else { return }
        entries.removeAll { entry in
            guard let inspected = entry.inspected, !inspected.closed else { return true }
            guard let window = entry.window else { inspected.finish(); return true }
            inspected.visible = window.isVisible && !window.isMiniaturized
            inspected.occluded = WindowCoverWatch.occluded(window)
            return false
        }
        session.drain(at: RuneExecutionContext.hostUptime)
        if session.quitting {
            terminating = true
            NSApplication.shared.terminate(nil)
            return
        }
        session.poll(at: RuneExecutionContext.hostUptime)
        deadline.schedule(session.nextDeadline, wake: wake)
    }

    func shutdown() {
        deadline.schedule(nil, wake: wake)
        session?.shutdown()
        session = nil
        entries.removeAll()
    }
}
#endif
