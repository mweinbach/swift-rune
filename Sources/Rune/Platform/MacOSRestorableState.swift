import Foundation
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

// =============================================================================
// macOS Window Restorable State
// (`platform/macos/restorable_state.rs`, `window/handle.rs`, `window/spec/options.rs`,
//  `window/host/create/{mod,plan}.rs`, commits `067559462`, `5d76e94d1`)
// =============================================================================

extension MacWindowOptions {
    /// Restores opaque AppKit state captured by `WindowHandle.restorableState()` before first
    /// order-in so the window reopens on its saved macOS Space when it still exists
    /// (`MacWindowOptions::restorable_state`).
    ///
    /// Explicit bounds (`WindowOptions`, `App.logicalPosition`, `App.windowPlacement`, and
    /// `onWindow` adjustments) are re-applied afterward and win over archived geometry. Applied
    /// once on initial creation; empty or invalid bytes and other platforms ignore it.
    public func restorableState(_ bytes: [UInt8]) -> MacWindowOptions {
        var copy = self
        copy.restorableState = bytes.isEmpty ? nil : bytes
        return copy
    }

    /// Whether non-empty restorable state bytes are configured (`has_restorable_state`).
    public var hasRestorableState: Bool {
        guard let bytes = restorableState else { return false }
        return !bytes.isEmpty
    }
}

/// Pure macOS window-creation decisions for restorable state (`window/host/create/plan.rs`).
public enum MacOSRestorableStatePlan {
    /// Whether the first native show is deferred until after `restoreStateWithCoder:` runs on
    /// the still-hidden `NSWindow` (`macos_defers_initial_show`).
    ///
    /// Only ordinary windows with restorable state defer; non-activating panels manage their own
    /// order-in (and never restore a Space).
    public static func defersInitialShow(nonactivatingPanel: Bool, hasRestorableState: Bool) -> Bool {
        !nonactivatingPanel && hasRestorableState
    }
}

/// Side table backing `WindowHandle.restorableState()` without a stored property on the frozen
/// `WindowHandle` class: native hosts register a main-thread capture provider per handle.
internal final class MacOSRestorableStateRegistry: @unchecked Sendable {
    static let shared = MacOSRestorableStateRegistry()

    private struct Entry {
        weak var handle: WindowHandle?
        var capture: @Sendable () -> [UInt8]?
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    func register(_ handle: WindowHandle, capture: @escaping @Sendable () -> [UInt8]?) {
        lock.withLock {
            entries = entries.filter { $0.value.handle != nil }
            entries[ObjectIdentifier(handle)] = Entry(handle: handle, capture: capture)
        }
    }

    func unregister(_ handle: WindowHandle) {
        lock.withLock {
            if let entry = entries[ObjectIdentifier(handle)], entry.handle === handle {
                entries[ObjectIdentifier(handle)] = nil
            }
        }
    }

    func capture(for handle: WindowHandle) -> [UInt8]? {
        let provider: (@Sendable () -> [UInt8]?)? = lock.withLock {
            guard let entry = entries[ObjectIdentifier(handle)], entry.handle === handle else { return nil }
            return entry.capture
        }
        return provider?()
    }
}

extension WindowHandle {
    /// Captures macOS AppKit's opaque restorable state for this window (`NSKeyedArchiver` +
    /// `NSWindow.encodeRestorableState(with:)`), including its Space assignment, so passing the
    /// bytes back to `MacWindowOptions.restorableState(_:)` on the next launch reopens the window
    /// on that Space (`WindowHandle::restorable_state`).
    ///
    /// Returns `nil` before creation, after closing, off the UI thread, and on non-macOS,
    /// headless, or web runs. Moving a window to another Space via Mission Control without
    /// changing its frame does not re-fire `App.onPlacement`; sample this in `App.onQuit` /
    /// `App.onClose` (or `App.onCloseRequest`) so Space-only moves are preserved.
    public func restorableState() -> [UInt8]? {
        #if os(macOS) && canImport(AppKit)
        guard Thread.isMainThread else { return nil }
        return MacOSRestorableStateRegistry.shared.capture(for: self)
        #else
        return nil
        #endif
    }
}

#if os(macOS) && canImport(AppKit)

/// Abstraction over `NSWindow` so tests can exercise real `NSKeyedArchiver` /
/// `NSKeyedUnarchiver` round-trips and explicit-bounds re-application without a WindowServer
/// (`RestorableTarget`).
@MainActor
public protocol MacOSRestorableTarget: AnyObject {
    var restorableFrame: NSRect { get set }
    var restorableContentMinSize: NSSize { get set }
    var restorableContentMaxSize: NSSize { get set }
    var restorableTitle: String { get set }
    var restorableLevel: Int { get set }
    var restorableAlphaValue: CGFloat { get set }
    var restorableCollectionBehavior: UInt { get set }
    /// `-[NSWindow encodeRestorableStateWithCoder:]`.
    func encodeRestorableState(into coder: NSCoder)
    /// `-[NSWindow restoreStateWithCoder:]`.
    func restoreRestorableState(from coder: NSCoder)
}

extension NSWindow: MacOSRestorableTarget {
    public var restorableFrame: NSRect {
        get { frame }
        set { setFrame(newValue, display: false) }
    }
    public var restorableContentMinSize: NSSize {
        get { contentMinSize }
        set { contentMinSize = newValue }
    }
    public var restorableContentMaxSize: NSSize {
        get { contentMaxSize }
        set { contentMaxSize = newValue }
    }
    public var restorableTitle: String {
        get { title }
        set { title = newValue }
    }
    public var restorableLevel: Int {
        get { level.rawValue }
        set { level = NSWindow.Level(rawValue: newValue) }
    }
    public var restorableAlphaValue: CGFloat {
        get { alphaValue }
        set { alphaValue = newValue }
    }
    public var restorableCollectionBehavior: UInt {
        get { collectionBehavior.rawValue }
        set { collectionBehavior = NSWindow.CollectionBehavior(rawValue: newValue) }
    }
    public func encodeRestorableState(into coder: NSCoder) {
        encodeRestorableState(with: coder)
    }
    public func restoreRestorableState(from coder: NSCoder) {
        restoreState(with: coder)
    }
}

/// `NSKeyedArchiver` delegate skipping responders and non-secure-coding objects so AppKit's
/// Space/window metadata survives without raising an Objective-C exception
/// (`RuneRestorableStateArchiverDelegate`).
private final class MacOSRestorableArchiverDelegate: NSObject, NSKeyedArchiverDelegate {
    func archiver(_ archiver: NSKeyedArchiver, willEncode object: Any) -> Any? {
        MacOSRestorableState.shouldEncodeObject(object, requiresSecureCoding: archiver.requiresSecureCoding)
            ? object : nil
    }
}

/// Capturing and restoring AppKit `NSWindow` restorable state (`platform/macos/restorable_state.rs`).
@MainActor
public enum MacOSRestorableState {
    /// Returns whether `object` is safe to encode in a secure keyed archive for window
    /// restoration (`should_encode_object`).
    ///
    /// `-[NSWindow encodeRestorableStateWithCoder:]` can attempt to encode `NSResponder`
    /// instances (the window itself, its content view); `NSWindow` does not implement
    /// `NSCoding` and live views do not conform to `NSSecureCoding`.
    public nonisolated static func shouldEncodeObject(_ object: Any, requiresSecureCoding: Bool) -> Bool {
        guard let obj = object as? NSObject else { return false }
        if obj is NSResponder { return false }
        guard obj.responds(to: NSSelectorFromString("encodeWithCoder:")) else { return false }
        if requiresSecureCoding {
            let cls: AnyClass = obj.classForKeyedArchiver ?? type(of: obj)
            guard let secure = cls as? NSSecureCoding.Type else { return false }
            return secure.supportsSecureCoding
        }
        return true
    }

    private struct SavedWindowState {
        var frame: NSRect
        var contentMinSize: NSSize
        var contentMaxSize: NSSize
        var title: String
        var level: Int
        var alphaValue: CGFloat
        var collectionBehavior: UInt

        @MainActor
        init(_ target: MacOSRestorableTarget) {
            frame = target.restorableFrame
            contentMinSize = target.restorableContentMinSize
            contentMaxSize = target.restorableContentMaxSize
            title = target.restorableTitle
            level = target.restorableLevel
            alphaValue = target.restorableAlphaValue
            collectionBehavior = target.restorableCollectionBehavior
        }

        @MainActor
        func reapply(to target: MacOSRestorableTarget) {
            if target.restorableFrame != frame { target.restorableFrame = frame }
            if target.restorableContentMinSize != contentMinSize { target.restorableContentMinSize = contentMinSize }
            if target.restorableContentMaxSize != contentMaxSize { target.restorableContentMaxSize = contentMaxSize }
            if target.restorableTitle != title { target.restorableTitle = title }
            if target.restorableLevel != level { target.restorableLevel = level }
            if target.restorableAlphaValue.bitPattern != alphaValue.bitPattern { target.restorableAlphaValue = alphaValue }
            if target.restorableCollectionBehavior != collectionBehavior {
                target.restorableCollectionBehavior = collectionBehavior
            }
        }
    }

    /// Archives `target`'s restorable state with a secure `NSKeyedArchiver` (`capture_with_target`).
    public static func capture(_ target: MacOSRestorableTarget) -> [UInt8]? {
        autoreleasepool {
            let archiver = NSKeyedArchiver(requiringSecureCoding: true)
            let delegate = MacOSRestorableArchiverDelegate()
            archiver.delegate = delegate
            target.encodeRestorableState(into: archiver)
            archiver.finishEncoding()
            archiver.delegate = nil
            let bytes = [UInt8](archiver.encodedData)
            return bytes.isEmpty ? nil : bytes
        }
    }

    /// Restores archived AppKit state onto `target` before its first order-in, then re-applies
    /// the pre-restore explicit bounds and properties. Returns `true` if `bytes` decoded
    /// (`restore_with_target`).
    @discardableResult
    public static func restore(_ target: MacOSRestorableTarget, bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return false }
        return autoreleasepool {
            guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: Data(bytes)) else {
                return false
            }
            unarchiver.requiresSecureCoding = true
            unarchiver.decodingFailurePolicy = .setErrorAndReturn
            let saved = SavedWindowState(target)
            target.restoreRestorableState(from: unarchiver)
            unarchiver.finishDecoding()
            saved.reapply(to: target)
            return true
        }
    }

    /// Captures restorable state for a live window on the main thread (`capture`).
    public static func capture(window: NSWindow) -> [UInt8]? {
        capture(window as MacOSRestorableTarget)
    }

    /// Restores restorable state onto a live (still hidden) window (`restore_ns_window`).
    @discardableResult
    public static func restore(window: NSWindow, bytes: [UInt8]) -> Bool {
        restore(window as MacOSRestorableTarget, bytes: bytes)
    }

    /// Registers `window` as the capture source for `handle.restorableState()`.
    public static func register(handle: WindowHandle, window: NSWindow) {
        MacOSRestorableStateRegistry.shared.register(handle) { [weak window] in
            guard Thread.isMainThread else { return nil }
            return MainActor.assumeIsolated {
                window.flatMap { capture(window: $0) }
            }
        }
    }

    /// Drops `handle`'s capture source (window closed / released).
    public nonisolated static func unregister(handle: WindowHandle) {
        MacOSRestorableStateRegistry.shared.unregister(handle)
    }
}

#endif
