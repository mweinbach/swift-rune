import Foundation

/// Application-wide reader demand. This state is independent of AppKit so the
/// transitions and window registration rules can run on every host.
enum ApplicationAXAttribute: Int32, CaseIterable, Sendable {
    case manual, enhanced
}

enum ApplicationAXEvent: Sendable {
    case set(ApplicationAXAttribute, enabled: Bool, workspaceActive: Bool)
    case workspaceChanged(active: Bool)
}

enum ApplicationAXMode: Equatable, Sendable {
    case lazy
    case active(manual: Bool, enhanced: Bool)
    case heldByWorkspace

    var isActive: Bool { self != .lazy }

    func value(_ attribute: ApplicationAXAttribute) -> Bool {
        guard case .active(let manual, let enhanced) = self else { return false }
        return attribute == .manual ? manual : enhanced
    }

    /// An active VoiceOver or Switch Control session may hold demand after
    /// both flags clear. A workspace notification never initiates activation.
    mutating func apply(_ event: ApplicationAXEvent) -> Bool? {
        let previous = isActive
        switch event {
        case .set(let attr, let enabled, let workspaceActive):
            let manual = attr == .manual ? enabled : value(.manual)
            let enhanced = attr == .enhanced ? enabled : value(.enhanced)
            if manual || enhanced {
                self = .active(manual: manual, enhanced: enhanced)
            } else {
                self = previous && workspaceActive ? .heldByWorkspace : .lazy
            }
        case .workspaceChanged(let active):
            if self == .heldByWorkspace && !active { self = .lazy }
        }
        return previous == isActive ? nil : isActive
    }
}

/// Attribute getters can run on the calling accessibility thread. AppKit
/// windows only receive transitions on the main actor, outside the mode lock.
final class ApplicationAXRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var mode = ApplicationAXMode.lazy

    @MainActor
    final class Window {
        private var pinned = false
        private var active = false
        var workspaceChanged: (@MainActor () -> Void)?
        private let change: @MainActor (Bool) -> Void

        init(change: @escaping @MainActor (Bool) -> Void) {
            self.change = change
        }

        /// Once an assistive client queries a view itself, application-level
        /// changes must not withdraw that view's tree.
        func pin() { pinned = true }

        fileprivate func releasePin(ownedByApplication: Bool) -> Bool {
            guard pinned else { return false }
            pinned = false
            active = ownedByApplication
            return !ownedByApplication
        }

        fileprivate func synchronize(_ demand: Bool) {
            guard !pinned, demand != active else { return }
            active = demand
            change(demand)
        }
    }

    private struct WeakWindow {
        weak var window: Window?
    }

    @MainActor private var windows: [WeakWindow] = []

    func value(_ attribute: ApplicationAXAttribute) -> Bool {
        lock.withLock { mode.value(attribute) }
    }

    var isActive: Bool { lock.withLock { mode.isActive } }

    /// A view query while the application already owns accessibility
    /// must not leave a direct pin behind on a later return to lazy mode.
    @MainActor func pinDirectView(_ window: Window) -> Bool {
        lock.withLock {
            guard !mode.isActive else { return false }
            window.pin()
            return true
        }
    }

    /// Transfer ownership atomically with any concurrent system attribute
    /// changes. The caller delivers deactivation after releasing this lock.
    @MainActor func expireDirectView(_ window: Window) -> Bool {
        lock.withLock { window.releasePin(ownedByApplication: mode.isActive) }
    }

    @MainActor func register(_ window: Window) {
        windows.removeAll { $0.window == nil }
        guard !windows.contains(where: { $0.window === window }) else { return }
        windows.append(.init(window: window))
        window.synchronize(isActive)
    }

    @MainActor func receive(_ event: ApplicationAXEvent) {
        guard lock.withLock({ mode.apply(event) }) != nil else { return }
        synchronizeWindows()
    }

    func receiveFromSystem(_ event: ApplicationAXEvent) {
        guard lock.withLock({ mode.apply(event) }) != nil else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { synchronizeWindows() }
        } else {
            Task { @MainActor [weak self] in self?.synchronizeWindows() }
        }
    }

    @MainActor func notifyPinnedWorkspaceChange() {
        for entry in windows { entry.window?.workspaceChanged?() }
    }

    @MainActor private func synchronizeWindows() {
        windows.removeAll { $0.window == nil }
        // A callback may create a window or change the application setting.
        // Read the current value for each listener to avoid a stale outer event.
        for entry in windows { entry.window?.synchronize(isActive) }
    }
}
