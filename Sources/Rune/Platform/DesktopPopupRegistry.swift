#if os(Linux) || os(Windows)
import Foundation
#if os(Linux)
import CRuneLinux
typealias PopupParentEvent = RuneLinuxEvent
#else
import CRuneWin32
typealias PopupParentEvent = RuneWinEvent
#endif

@MainActor
protocol DesktopPopupSurface: PopupNativeSurface {
    func parentInput(_ event: PopupParentEvent) -> Bool
    func poll(at now: Double) -> Int32
}

extension DesktopPopupSurface {
    func poll(at now: Double) -> Int32 { .max }
}

/// The native window stays on its UI thread. Public, sendable WindowHandles never
/// carry an HWND, SDL_Window or borrowed pointer into a destroyed backing store.
@MainActor
final class DesktopPopupRegistry: PopupSurfaceFactory {
    private static var roots: [ObjectIdentifier: DesktopPopupRegistry] = [:]

    private final class Observation {
        weak var host: PopupHost?
        init(_ host: PopupHost) { self.host = host }
    }

    private weak var parent: WindowHandle?
    let wake: Waker
    let window: OpaquePointer
    #if os(Linux)
    let popupGroup: OpaquePointer?
    private let serialObserver = LinuxSerialObserver()
    private var nativeGeneration: UInt64 = 0
    var seatRemoval: (epoch: UInt64, seat: UInt32)? { serialObserver.seatRemoval }
    private var recordedEpoch: UInt64?
    #endif
    private var observations: [Observation] = []
    private var lastInput: PopupSerial?
    private(set) var latestInput: PopupSerial? {
        get {
            #if os(Linux)
            guard seatRemoval?.epoch == recordedEpoch else { return nil }
            #endif
            return lastInput
        }
        set {
            #if os(Linux)
            recordedEpoch = seatRemoval?.epoch
            #endif
            lastInput = newValue
        }
    }
    private var inputSequence: UInt64 = 0
    private var pumping = false
    private var hosts: [PopupHost] { observations.compactMap(\.host) }
    var hasPopups: Bool { observations.contains { $0.host?.hasLivePopups == true } }

    private init(parent: WindowHandle, window: OpaquePointer, wake: Waker) {
        self.parent = parent
        self.window = window
        self.wake = wake
        #if os(Linux)
        popupGroup = rune_linux_popups_connect(window)
        serialObserver.attach(to: popupGroup)
        #endif
    }

    static func connect(_ parent: WindowHandle, window: OpaquePointer, wake: Waker) {
        disconnect(parent)
        roots[ObjectIdentifier(parent)] = DesktopPopupRegistry(parent: parent, window: window, wake: wake)
    }

    static func disconnect(_ parent: WindowHandle) {
        guard let registry = roots.removeValue(forKey: ObjectIdentifier(parent)) else { return }
        let hosts = registry.hosts
        registry.observations.removeAll()
        registry.parent = nil
        for host in hosts.reversed() { host.closeParent(reason: .parentClosed) }
        #if os(Linux)
        withExtendedLifetime(registry.serialObserver) {
            rune_linux_popups_disconnect(registry.popupGroup)
        }
        #endif
    }

    static func attachment(_ parent: WindowHandle) -> DesktopPopupRegistry? {
        guard let root = roots[ObjectIdentifier(parent)], root.parent === parent else { return nil }
        return root
    }

    func observe(_ host: PopupHost) {
        forget(host)
        observations.append(Observation(host))
        wake.wake()
    }

    func forget(_ host: PopupHost) {
        let oldCount = observations.count
        observations.removeAll { $0.host == nil || $0.host === host }
        if observations.count != oldCount { wake.wake() }
    }

    func record(_ kind: PopupInputKind, seat: UInt32 = 0, serial: UInt32? = nil) {
        inputSequence = max(1, inputSequence &+ 1)
        latestInput = PopupSerial(seat: seat, serial: serial ?? UInt32(truncatingIfNeeded: inputSequence),
                                  generation: inputSequence, kind: kind)
    }

    #if os(Linux)
    func pumpNativeEvents() {
        rune_linux_popups_pump(popupGroup)
        var input = RuneLinuxPopupInput()
        guard rune_linux_popups_latest(popupGroup, &input) else {
            if rune_linux_popups_wayland(popupGroup) { latestInput = nil }
            return
        }
        guard input.generation != nativeGeneration else { return }
        nativeGeneration = input.generation
        let kind: PopupInputKind = input.kind == RunePopupKeyboard ? .keyboard
            : (input.kind == RunePopupTouch ? .touch : .pointer)
        record(kind, seat: input.seat, serial: input.serial)
    }
    #endif

    func parentDeactivated() {
        latestInput = nil
        for host in hosts.reversed() { host.parentDeactivated() }
    }

    func parentHidden() {
        latestInput = nil
        for host in hosts.reversed() {
            host.invalidateSerials()
            host.dismissAll(reason: .parentClosed)
        }
    }

    func refreshGeometry() {
        for host in hosts { host.refreshGeometry() }
    }

    func outsideClick() {
        for host in hosts.reversed() { host.outsideClick() }
    }

    var keyboardTarget: (any DesktopPopupSurface)? {
        hosts.reversed().lazy.compactMap { $0.keyboardTarget as? any DesktopPopupSurface }.first
    }

    func keyboardInput(_ event: PopupParentEvent, escape: Bool) -> Bool? {
        for host in hosts.reversed() {
            if escape && host.escape() { return true }
            if let surface = host.keyboardTarget as? any DesktopPopupSurface { return surface.parentInput(event) }
        }
        return nil
    }

    /// Linux shares the SDL wait with popup timers and Wayland events. Bound the
    /// next wait to the earliest requested animation frame or pending buffer retry.
    @discardableResult
    func pumpPopups() -> Int32 {
        guard !pumping else { return .max }
        #if os(Linux)
        pumpNativeEvents()
        #endif
        guard !observations.isEmpty else { return .max }
        pumping = true
        defer { pumping = false }
        observations.removeAll { $0.host == nil }
        var wait = Int32.max
        #if os(Linux)
        wait = rune_linux_popups_repeat_wait(popupGroup)
        #endif
        let now = ProcessInfo.processInfo.systemUptime
        for host in hosts {
            for id in host.liveIds {
                guard let surface = host.surface(id) as? any DesktopPopupSurface else { continue }
                wait = min(wait, surface.poll(at: now))
            }
        }
        return wait
    }

    func make<State>(host: PopupHost, id: PopupId, spec: PopupSpec, grab: PopupSerial?,
                     content: AppSpec<State>) throws -> any PopupNativeSurface {
        guard let parent, Self.attachment(parent) === self else { throw PopupFallbackReason.parentWindowUnavailable }
        #if os(Linux)
        return try LinuxPopupSurface(root: self, host: host, id: id, spec: spec, grab: grab, content: content)
        #else
        return try WindowsPopupSurface(root: self, host: host, id: id, spec: spec, grab: grab, content: content)
        #endif
    }
}
#endif
