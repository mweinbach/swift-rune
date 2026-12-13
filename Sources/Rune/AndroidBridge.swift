import Foundation
#if os(Android)
import CRuneAndroid
#endif

// MARK: - Android Logcat & JNI Bridge Contracts (platform/android/logcat.rs, bridge.rs, host.rs)

/// Android logcat priority levels (`android_LogPriority`).
public enum AndroidLogPriority: Int32, Equatable, Sendable {
    case verbose = 2
    case debug = 3
    case info = 4
    case warn = 5
    case error = 6
    case fatal = 7
}

/// Android logcat formatting and forwarding helpers (`platform/android/logcat.rs`).
public enum AndroidLogcat {
    /// Logcat tag used by all Rune Android runtime messages.
    public static let tag: String = "Rune"

    /// Replaces embedded NUL bytes with ASCII spaces so C string calls to `__android_log_write`
    /// never truncate or fail on binary output.
    public static func sanitize(_ text: String) -> String {
        guard text.contains("\0") else { return text }
        return text.replacingOccurrences(of: "\0", with: " ")
    }

    /// Redirects process output once. A standalone NativeActivity installs
    /// this before launch. Embedded views leave the host's logging alone.
    @discardableResult
    public static func install() -> Bool {
        #if os(Android)
        return rune_android_logcat_install() != 0
        #else
        return false
        #endif
    }

    /// Writes one sanitized log message to Android logcat (or invokes `sink` in tests).
    public static func write(
        priority: AndroidLogPriority,
        text: String,
        sink: ((AndroidLogPriority, String, String) -> Void)? = nil
    ) {
        let sanitized = sanitize(text)
        if let sink {
            sink(priority, tag, sanitized)
            return
        }
        #if os(Android)
        tag.withCString { tagPtr in
            sanitized.withCString { msgPtr in
                rune_android_logcat_write(priority.rawValue, tagPtr, msgPtr)
            }
        }
        #endif
    }
}

/// Guards Android JNI native entry points so thrown errors are logged and converted into a safe
/// fallback (`nil`, `false`, `0`, or `Void`) instead of propagating unhandled across JNI
/// (`platform/android/bridge.rs::jni_guard`, commits `5a3d1d898` & `fc69f189b`).
public enum AndroidJniGuard {
    public static func run<R>(
        entryPoint: String,
        fallback: R,
        logSink: ((AndroidLogPriority, String, String) -> Void)? = nil,
        _ body: () throws -> R
    ) -> R {
        do {
            return try body()
        } catch {
            AndroidLogcat.write(
                priority: .error,
                text: "rune: android JNI handler '\(entryPoint)' failed: \(error)",
                sink: logSink
            )
            return fallback
        }
    }

    public static func runVoid(
        entryPoint: String,
        logSink: ((AndroidLogPriority, String, String) -> Void)? = nil,
        _ body: () throws -> Void
    ) {
        run(entryPoint: entryPoint, fallback: (), logSink: logSink, body)
    }

    /// Sanitizes an incoming JNI float coordinate or scroll delta so NaN/Inf never reach runtime layout.
    public static func cleanFiniteFloat(_ value: Float, fallback: Float = 0.0) -> Float {
        value.isFinite ? value : fallback
    }

    /// Sanitizes an incoming JNI display density so NaN/Inf/non-positive values never divide by zero.
    public static func cleanPositiveDensity(_ density: Float, fallback: Float = 1.0) -> Float {
        (density.isFinite && density > 0.0) ? density : fallback
    }
}

/// Specification of one JNI `RegisterNatives` method exposed on `dev.rune.RuneView` or
/// `dev.rune.RuneClipboard` (`platform/android/host.rs` + `bridge.rs` + `selection_jni.rs`).
public struct AndroidNativeMethodSpec: Equatable, Sendable {
    public let className: String
    public let methodName: String
    public let signature: String

    public init(className: String, methodName: String, signature: String) {
        self.className = className
        self.methodName = methodName
        self.signature = signature
    }
}

/// Specification of one Java/Kotlin callback method looked up via `GetMethodID` on `RuneView`
/// or `RuneClipboard` (`platform/android/host.rs` + `bridge.rs`).
public struct AndroidViewCallbackSpec: Equatable, Sendable {
    public let className: String
    public let methodName: String
    public let signature: String

    public init(className: String, methodName: String, signature: String) {
        self.className = className
        self.methodName = methodName
        self.signature = signature
    }
}

/// Canonical JNI contract table matching upstream `dev.rune.RuneView` and `dev.rune.RuneClipboard`
/// (`bridge.rs`, `host.rs`, `selection_jni.rs`).
public enum AndroidBridgeContracts {
    public static let runeViewClass = "dev/rune/RuneView"
    public static let runeClipboardClass = "dev/rune/RuneClipboard"

    /// Native methods registered on `dev.rune.RuneView` during `JNI_OnLoad`.
    public static let runeViewNativeMethods: [AndroidNativeMethodSpec] = [
        .init(className: runeViewClass, methodName: "nativeInit", signature: "(Ljava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeSurfaceCreated", signature: "(Landroid/view/Surface;IIFZ)Z"),
        .init(className: runeViewClass, methodName: "nativeSurfaceChanged", signature: "(IIF)V"),
        .init(className: runeViewClass, methodName: "nativeSurfaceDestroyed", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeFrame", signature: "(J)V"),
        .init(className: runeViewClass, methodName: "nativeInsets", signature: "(IIIIIF)V"),
        .init(className: runeViewClass, methodName: "nativeDisplayFeatures", signature: "([IF)V"),
        .init(className: runeViewClass, methodName: "nativeDarkMode", signature: "(Z)V"),
        .init(className: runeViewClass, methodName: "nativeSystemAppearance", signature: "(ZIZIZZ)V"),
        .init(className: runeViewClass, methodName: "nativeSystemAccessibility", signature: "(ZFZZZZF)V"),
        .init(className: runeViewClass, methodName: "nativeTextScale", signature: "(F)V"),
        .init(className: runeViewClass, methodName: "nativeSetLocales", signature: "(Ljava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeNetworkStatus", signature: "(ZZZI)V"),
        .init(className: runeViewClass, methodName: "nativeStart", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeResume", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativePause", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeStop", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeBack", signature: "()Z"),
        .init(className: runeViewClass, methodName: "nativeTouch", signature: "(IIIIIFFFFFFFJ)V"),
        .init(className: runeViewClass, methodName: "nativeScroll", signature: "(FFFFFFI)V"),
        .init(className: runeViewClass, methodName: "nativeMouseButton", signature: "(ZIIFF)V"),
        .init(className: runeViewClass, methodName: "nativeTouchControls", signature: "(Z)V"),
        .init(className: runeViewClass, methodName: "nativeLongPressTimeout", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "nativeWake", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeDetachForConfigChange", signature: "()J"),
        .init(className: runeViewClass, methodName: "nativeReattach", signature: "(J)Z"),
        .init(className: runeViewClass, methodName: "nativeDestroyParked", signature: "(J)Z"),
        .init(className: runeViewClass, methodName: "nativeTrimMemory", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "nativeDestroy", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeFilePickResult", signature: "(J[Ljava/lang/String;[Ljava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeFilePickCancelled", signature: "(J)V"),
        .init(className: runeViewClass, methodName: "nativeFilePickError", signature: "(JLjava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeUserPresenceResult", signature: "(JILjava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeOpenUrl", signature: "(Ljava/lang/String;)Z"),
        .init(className: runeViewClass, methodName: "nativeReceiveShare", signature: "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;[J)Z"),
        .init(className: runeViewClass, methodName: "nativeCommitText", signature: "(Ljava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeCommitContent", signature: "(Ljava/lang/String;[BLjava/lang/String;)Z"),
        .init(className: runeViewClass, methodName: "nativeSetComposingText", signature: "(Ljava/lang/String;I)V"),
        .init(className: runeViewClass, methodName: "nativeFinishComposingText", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeSetComposingRegion", signature: "(II)V"),
        .init(className: runeViewClass, methodName: "nativeSetSelection", signature: "(II)V"),
        .init(className: runeViewClass, methodName: "nativeDeleteSurroundingText", signature: "(II)V"),
        .init(className: runeViewClass, methodName: "nativeDeleteSurroundingTextInCodePoints", signature: "(II)V"),
        .init(className: runeViewClass, methodName: "nativeGetTextBeforeCursor", signature: "(I)Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetTextAfterCursor", signature: "(I)Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetSelectedText", signature: "()Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetWindowText", signature: "()Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetSelection", signature: "()[I"),
        .init(className: runeViewClass, methodName: "nativeEditorAction", signature: "(I)Z"),
        .init(className: runeViewClass, methodName: "nativeKeyDown", signature: "(IIIIZ)Z"),
        .init(className: runeViewClass, methodName: "nativeKeyUp", signature: "(IIII)Z"),
        .init(className: runeViewClass, methodName: "nativeA11yCreateNodeInfo", signature: "(I)Landroid/view/accessibility/AccessibilityNodeInfo;"),
        .init(className: runeViewClass, methodName: "nativeA11yFindFocus", signature: "(I)Landroid/view/accessibility/AccessibilityNodeInfo;"),
        .init(className: runeViewClass, methodName: "nativeA11yPerformAction", signature: "(IILandroid/os/Bundle;)Z"),
        .init(className: runeViewClass, methodName: "nativeA11yHover", signature: "(IFF)Z"),
        .init(className: runeViewClass, methodName: "nativeA11yWake", signature: "(J)V"),
        .init(className: runeViewClass, methodName: "nativeA11yNodeSemantics", signature: "(IILjava/lang/String;IIIIZLjava/lang/String;Ljava/lang/String;IZZ)Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeSelectionHandleGrab", signature: "(IFF)V"),
        .init(className: runeViewClass, methodName: "nativeSelectionHandleMove", signature: "(FF)V"),
        .init(className: runeViewClass, methodName: "nativeSelectionHandleRelease", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeSelectionCaretTap", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeSelectionToolbarAction", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "nativeImeAnimationPrepare", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeImeAnimationCancelPrepare", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeImeAnimationStart", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeImeAnimationProgress", signature: "(IF)V"),
        .init(className: runeViewClass, methodName: "nativeImeAnimationEnd", signature: "(IF)V"),
        .init(className: runeViewClass, methodName: "nativeBackStarted", signature: "(FI)V"),
        .init(className: runeViewClass, methodName: "nativeBackProgressed", signature: "(FFI)V"),
        .init(className: runeViewClass, methodName: "nativeBackCancelled", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeBackCommitted", signature: "()Z"),
        .init(className: runeViewClass, methodName: "nativeSaveState", signature: "()[B"),
        .init(className: runeViewClass, methodName: "nativeRestoreState", signature: "([B)V"),
        .init(className: runeViewClass, methodName: "nativeSpellCheckResult", signature: "(J[I[I[I[Ljava/lang/String;)V"),
    ]

    /// Native methods registered on `dev.rune.RuneClipboard`.
    public static let runeClipboardNativeMethods: [AndroidNativeMethodSpec] = [
        .init(className: runeClipboardClass, methodName: "nativeOnRevisionChanged", signature: "(J)V"),
    ]

    /// Java/Kotlin callback methods invoked from native code on `dev.rune.RuneView`.
    public static let runeViewCallbacks: [AndroidViewCallbackSpec] = [
        .init(className: runeViewClass, methodName: "scheduleFrame", signature: "()V"),
        .init(className: runeViewClass, methodName: "cancelFrame", signature: "()V"),
        .init(className: runeViewClass, methodName: "scheduleWakeAfter", signature: "(J)V"),
        .init(className: runeViewClass, methodName: "postWake", signature: "()V"),
        .init(className: runeViewClass, methodName: "performHaptic", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "setImeState", signature: "(ZZIILjava/lang/String;ZIIIIZ)V"),
        .init(className: runeViewClass, methodName: "updateImeSelection", signature: "(IIII)V"),
        .init(className: runeViewClass, methodName: "scheduleA11yWakeAfter", signature: "(JJ)V"),
        .init(className: runeViewClass, methodName: "cancelA11yWake", signature: "()V"),
        .init(className: runeViewClass, methodName: "startDocumentPick", signature: "(JZZLjava/lang/String;Ljava/lang/String;[Ljava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "openDocumentFd", signature: "(Ljava/lang/String;Ljava/lang/String;)I"),
        .init(className: runeViewClass, methodName: "openUrl", signature: "(Ljava/lang/String;)Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "getClipboard", signature: "()Ldev/rune/RuneClipboard;"),
        .init(className: runeViewClass, methodName: "updateSelectionUi", signature: AndroidSelection.updateSelectionUiSignature),
        .init(className: runeViewClass, methodName: "setSurfaceTranslucent", signature: "(Z)V"),
        .init(className: runeViewClass, methodName: "startUserPresence", signature: "(JLjava/lang/String;Ljava/lang/String;Z)V"),
        .init(className: runeViewClass, methodName: "targetRefreshHz", signature: "()F"),
        .init(className: runeViewClass, methodName: "getCredentials", signature: "()Ldev/rune/RuneCredentials;"),
        .init(className: runeViewClass, methodName: "requestSpellCheck", signature: "(JLjava/lang/String;I)Z"),
        .init(className: runeViewClass, methodName: "setExcludeFromCapture", signature: "(Z)V"),
        .init(className: runeViewClass, methodName: "setPointerIconType", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "setBackGestureInterceptEnabled", signature: "(Z)V"),
    ]

    /// Java/Kotlin callback methods invoked from native code on `dev.rune.RuneClipboard`.
    public static let runeClipboardCallbacks: [AndroidViewCallbackSpec] = [
        .init(className: runeClipboardClass, methodName: "revision", signature: "()J"),
        .init(className: runeClipboardClass, methodName: "readText", signature: "()Ljava/lang/String;"),
        .init(className: runeClipboardClass, methodName: "readContent", signature: "(Z)[Ljava/lang/Object;"),
        .init(className: runeClipboardClass, methodName: "writeText", signature: "(Ljava/lang/String;Z)Ljava/lang/String;"),
        .init(className: runeClipboardClass, methodName: "writeHtml", signature: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;"),
        .init(className: runeClipboardClass, methodName: "writeImage", signature: "([B)Ljava/lang/String;"),
        .init(className: runeClipboardClass, methodName: "clear", signature: "()Ljava/lang/String;"),
    ]
}

/// Platform-portable Android host coordinator composing `AndroidMachine`, `AndroidPageStack`,
/// `AndroidSharedSurface`, `AndroidSelection`, `AndroidHaptics`, and `AndroidDocumentPickCoordinator`
/// (`platform/android/host.rs`).
public final class AndroidHostCoordinator {
    public private(set) var machineState = AndroidMachineState(publishesLifecycle: true)
    private let selection = AndroidSelectionHost()
    public var selectionState: AndroidSelectionState { selection.state }
    public let pages: AndroidPageStack
    public let surface: AndroidSharedSurface
    public let picker: AndroidDocumentPickCoordinator
    public let clipboard: any AndroidClipboardBackend
    public var apiLevel: Int32
    public var nowSeconds: Double = 0

    /// Recorded outbound bridge signals for deterministic off-device integration testing.
    public private(set) var scheduledFrames: Int = 0
    public private(set) var cancelledFrames: Int = 0
    public private(set) var lastWakeDelayMs: Int64? = nil
    /// Last view-relative field bounds and selection sent to a portable host.
    public private(set) var imeBoundsPx: SIMD4<Int32>?
    public private(set) var imeSelection: AndroidImeSelectionState?
    public private(set) var lastImeState: (editor: AndroidEditorConfig?, restart: Bool)? = nil
    public private(set) var performedHaptics: [Int32] = []
    /// Called after the frame has released the page runtime.
    public var startDocumentPick: ((AndroidPickRequest) -> Void)?
    public var startUserPresence: ((AndroidPresenceRequest) -> Void)?
    public var lastSelectionPresentation: AndroidSelectionPresentation { selection.presentation }
    public var pointerIconType: Int32 { AndroidTouch.pointerIcon(for: pages.topPage?.currentCursor ?? .default) }
    public private(set) var backGestureIntercept = false
    public private(set) var excludeFromCapture = false

    public func takeExcludeFromCaptureSync() -> Bool? {
        guard !machineState.detached else { return nil }
        let requested = !didShutdown && pages.excludeFromCapture
        guard requested != excludeFromCapture else { return nil }
        excludeFromCapture = requested
        return requested
    }

    public private(set) var surfaceTranslucent: Bool = false

    public func takeBackGestureInterceptSync() -> Bool? {
        guard !machineState.detached else { return nil }
        let requested = !didShutdown && pages.hasBackGestureHandler()
        guard requested != backGestureIntercept else { return nil }
        backGestureIntercept = requested
        return requested
    }
    public private(set) var surfaceTranslucentUpdates: [Bool] = []
    public private(set) var didShutdown: Bool = false
    #if os(Android)
    private let media = AndroidMediaHost()
    #endif

    /// Optional surface configuration hook invoked by `.attachSurface` (for testing attach failure recovery, `r574`).
    public var attachConfigure: ((AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError>)? = nil

    /// Returns the new translucent state when `pages.topTransparent` differs from what was last
    /// pushed to `RuneView.setSurfaceTranslucent(boolean)` (`Host::take_surface_translucent_sync`, #3036).
    public func takeSurfaceTranslucentSync() -> Bool? {
        guard !machineState.detached else { return nil }
        let want = pages.topTransparent
        if want == surfaceTranslucent {
            return nil
        }
        surfaceTranslucent = want
        return want
    }

    /// Synchronizes `RuneView.setSurfaceTranslucent` if the top page's transparency changed.
    @discardableResult
    public func syncSurfaceTranslucent() -> Bool? {
        guard !didShutdown, let translucent = takeSurfaceTranslucentSync() else { return nil }
        surfaceTranslucentUpdates.append(translucent)
        #if os(Android)
        rune_android_set_surface_translucent(translucent ? 1 : 0)
        #endif
        return translucent
    }

    public init(
        pages: AndroidPageStack = AndroidPageStack(),
        surface: AndroidSharedSurface = AndroidSharedSurface(),
        picker: AndroidDocumentPickCoordinator = AndroidDocumentPickCoordinator(),
        clipboard: any AndroidClipboardBackend = InMemoryAndroidClipboardBackend(),
        apiLevel: Int32 = 34
    ) {
        self.pages = pages
        self.surface = surface
        self.picker = picker
        self.clipboard = clipboard
        self.apiLevel = apiLevel
    }

    /// Drives one `AndroidMachineEvent` through `AndroidMachine.step`, executing its resulting
    /// effects against `pages`, `surface`, `selectionState`, and `picker`.
    @discardableResult
    public func handle(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
        #if os(Android)
        switch event {
        case .started, .resumed: media.visible(true)
        case .stopped: media.visible(false)
        default: break
        }
        #endif
        let effects = AndroidMachine.step(&machineState, event: event).array
        for effect in effects {
            apply(effect)
        }
        if !didShutdown && !machineState.inactiveHost {
            switch event {
            case .paused, .stopped:
                selection.handle(.suspend, target: pages.topSelectionTarget, now: nowSeconds)
            case .resumed where machineState.isAttached:
                selection.handle(.resume, target: pages.topSelectionTarget, now: nowSeconds)
            default: break
            }
            _ = syncSurfaceTranslucent()
        }
        #if os(Android)
        synchronizeBoundView()
        #endif
        return effects
    }

    #if os(Android)
    private var lastBoundOptions: SIMD3<Int32>?
    private var lastBoundPresentation: AndroidSelectionPresentation?
    private var lastBoundScale: Float = 0
    private var lastBoundGeneration: UInt64 = 0

    /// The optional RuneView guest receives JNI arguments directly. The embedded
    /// Swift SurfaceView and NativeActivity use the independent packet channel.
    private func synchronizeBoundView() {
        let generation = rune_android_bound_view_generation()
        if lastBoundGeneration != generation {
            lastBoundGeneration = generation
            lastBoundPresentation = nil
            lastBoundOptions = nil
        }
        guard generation != 0 else { return }
        let attached = !didShutdown && machineState.isAttached && !machineState.inactiveHost
        if attached {
            let options = SIMD3<Int32>(
                pages.excludeFromCapture ? 1 : 0,
                AndroidTouch.pointerIcon(for: pages.topPage?.currentCursor ?? .default),
                pages.hasBackGestureHandler() ? 1 : 0
            )
            if options != lastBoundOptions {
                lastBoundOptions = options
                if rune_android_apply_view_options(options.x, options.y, options.z) == 0 {
                    // Retry a missing or throwing capture callback on the next host turn.
                    lastBoundOptions = nil
                }
            }
        } else {
            lastBoundOptions = nil
        }
        let current = attached ? selection.presentation : AndroidSelectionPresentation()
        let scale = pages.env.scale
        guard current != lastBoundPresentation || scale != lastBoundScale else { return }
        lastBoundPresentation = attached ? current : nil
        lastBoundScale = scale
        let packet = AndroidSelectionPacket(current, scale: scale)
        let labels = packet.guestLabels()
        labels.units.withUnsafeBufferPointer { units in
            labels.lengths.withUnsafeBufferPointer { lengths in
                rune_android_update_selection_ui_extended(
                    packet.start != nil ? 1 : 0, packet.start?[0] ?? 0, packet.start?[1] ?? 0, packet.start?[2] ?? 0,
                    packet.end != nil ? 1 : 0, packet.end?[0] ?? 0, packet.end?[1] ?? 0, packet.end?[2] ?? 0,
                    packet.caret != nil ? 1 : 0, packet.caret?[0] ?? 0, packet.caret?[1] ?? 0, packet.caret?[2] ?? 0,
                    packet.magnifier != nil ? 1 : 0, packet.magnifier?[0] ?? 0, packet.magnifier?[1] ?? 0,
                    packet.actions, packet.rect[0], packet.rect[1], packet.rect[2], packet.rect[3],
                    units.baseAddress, lengths.baseAddress, Int32(lengths.count - 1))
            }
        }
    }
    #endif

    /// Handles a system Back press synchronously and returns whether Rune consumed it
    /// (`nativeBack` in `host.rs`).
    @discardableResult
    public func handleBack() -> Bool {
        guard !machineState.inactiveHost else { return false }
        _ = handle(.backPressed)
        let outcome = pages.handleBack()
        let consumed = outcome == .consumed
        _ = handle(.backDone(consumed: consumed))
        return consumed
    }

    private var backGestureConsumed = false

    @discardableResult public func handleBackGesture(_ raw: AndroidRawBackGesture) -> Bool {
        guard !machineState.inactiveHost else { return false }
        backGestureConsumed = false
        _ = handle(.backGesture(raw))
        let consumed = backGestureConsumed
        if consumed { _ = handle(.backDone(consumed: true)) }
        return consumed
    }

    private func apply(_ effect: AndroidMachineEffect) {
        switch effect {
        case .attachSurface(let viewport, let scale):
            // AttachGuard recovery (`platform/android/host/emit.rs`, r574): if surface attach
            // fails, roll `machineState` back via `.surfaceDestroyed` and detach cleanly so
            // subsequent `.scheduleFrame` effects do not target an unattached surface.
            let configure = attachConfigure ?? { _ in .success(()) }
            let wantTransparent = pages.topTransparent
            switch surface.attach(
                viewport: viewport,
                scale: scale,
                srgbBlend: pages.topSrgbBlend,
                transparent: wantTransparent,
                configure: configure
            ) {
            case .success(let applied):
                pages.topPage?.setEffectiveTransparent(surface.effectiveTransparent)
                pages.setViewport(applied.viewport, scale: applied.scale)
                if machineState.resumed {
                    selection.handle(.resume, target: pages.topSelectionTarget, now: nowSeconds)
                } else {
                    selection.handle(.suspend, target: pages.topSelectionTarget, now: nowSeconds)
                }
            case .failure(let error):
                let reason = "android surface attach failed: \(error)"
                Diagnostic.emit(.surface, .error, .surfaceUnavailable, message: reason)
                #if os(Android)
                AndroidLogcat.write(priority: .error, text: reason)
                #endif
                let follow = AndroidMachine.step(&machineState, event: .surfaceDestroyed).array
                for next in follow {
                    switch next {
                    case .cancelFrame:
                        cancelledFrames += 1
                    case .detachSurface:
                        surface.detach()
                        _ = selection.handle(.suspend, target: pages.topSelectionTarget, now: nowSeconds)
                    default:
                        break
                    }
                }
            }

        case .resizeSurface(let viewport, let scale):
            if let resized = surface.resize(viewport: viewport, scale: scale) {
                pages.setViewport(resized.viewport, scale: resized.scale)
            }

        case .detachSurface:
            surface.detach()
            _ = selection.handle(.suspend, target: pages.topSelectionTarget, now: nowSeconds)

        case .setSafeArea(let insets):
            pages.setSafeArea(insets)

        case .setKeyboardInset(let dp):
            pages.setKeyboardInset(dp)

        case .setDark(let dark):
            pages.setDark(dark)

        case .setDisplayFeatures(let features): pages.setDisplayFeatures(features)
        case .setAccent(let accent): pages.setAccent(accent)
        case .setReducedTransparency(let reduced): pages.setReducedTransparency(reduced)
        case .setReducedMotion(let reduced): pages.setReducedMotion(reduced)
        case .setIncreasedContrast(let increased): pages.setIncreasedContrast(increased)
        case .setTextScale(let scale): pages.setTextScale(scale)
        case .setTouchControls(let touch): pages.setTouchControls(touch)
        case .setVisible(let visible): pages.setHostVisible(visible)
        case .setActive(let active): pages.setHostFocused(active)

        case .setTouchLongPress(let secs):
            pages.setTouchLongPress(secs)

        case .touch(let id, let phase, let x, let y, let timeSeconds, let kind, let metrics):
            pages.touch(id: id, phase: phase, x: x, y: y, timeSeconds: timeSeconds, kind: kind, metrics: metrics)
        case .pointerHover(let id, let x, let y, let kind, let metrics):
            pages.hover(id: id, at: Vec2(x, y), kind: kind, metrics: metrics)
        case .pointerLeave:
            pages.leave()
        case .pointerMove(let id, let x, let y):
            pages.topPage?.mouseMove(id: id, to: Vec2(x, y), at: nowSeconds)
        case .pointerButton(let id, let x, let y, let button, let pressed):
            pages.topPage?.mouseButton(id: id, position: Vec2(x, y), button: button, pressed: pressed, at: nowSeconds)
        case .pointerCancel:
            pages.topPage?.cancelMouse(at: nowSeconds)
        case .wheel(let wheel):
            pages.topPage?.wheel(wheel, at: nowSeconds)

        case .setNetworkStatus(let status): pages.setNetworkStatus(status)
        case .setHourCycle(let cycle): pages.setHourCycle(cycle)
        case .clockChanged(let kind):
            pages.setFrameTime(nowSeconds)
            pages.notifyClockChange(kind)
            _ = handle(.wake)
        case .trimMemory(let action):
            pages.setFrameTime(nowSeconds)
            if pages.trimMemory(action) { _ = handle(.wake) }
        case .dispatchBackGesture(let event):
            backGestureConsumed = pages.handleBackGesture(event) == .consumed
        case .dispatchBack:
            // Back is synchronously resolved in `handleBack()` so the JNI call can return Bool.
            break

        case .setIme(let editor, let restart):
            lastImeState = (editor, restart)
            if restart { imeSelection = nil }
            if editor == nil {
                imeBoundsPx = nil
                pages.clearImeWindow()
            }
            #if os(Android)
            let bounds = imeBoundsPx ?? .zero
            func send(_ hint: UnsafePointer<CChar>?) {
                rune_android_set_ime_editor_extended(editor != nil ? 1 : 0, restart ? 1 : 0,
                    editor?.inputType ?? 0, editor?.imeOptions ?? 0, hint, editor?.autofillOff == true ? 1 : 0,
                    bounds.x, bounds.y, bounds.z, bounds.w, editor?.acceptsContent == true ? 1 : 0)
            }
            if let hint = editor?.autofillHint { hint.withCString(send) }
            else { send(nil) }
            #endif

        case .finishComposition:
            pages.finishComposition()

        case .scheduleFrame:
            if machineState.isAttached {
                scheduledFrames += 1
            }

        case .cancelFrame:
            cancelledFrames += 1

        case .scheduleWakeAfter(let secs):
            let clamped = max(0.0, secs)
            lastWakeDelayMs = Int64((min(clamped, 86_400) * 1000.0).rounded(.up))

        case .drawFrame:
            if pages.receiveFrameCaptures() { pages.pump() }
            let effectiveTransparent = surface.syncTransparent(pages.topTransparent, srgbBlend: pages.topSrgbBlend)
            pages.topPage?.setEffectiveTransparent(effectiveTransparent)
            let drew = pages.topPage != nil && surface.isAttached
            let animating = pages.stepTopFrame(dt: 1.0 / 60.0)
            if drew { surface.markPresented() }
            let document = pages.takeDocumentPick()
            let presence = pages.takeUserPresence()
            let (editorSnap, windowSync) = pages.sampleEditor(fieldTapped: false)
            imeBoundsPx = editorSnap.boundsPx
            let changed = selection.synchronize(pages.topSelectionTarget, now: nowSeconds)
            let selWake = selectionState.wakeAfterSeconds(now: nowSeconds)
            _ = handle(.frameDone(
                drew: drew, animating: animating || changed,
                wakeAfterSeconds: selWake,
                editor: editorSnap.config,
                imeRestart: editorSnap.reset || windowSync.restartInput,
                fieldTap: editorSnap.fieldTap
            ))
            if let selection = windowSync.updateSelection {
                imeSelection = selection
                #if os(Android)
                rune_android_update_ime_selection(selection.selStart, selection.selEnd,
                                                  selection.composingStart, selection.composingEnd)
                #endif
            }
            if case .start(let request) = document {
                if let startDocumentPick {
                    startDocumentPick(request)
                } else {
                    pages.deliverDocumentPick(request.id, .error(AndroidPicker.errNoLauncher))
                }
            }
            if let presence {
                if let startUserPresence,
                   AndroidUserPresence.plan(apiLevel: Int(apiLevel), allowDeviceCredential: presence.allowDeviceCredential) != .unavailable {
                    startUserPresence(presence)
                } else {
                    pages.deliverUserPresence(presence.id, .failure(.unavailable))
                }
            }

        case .detachHost:
            selection.reset()
            lastWakeDelayMs = nil
            imeBoundsPx = nil
            imeSelection = nil
            lastImeState = nil
            // A new Java View needs each option even if the value is
            // unchanged since the old View was detached.
            excludeFromCapture = false
            backGestureIntercept = false
            surfaceTranslucent = false
        case .shutdown:
            picker.cancel()
            selection.reset()
            pages.shutdown()
            #if os(Android)
            media.shutdown()
            #endif
            didShutdown = true
        }
    }

    /// Submit an Android selection gesture in logical coordinates. Pixel
    /// events are divided by the density of the receiving view at the bridge.
    @discardableResult
    public func handleSelection(_ event: AndroidSelectionEvent) -> Bool {
        guard !machineState.inactiveHost else { return false }
        let wake = selection.handle(event, target: pages.topSelectionTarget, now: nowSeconds)
        if wake { _ = handle(.wake) }
        #if os(Android)
        if !wake { synchronizeBoundView() }
        #endif
        return wake
    }
}
