// SPDX-License-Identifier: MIT
import Foundation
#if os(Linux)
import CRuneLinux
#endif

/// Owns the display subscription for one native event loop. Display-change
/// callbacks stop with their window. Display-close callbacks outlive a
/// window and run in registration order while the display is still valid.
@MainActor
internal final class DesktopDisplayRun {
    typealias Snapshot = @MainActor () -> [DisplayInfo]?
    typealias Delivery = @MainActor ([DisplayEvent]) -> Bool

    private let queue: DisplayQueueRegistry
    private let read: Snapshot
    private var initial: [DisplayInfo]?
    private var watch: DisplayWatch
    private let optionalFirstRead: Bool
    private var listeners: [Delivery] = []
    private var shutdown: [() -> Void] = []
    private var dirty = false
    private var closed = false
    private var delivering = false
    private var displayWake = WaylandWakeScheduler.State.inactive
    private var releaseDisplayWake: (() -> Void)?
    #if os(macOS)
    private var macObserver: MacDisplayWatch?
    #endif

    init(initial: [DisplayInfo]? = nil, queue: DisplayQueueRegistry = .shared,
         optionalFirstRead: Bool = false, read: @escaping Snapshot) {
        self.queue = queue
        self.watch = DisplayWatch(queue: queue)
        self.optionalFirstRead = optionalFirstRead
        self.initial = initial
        self.read = read
        queue.reopenForRun()
        if let initial { queue.setCachedDisplays(initial) }
    }

    #if os(macOS) || os(Linux) || os(Windows)
    convenience init(initial: [DisplayInfo]? = nil) {
        #if os(Linux)
        let optional = rune_linux_is_wayland()
        #else
        let optional = false
        #endif
        self.init(initial: initial, optionalFirstRead: optional, read: { try? DesktopDisplays.connected() })
    }
    #endif

    func attach<State>(
        app: App<State>, runtime: Runtime<State>,
        now: @escaping @MainActor () -> Double?,
        redraw: @escaping @MainActor () -> Void
    ) {
        let close = app.onDisplayCloseHook
        guard let hook = app.onDisplaysHook else {
            add(nil, onClose: close)
            return
        }
        add({ [weak runtime] events in
            guard let runtime, let time = now() else { return false }
            runtime.update(at: time) { state, tx in hook(&state, events, &tx) }
            redraw()
            return true
        }, onClose: close)
    }

    func add(_ listener: Delivery?, onClose: (() -> Void)? = nil) {
        guard !closed else { return }
        if let onClose { shutdown.append(onClose) }
        guard let listener else { return }
        listeners.append(listener)
        guard !watch.isStarted else { return }
        #if os(macOS)
        if macObserver == nil {
            macObserver = MacDisplayWatch { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    self?.markDirty()
                    self?.drain()
                }
            }
        }
        #endif
        dirty = true
    }

    func markDirty() {
        if !closed { dirty = true }
    }

    /// A native change may arrive while enumerating. Clear the queued
    /// edge before the read and keep any later edge for the next turn.
    func drain() {
        guard !closed, !delivering else { return }
        delivering = true
        defer { delivering = false }
        if displayWake == .wakeQueued {
            _ = WaylandWakeScheduler.step(state: &displayWake, event: .wakeReceived)
        }
        if queue.hasWatches() { queue.dispatchPending() }
        guard dirty, !closed else { return }
        dirty = false
        #if os(macOS)
        macObserver?.clearQueued()
        #endif
        #if os(Linux) || os(Windows)
        if listeners.isEmpty && DesktopPointerHub.shared.watching, let snapshot = read() {
            DesktopPointerHub.shared.updateDisplays(snapshot)
        }
        #endif
        guard !listeners.isEmpty else {
            // An unobserved topology can still be queried by displays().
            queue.setCachedDisplays([])
            watch = DisplayWatch(queue: queue)
            initial = nil
            return
        }
        guard let snapshot = read() else { return }
        #if os(Linux) || os(Windows)
        DesktopPointerHub.shared.updateDisplays(snapshot)
        #endif
        let events: [DisplayEvent]
        if !watch.isStarted {
            if optionalFirstRead {
                events = watch.seedFromOptionalFirstRead(initial: initial, firstRead: snapshot) { queue.cachedDisplays() }
            } else {
                events = watch.seedFromFirstRead(initial: initial, firstRead: snapshot)
            }
            initial = nil
        } else {
            events = watch.applySnapshot(snapshot)
        }
        guard !events.isEmpty else { return }
        // Callbacks may synchronously open another window. New listeners
        // receive future changes and never a partially delivered snapshot.
        let active = listeners
        var expired = [Int]()
        for (index, callback) in active.enumerated() {
            if closed { return }
            if !callback(events) { expired.append(index) }
        }
        if !closed {
            for index in expired.reversed() { listeners.remove(at: index) }
        }
    }

    /// A handler or draw may have filled an app's Wayland queue after this
    /// turn's drain. Request one more turn before the host blocks. GTK
    /// layer surfaces have a separate display and GLib readiness source.
    func aboutToWait(setWakeOnRead: @escaping (Bool) -> Bool, wake: () -> Void) -> Bool {
        guard !closed else { return true }
        let pending = queue.hasWatches() && queue.hasPending()
        guard !closed else { return true }
        let effects = WaylandWakeScheduler.step(
            state: &displayWake, event: .aboutToWait(
                wakeOnRead: queue.hasWatches(), hasPendingEvents: pending))
        var armed = true
        for effect in effects {
            switch effect {
            case .setWakeOnRead(true):
                if setWakeOnRead(true) {
                    releaseDisplayWake = { _ = setWakeOnRead(false) }
                } else {
                    displayWake = .inactive
                    armed = false
                }
            case .setWakeOnRead(false):
                releaseDisplayWake?()
                releaseDisplayWake = nil
            case .sendWake:
                wake()
            }
        }
        return armed
    }

    func finish() {
        guard !closed else { return }
        closed = true
        _ = WaylandWakeScheduler.step(state: &displayWake, event: .exiting)
        releaseDisplayWake?()
        releaseDisplayWake = nil
        #if os(macOS)
        macObserver?.stop()
        macObserver = nil
        #endif
        queue.closeAll()
        listeners.removeAll()
        let callbacks = shutdown
        shutdown.removeAll()
        for callback in callbacks { callback() }
    }
}
