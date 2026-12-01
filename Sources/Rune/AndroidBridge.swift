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
        .init(className: runeViewClass, methodName: "nativeInit", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeSurfaceCreated", signature: "(Landroid/view/Surface;IIFZ)V"),
        .init(className: runeViewClass, methodName: "nativeSurfaceChanged", signature: "(IIF)V"),
        .init(className: runeViewClass, methodName: "nativeSurfaceDestroyed", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeFrame", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeInsets", signature: "(IIIIIF)V"),
        .init(className: runeViewClass, methodName: "nativeDarkMode", signature: "(Z)V"),
        .init(className: runeViewClass, methodName: "nativeResume", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativePause", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeDestroy", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeBack", signature: "()Z"),
        .init(className: runeViewClass, methodName: "nativeTouch", signature: "(IIIFFJ)V"),
        .init(className: runeViewClass, methodName: "nativeLongPressTimeout", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "nativeFilePickResult", signature: "(J[Ljava/lang/String;[Ljava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeFilePickCancel", signature: "(J)V"),
        .init(className: runeViewClass, methodName: "nativeFilePickError", signature: "(JLjava/lang/String;)V"),
        .init(className: runeViewClass, methodName: "nativeCommitText", signature: "(Ljava/lang/String;)Z"),
        .init(className: runeViewClass, methodName: "nativeSetComposingText", signature: "(Ljava/lang/String;I)Z"),
        .init(className: runeViewClass, methodName: "nativeSetComposingRegion", signature: "(II)Z"),
        .init(className: runeViewClass, methodName: "nativeFinishComposingText", signature: "()Z"),
        .init(className: runeViewClass, methodName: "nativeSetSelection", signature: "(II)Z"),
        .init(className: runeViewClass, methodName: "nativeDeleteSurrounding", signature: "(II)Z"),
        .init(className: runeViewClass, methodName: "nativeDeleteSurroundingCodePoints", signature: "(II)Z"),
        .init(className: runeViewClass, methodName: "nativeGetTextBeforeCursor", signature: "(I)Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetTextAfterCursor", signature: "(I)Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetSelectedText", signature: "()Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetWindowText", signature: "()Ljava/lang/String;"),
        .init(className: runeViewClass, methodName: "nativeGetSelection", signature: "()[I"),
        .init(className: runeViewClass, methodName: "nativeEditorAction", signature: "(I)Z"),
        .init(className: runeViewClass, methodName: "nativeKeyDown", signature: "(IIII)Z"),
        .init(className: runeViewClass, methodName: "nativeKeyUp", signature: "(IIII)Z"),
        .init(className: runeViewClass, methodName: "nativeSelectionHandleGrab", signature: "(IFF)V"),
        .init(className: runeViewClass, methodName: "nativeSelectionHandleMove", signature: "(FF)V"),
        .init(className: runeViewClass, methodName: "nativeSelectionHandleRelease", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeSelectionCaretTap", signature: "()V"),
        .init(className: runeViewClass, methodName: "nativeSelectionToolbarAction", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "nativeA11yCreateNodeInfo", signature: "(Landroid/view/View;I)Landroid/view/accessibility/AccessibilityNodeInfo;"),
        .init(className: runeViewClass, methodName: "nativeA11yFindFocus", signature: "(Landroid/view/View;I)Landroid/view/accessibility/AccessibilityNodeInfo;"),
        .init(className: runeViewClass, methodName: "nativeA11yPerformAction", signature: "(IILandroid/os/Bundle;)Z"),
        .init(className: runeViewClass, methodName: "nativeA11yHoverEvent", signature: "(Landroid/view/MotionEvent;)Z"),
    ]

    /// Native methods registered on `dev.rune.RuneClipboard`.
    public static let runeClipboardNativeMethods: [AndroidNativeMethodSpec] = [
        .init(className: runeClipboardClass, methodName: "nativeOnPrimaryClipChanged", signature: "()V"),
    ]

    /// Java/Kotlin callback methods invoked from native code on `dev.rune.RuneView`.
    public static let runeViewCallbacks: [AndroidViewCallbackSpec] = [
        .init(className: runeViewClass, methodName: "scheduleFrame", signature: "()V"),
        .init(className: runeViewClass, methodName: "cancelFrame", signature: "()V"),
        .init(className: runeViewClass, methodName: "scheduleWakeAfter", signature: "(J)V"),
        .init(className: runeViewClass, methodName: "requestWake", signature: "()V"),
        .init(className: runeViewClass, methodName: "setImeState", signature: "(ZIIZ)V"),
        .init(className: runeViewClass, methodName: "updateImeSelection", signature: "(IIII)V"),
        .init(className: runeViewClass, methodName: "performHaptic", signature: "(I)V"),
        .init(className: runeViewClass, methodName: "openUrl", signature: "(Ljava/lang/String;)Z"),
        .init(className: runeViewClass, methodName: "startDocumentPick", signature: "(JZZLjava/lang/String;[Ljava/lang/String;Ljava/lang/String;)Z"),
        .init(className: runeViewClass, methodName: "openDocumentFd", signature: "(Ljava/lang/String;Ljava/lang/String;)I"),
        .init(className: runeViewClass, methodName: "updateSelectionUi", signature: AndroidSelection.updateSelectionUiSignature),
        .init(className: runeViewClass, methodName: "getClipboard", signature: "()Ldev/rune/RuneClipboard;"),
        .init(className: runeViewClass, methodName: "setSurfaceTranslucent", signature: "(Z)V"),
    ]

    /// Java/Kotlin callback methods invoked from native code on `dev.rune.RuneClipboard`.
    public static let runeClipboardCallbacks: [AndroidViewCallbackSpec] = [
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
    public private(set) var machineState = AndroidMachineState()
    public private(set) var selectionState = AndroidSelectionState()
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
    public private(set) var lastImeState: (editor: AndroidEditorConfig?, restart: Bool)? = nil
    public private(set) var performedHaptics: [Int32] = []
    public private(set) var lastSelectionPresentation: AndroidSelectionPresentation = AndroidSelectionPresentation()
    public private(set) var surfaceTranslucent: Bool = false
    public private(set) var surfaceTranslucentUpdates: [Bool] = []
    public private(set) var didShutdown: Bool = false

    /// Optional surface configuration hook invoked by `.attachSurface` (for testing attach failure recovery, `r574`).
    public var attachConfigure: ((AndroidSurfaceConfiguration) -> Result<Void, AndroidSurfaceError>)? = nil

    /// Returns the new translucent state when `pages.topTransparent` differs from what was last
    /// pushed to `RuneView.setSurfaceTranslucent(boolean)` (`Host::take_surface_translucent_sync`, #3036).
    public func takeSurfaceTranslucentSync() -> Bool? {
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
        let effects = AndroidMachine.step(&machineState, event: event).array
        for effect in effects {
            apply(effect)
        }
        if !didShutdown {
            _ = syncSurfaceTranslucent()
        }
        return effects
    }

    /// Handles a system Back press synchronously and returns whether Rune consumed it
    /// (`nativeBack` in `host.rs`).
    @discardableResult
    public func handleBack() -> Bool {
        _ = handle(.backPressed)
        let outcome = pages.handleBack()
        let consumed = outcome == .consumed
        _ = handle(.backDone(consumed: consumed))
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
                let selEffects = AndroidSelection.step(&selectionState, event: .resume).array
                applySelectionEffects(selEffects)
            case .failure:
                let follow = AndroidMachine.step(&machineState, event: .surfaceDestroyed).array
                for next in follow {
                    switch next {
                    case .cancelFrame:
                        cancelledFrames += 1
                    case .detachSurface:
                        surface.detach()
                        let selEffects = AndroidSelection.step(&selectionState, event: .suspend).array
                        applySelectionEffects(selEffects)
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
            let selEffects = AndroidSelection.step(&selectionState, event: .suspend).array
            applySelectionEffects(selEffects)

        case .setSafeArea(let insets):
            pages.setSafeArea(insets)

        case .setKeyboardInset(let dp):
            pages.setKeyboardInset(dp)

        case .setDark(let dark):
            pages.setDark(dark)

        case .setTouchLongPress(let secs):
            pages.setTouchLongPress(secs)

        case .touch(let id, let phase, let x, let y, let timeSeconds):
            pages.touch(id: id, phase: phase, x: x, y: y, timeSeconds: timeSeconds)

        case .dispatchBack:
            // Back is synchronously resolved in `handleBack()` so the JNI call can return Bool.
            break

        case .setIme(let editor, let restart):
            lastImeState = (editor, restart)
            if editor == nil {
                pages.clearImeWindow()
            }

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
            lastWakeDelayMs = Int64((clamped * 1000.0).rounded(.up))

        case .drawFrame:
            let effectiveTransparent = surface.syncTransparent(pages.topTransparent, srgbBlend: pages.topSrgbBlend)
            pages.topPage?.setEffectiveTransparent(effectiveTransparent)
            let animating = pages.stepTopFrame(dt: 1.0 / 60.0)
            let (editorSnap, _) = pages.sampleEditor(fieldTapped: false)
            let selWake = selectionState.wakeAfterSeconds(now: nowSeconds)
            _ = handle(.frameDone(
                animating: animating,
                wakeAfterSeconds: selWake,
                editor: editorSnap.config,
                imeRestart: editorSnap.reset,
                fieldTap: editorSnap.fieldTap
            ))

        case .shutdown:
            picker.cancel()
            pages.shutdown()
            didShutdown = true
        }
    }

    private func applySelectionEffects(_ effects: [AndroidSelectionEffect]) {
        for eff in effects {
            if case .apply(let presentation) = eff {
                lastSelectionPresentation = presentation
            }
        }
    }
}
