import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if os(macOS)
import AppKit
#endif

// =============================================================================
// macOS Launch Policy & Deferred App Icon Application
// (`platform/macos/launch_policy.rs`, `platform/app_icon.rs`,
//  `platform/app_icon/mac.rs`, commit `5bcecda42`)
// =============================================================================

/// Pure macOS launch-policy decisions: `.app` bundle detection from an executable path and
/// whether pre-`NSApplication.shared` parallel launch warm-up may run.
public enum MacOSLaunchPolicy {
    /// Environment variable that forces the plain main-thread launch path even for `.app` bundles.
    public static let plainLaunchEnvVar = "RUNE_LAUNCH_PLAIN"

    /// Returns the `.app` bundle path an executable at `<bundle>.app/Contents/MacOS/<exe>` belongs
    /// to, or `nil` for bare executables and malformed paths.
    ///
    /// Inspects `executablePath` lexically without dereferencing symlinks, matches `.app`
    /// case-insensitively (for APFS/HFS+ volumes), preserves non-ASCII paths, and rejects a
    /// bare dotfile named `".app"`.
    public static func bundlePath(forExecutable executablePath: String) -> String? {
        var trimmed = executablePath
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty, trimmed != "/" else { return nil }

        guard let (macosDir, exeName) = splitParentAndName(trimmed),
              !exeName.isEmpty, exeName != ".", exeName != ".."
        else {
            return nil
        }

        guard let (contentsDir, macosName) = splitParentAndName(macosDir),
              macosName == "MacOS"
        else {
            return nil
        }

        guard let (bundleDir, contentsName) = splitParentAndName(contentsDir),
              contentsName == "Contents"
        else {
            return nil
        }

        let bundleName: String
        if let (_, name) = splitParentAndName(bundleDir) {
            bundleName = name
        } else {
            bundleName = bundleDir
        }

        // Match Rust `Path::extension`: a leading dot with no stem (e.g. `/.app`) has no extension.
        guard let dot = bundleName.lastIndex(of: "."),
              dot != bundleName.startIndex
        else {
            return nil
        }
        let ext = bundleName[bundleName.index(after: dot)...]
        guard ext.count == 3, ext.lowercased() == "app" else {
            return nil
        }
        return bundleDir
    }

    /// URL convenience wrapper around `bundlePath(forExecutable:)`.
    public static func bundleURL(forExecutable executableURL: URL) -> URL? {
        guard let bundle = bundlePath(forExecutable: executableURL.path) else {
            return nil
        }
        return URL(fileURLWithPath: bundle)
    }

    /// Whether pre-`NSApplication.shared` parallel launch work (raising the task role and spawning
    /// background CoreGraphics/AppKit/CoreText warm-up threads) should run.
    ///
    /// - `plainEnv` (`RUNE_LAUNCH_PLAIN` set) always selects the plain main-thread path.
    /// - Bundled `.app` launches (`isBundled == true`) keep the parallel launch path whether or
    ///   not `hasAppIcon` is set.
    /// - Bare executables (`isBundled == false`, such as `.build/debug/<exe>`) always take the
    ///   plain main-thread path regardless of `hasAppIcon` so racing `NSApplication.shared` never
    ///   breaks Dock icon registration on macOS.
    public static func shouldParallelLaunch(
        isBundled: Bool,
        hasAppIcon: Bool,
        plainEnv: Bool
    ) -> Bool {
        _ = hasAppIcon
        return !plainEnv && isBundled
    }

    /// Returns whether the current process executable resides inside a `<name>.app/Contents/MacOS/`
    /// bundle (`quit/relaunch.rs::bundled`).
    public static func isCurrentProcessBundled() -> Bool {
        #if os(macOS)
        if let path = Bundle.main.executablePath, bundlePath(forExecutable: path) != nil {
            return true
        }
        if let arg0 = CommandLine.arguments.first, bundlePath(forExecutable: arg0) != nil {
            return true
        }
        return false
        #else
        return false
        #endif
    }

    /// Evaluates `shouldParallelLaunch` for the current process environment and custom-icon state.
    public static func shouldParallelLaunchCurrentProcess(
        hasAppIcon: Bool = MacOSDeferredAppIconGate.shared.hasCustomIcon
    ) -> Bool {
        let plainEnv = ProcessInfo.processInfo.environment[plainLaunchEnvVar] != nil
        return shouldParallelLaunch(
            isBundled: isCurrentProcessBundled(),
            hasAppIcon: hasAppIcon,
            plainEnv: plainEnv
        )
    }

    private static func splitParentAndName(_ path: String) -> (parent: String, name: String)? {
        guard let slash = path.lastIndex(of: "/") else {
            return nil
        }
        let name = String(path[path.index(after: slash)...])
        let parent: String
        if slash == path.startIndex {
            parent = "/"
        } else {
            var p = String(path[..<slash])
            while p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            parent = p
        }
        return (parent, name)
    }
}

/// Coordinates deferring pre-`run` macOS app-icon application (`setApplicationIconImage`) until
/// `NSApplicationDidFinishLaunchingNotification` has fired so it never races
/// `-[NSApplication finishLaunching]` (`platform/app_icon.rs` & `app_icon/mac.rs`, `5bcecda42`).
public final class MacOSDeferredAppIconGate: @unchecked Sendable {
    public static let shared = MacOSDeferredAppIconGate()

    private let lock = NSLock()
    private var launchedFlag = false
    private var hasPendingIcon = false
    private var customIconFlag = false
    private var pendingApply: (@Sendable () -> Void)?
    #if os(macOS)
    private var launchObserverToken: NSObjectProtocol?
    #endif

    public init() {}

    /// True once `NSApplicationDidFinishLaunchingNotification` (or `settle`) has completed.
    public var isLaunched: Bool {
        lock.withLock { launchedFlag }
    }

    /// Whether the app has requested a custom icon (`AppIcon.image` / `AppIcon.pair`) rather than
    /// leaving the bundle/executable default icon (`app_icon::has_custom_icon`).
    public var hasCustomIcon: Bool {
        lock.withLock { customIconFlag }
    }

    /// Records a `set_app_icon` / `set_app_icon_choice` request. If launch has already finished,
    /// invokes `apply` via `dispatchOnMain`; otherwise stores `apply` to run after
    /// `finishLaunch()`.
    public func recordIconRequest(
        isCustom: Bool,
        apply: @escaping @Sendable () -> Void,
        dispatchOnMain: (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) {
        let shouldRunNow: Bool = lock.withLock {
            customIconFlag = isCustom
            hasPendingIcon = true
            pendingApply = apply
            return launchedFlag
        }
        if shouldRunNow {
            dispatchOnMain(apply)
        }
    }

    /// Registers a one-shot `NSApplicationDidFinishLaunchingNotification` observer on macOS so a
    /// pre-`run` icon waits until AppKit finishes launching (`app_icon::launched`). If already
    /// launched, dispatches any pending apply immediately.
    public func observeLaunch(
        dispatchOnMain: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) {
        let alreadyLaunchedApply: (@Sendable () -> Void)? = lock.withLock {
            guard launchedFlag else { return nil }
            return hasPendingIcon ? pendingApply : nil
        }
        if let apply = alreadyLaunchedApply {
            dispatchOnMain(apply)
            return
        }
        #if os(macOS)
        lock.withLock {
            if let existing = launchObserverToken {
                NotificationCenter.default.removeObserver(existing)
                launchObserverToken = nil
            }
            launchObserverToken = NotificationCenter.default.addObserver(
                forName: NSApplication.didFinishLaunchingNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.finishLaunch(dispatchOnMain: dispatchOnMain)
            }
        }
        #endif
    }

    /// Marks launch complete, unregisters any one-shot launch observer, and dispatches any waiting
    /// icon apply closure exactly once (`app_icon/mac.rs::finish_launch`).
    @discardableResult
    public func finishLaunch(
        dispatchOnMain: (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) -> Bool {
        let applyToRun: (@Sendable () -> Void)?
        let didTransition: Bool
        lock.lock()
        if launchedFlag {
            didTransition = false
            applyToRun = nil
        } else {
            launchedFlag = true
            didTransition = true
            applyToRun = hasPendingIcon ? pendingApply : nil
            #if os(macOS)
            if let token = launchObserverToken {
                NotificationCenter.default.removeObserver(token)
                launchObserverToken = nil
            }
            #endif
        }
        lock.unlock()

        if let applyToRun {
            dispatchOnMain(applyToRun)
        }
        return didTransition
    }

    /// Event-loop fallback when AppKit had already finished launching before `observeLaunch`
    /// registered (`app_icon::settle`). Once settled this is a fast no-op.
    @discardableResult
    public func settle(
        isLaunching: Bool,
        dispatchOnMain: (@escaping @Sendable () -> Void) -> Void = MacOSDeferredAppIconGate.defaultMainDispatch
    ) -> Bool {
        if isLaunched || isLaunching {
            return false
        }
        return finishLaunch(dispatchOnMain: dispatchOnMain)
    }

    public static func defaultMainDispatch(_ work: @escaping @Sendable () -> Void) {
        #if canImport(Dispatch) && !os(WASI)
        DispatchQueue.main.async(execute: work)
        #else
        work()
        #endif
    }
}
