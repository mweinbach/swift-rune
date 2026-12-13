import Foundation
import RuneMotion
import RuneRef

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#elseif canImport(WinSDK)
import WinSDK
#elseif canImport(WASILibc)
import WASILibc
#endif

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Unified Cross-Platform RuneApp Entry Point

/// Reports invalid CLI arguments with status 2 and other native startup failures with status 1.
public enum RuneStartup {
    @discardableResult
    internal static func handleResult(
        _ result: Result<Void, any Error>,
        writeStderr: (String) -> Void = { message in
            if let data = "\(message)\n".data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
        },
        exitProcess: (Int32) -> Void = { code in
            #if os(WASI)
            fatalError("startup failed with exit code \(code)")
            #elseif canImport(WinSDK)
            WinSDK.ExitProcess(UInt32(code))
            #else
            exit(code)
            #endif
        }
    ) -> Bool {
        if case .failure(let error) = result {
            #if os(WASI)
            fatalError("\(error)")
            #else
            if error is ToolingCheckFailed {
                // The check runner has already printed the differences.
                exitProcess(3)
            } else if case let ToolingError.invalidArgument(message) = error {
                writeStderr(message)
                exitProcess(2)
            } else {
                writeStderr("\(error)")
                exitProcess(1)
            }
            return false
            #endif
        }
        return true
    }

    public static func started(_ result: Result<Void, any Error>) {
        handleResult(result)
    }

    public static func started(_ body: () throws -> Void) {
        handleResult(Result { try body() })
    }
}

/// Cross-platform entry point for running a `Rune` application (`RuneApp.run(spec)`).
///
/// Checks CLI headless flags (`--snap`, `--tree`, `--script`, `--frames`, `--strip`) first on
/// every platform, then launches the native platform host (`MacOSApp`, `IOSApp`, `Win32App`,
/// `LinuxApp`, `AndroidApp`, or `WebApp`).
public enum RuneApp {
    @MainActor
    public static func run<State>(_ spec: AppSpec<State>, arguments: [String]? = nil) throws {
        guard let parsed = try RuneStartup.arguments(arguments) else { return }
        if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(parsed.extraArgs) }
        try RuneStartup.validateScene(parsed, names: spec.sceneRegistry.names)
        if parsed.isHeadlessRequested {
            return try StartupScope.runHeadlessProcess(parsed) { _ in
                _ = try HeadlessRunner.run(spec, args: parsed)
            }
        }
        try GpuBackendPolicy.checkWindowBackend()
        #if os(Windows) || os(Linux)
        MediaPlaybackGate.enable()
        #endif

        ReadySignal.runStarts()
        defer { ReadySignal.clear() }

        #if os(macOS)
        try MacOSApp.run(spec, parsed: parsed)
        #elseif canImport(UIKit) && !os(watchOS)
        try IOSApp.run(spec, parsed: parsed)
        #elseif os(Windows)
        try Win32App.run(spec, parsed: parsed)
        #elseif os(Linux)
        try LinuxApp.run(spec, parsed: parsed)
        #elseif os(Android)
        try AndroidApp.run(spec, parsed: parsed)
        #elseif os(WASI)
        try WebApp.run(spec, parsed: parsed)
        #else
        _ = try HeadlessRunner.run(spec, args: parsed)
        #endif
    }

    @MainActor
    public static func run<State>(_ app: App<State>, arguments: [String]? = nil) throws {
        let effectiveArgs = arguments ?? app.runOptions.arguments
        guard let parsed = try RuneStartup.arguments(effectiveArgs) else { return }
        if StartupScope.current == nil { ToolingProcessArgs.setProcessExtra(parsed.extraArgs) }
        if parsed.isHeadlessRequested {
            return try StartupScope.runHeadlessProcess(parsed) { _ in
                try runConfigured(app, parsed: parsed)
            }
        }
        try runConfigured(app, parsed: parsed)
    }

    @MainActor
    internal static func runConfigured<State>(_ app: App<State>, parsed: ToolingArgs) throws {
        var app = app
        app.runOptions.arguments = nil
        try RuneStartup.validateApp(app, args: parsed)
        if parsed.isHeadlessRequested {
            _ = try HeadlessRunner.run(app, args: parsed)
            return
        }
        try GpuBackendPolicy.checkWindowBackend(app.gpuBackendPreference)
        #if os(Windows) || os(Linux)
        MediaPlaybackGate.enable()
        #endif
        // Browser hosts own both inline and in-canvas windows. Splitting
        // their root into native window entries discards the WASI session.
        #if !os(WASI)
        if !app.childWindows.isEmpty {
            var rootApp = app
            rootApp.childWindows = []
            var rootSpec = AppWindowSpec.fromApp("main", rootApp)
            rootSpec.childWindows = app.childWindows
            try RuneMultiWindow.runConfigured([rootSpec.boxed()], options: app.runOptions, parsed: parsed,
                                              launch: DesktopLaunchConfig(app: app))
            return
        }
        #endif

        ReadySignal.runStarts()
        defer { ReadySignal.clear() }

        #if os(macOS)
        try MacOSApp.run(app, parsed: parsed)
        #elseif canImport(UIKit) && !os(watchOS)
        try IOSApp.run(app, parsed: parsed)
        #elseif os(Windows)
        try Win32App.run(app, parsed: parsed)
        #elseif os(Linux)
        try LinuxApp.run(app, parsed: parsed)
        #elseif os(Android)
        try AndroidApp.run(app, parsed: parsed)
        #elseif os(WASI)
        try WebApp.run(app, parsed: parsed)
        #else
        _ = try HeadlessRunner.run(app, args: parsed)
        #endif
    }

    /// Runs `spec` and reports failures through `RuneStartup`.
    @MainActor
    public static func runOrExit<State>(_ spec: AppSpec<State>, arguments: [String]? = nil) {
        RuneStartup.startApplication {
            try run(spec, arguments: arguments)
        }
    }

    /// Runs `app` and reports failures through `RuneStartup`.
    @MainActor
    public static func runOrExit<State>(_ app: App<State>, arguments: [String]? = nil) {
        RuneStartup.startApplication {
            try run(app, arguments: arguments)
        }
    }
}

// MARK: - 1. SystemAccent (platform/accent.rs)

/// The user's accent colour and keyboard focus ring colour, each for a light and a dark
/// appearance (`rune::platform::SystemAccent`).
public struct SystemAccent: Sendable, Equatable {
    public let lightAccent: Color
    public let darkAccent: Color
    public let lightFocus: Color
    public let darkFocus: Color

    /// macOS's default blue (`#007AFF` light, `#0A84FF` dark) and its focus ring at 50%.
    public static let `default` = SystemAccent(
        lightAccent: Color.srgb(0, 122.0 / 255.0, 1),
        darkAccent: Color.srgb(10.0 / 255.0, 132.0 / 255.0, 1)
    )

    public let lightSelection: Color
    public let darkSelection: Color

    public init(lightAccent: Color, darkAccent: Color) {
        self.init(lightAccent: lightAccent, darkAccent: darkAccent,
                  lightFocus: lightAccent.scaleAlpha(0.5), darkFocus: darkAccent.scaleAlpha(0.5))
    }

    public init(lightAccent: Color, darkAccent: Color, lightFocus: Color, darkFocus: Color,
                lightSelection: Color? = nil, darkSelection: Color? = nil) {
        self.lightAccent = lightAccent
        self.darkAccent = darkAccent
        self.lightFocus = lightFocus
        self.darkFocus = darkFocus
        self.lightSelection = lightSelection ?? lightAccent.scaleAlpha(0.3)
        self.darkSelection = darkSelection ?? darkAccent.scaleAlpha(0.3)
    }

    public func withFocus(light: Color, dark: Color) -> SystemAccent {
        SystemAccent(lightAccent: lightAccent, darkAccent: darkAccent, lightFocus: light, darkFocus: dark,
                     lightSelection: lightSelection, darkSelection: darkSelection)
    }

    public func withSelection(light: Color, dark: Color) -> SystemAccent {
        SystemAccent(lightAccent: lightAccent, darkAccent: darkAccent, lightFocus: lightFocus, darkFocus: darkFocus,
                     lightSelection: light, darkSelection: dark)
    }

    public func selection(dark: Bool) -> Color {
        dark ? darkSelection : lightSelection
    }

    private final class AccentSlot: @unchecked Sendable {
        let lock = NSLock()
        var value = SystemAccent.default
    }
    private static let slot = AccentSlot()

    internal static func setCurrent(_ accent: SystemAccent) {
        slot.lock.withLock { slot.value = accent }
    }

    internal static var cached: SystemAccent {
        slot.lock.withLock { slot.value }
    }

    public func accent(dark: Bool) -> Color {
        dark ? darkAccent : lightAccent
    }

    public func focus(dark: Bool) -> Color {
        dark ? darkFocus : lightFocus
    }

    /// Reads the current OS accent colour when available, else returns `.default`.
    public static func systemAccent() -> SystemAccent {
        #if os(macOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                if let mainAccent { return mainAccent }
                return refreshMacOSAccent()
            }
        }
        return cached
        #elseif os(Windows)
        return WindowsPreferences.read().accent
        #elseif os(Linux)
        return LinuxSystemSettings.current.accent
        #else
        return cached
        #endif
    }

    #if os(macOS)
    // AppKit samples and publishes these colors on the main actor. Keep a
    // main-actor copy for paint, and a protected snapshot for worker reads.
    @MainActor private static var mainAccent: SystemAccent?

    @MainActor @discardableResult
    static func refreshMacOSAccent() -> SystemAccent {
        let value = readMacOSAccent() ?? .default
        setCurrent(value)
        mainAccent = value
        return value
    }

    @MainActor
    private static func readMacOSAccent() -> SystemAccent? {
        func resolve(_ color: NSColor, dark: Bool) -> Color? {
            let name: NSAppearance.Name = dark ? .darkAqua : .aqua
            guard let app = NSAppearance(named: name) else { return nil }
            var out: Color?
            app.performAsCurrentDrawingAppearance {
                if let rgb = color.usingColorSpace(.sRGB) {
                    out = Color.srgb(
                        Float(rgb.redComponent),
                        Float(rgb.greenComponent),
                        Float(rgb.blueComponent),
                        Float(rgb.alphaComponent)
                    )
                }
            }
            return out
        }
        guard let light = resolve(.controlAccentColor, dark: false),
              let dark = resolve(.controlAccentColor, dark: true) else {
            return nil
        }
        var base = SystemAccent(lightAccent: light, darkAccent: dark)
        if let fLight = resolve(.keyboardFocusIndicatorColor, dark: false),
           let fDark = resolve(.keyboardFocusIndicatorColor, dark: true) {
            base = base.withFocus(light: fLight, dark: fDark)
        }
        if let light = resolve(.selectedTextBackgroundColor, dark: false),
           let dark = resolve(.selectedTextBackgroundColor, dark: true) {
            base = base.withSelection(light: light, dark: dark)
        }
        return base
    }
    #endif
}

// MARK: - 2. Activation (platform/activation.rs)

/// Forwarded XDG/desktop activation token for focusing an already-mapped window.
public struct ActivationToken: Sendable, Hashable, Codable {
    public let rawValue: String

    public init?(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.rawValue = trimmed
    }
}

public protocol WindowActivator: Sendable {
    func activate(token: ActivationToken) -> Bool
}

public final class NoopWindowActivator: WindowActivator, @unchecked Sendable {
    private let lock = NSLock()
    public private(set) var receivedTokens: [ActivationToken] = []

    public init() {}

    public func activate(token: ActivationToken) -> Bool {
        lock.lock()
        receivedTokens.append(token)
        lock.unlock()
        return true
    }
}

// MARK: - 3. AppIcon & AppIconChoice (platform/app_icon.rs, #2200)

/// Validated RGBA8 application icon image (`rune::platform::app_icon`).
public struct AppIcon: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let rgba: Data

    public init?(width: Int, height: Int, rgba: Data) {
        guard width > 0, height > 0, width <= 4096, height <= 4096 else { return nil }
        guard rgba.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

/// Application icon choice supporting bundle reset, single image, or adaptive light/dark pair
/// (`rune::AppIcon`, `#2200`).
public enum AppIconChoice: Sendable, Equatable {
    /// Restore the application bundle / executable's built-in icon.
    case bundle
    /// Display a single encoded image (PNG, JPEG, ICNS, etc.) in all appearances.
    case image(Data)
    /// Display separate encoded images for light and dark system/app appearances.
    case pair(light: Data, dark: Data)

    /// Returns the image bytes to show for `dark`, or `nil` for `.bundle`.
    public func shown(dark: Bool) -> Data? {
        switch self {
        case .bundle:
            return nil
        case .image(let bytes):
            return bytes
        case .pair(let light, let darkBytes):
            return dark ? darkBytes : light
        }
    }

    /// Whether this choice adapts to light/dark appearance changes.
    public var followsAppearance: Bool {
        if case .pair = self { return true }
        return false
    }

    /// All encoded image payloads carried by this choice.
    public func images() -> [Data] {
        switch self {
        case .bundle:
            return []
        case .image(let bytes):
            return [bytes]
        case .pair(let light, let dark):
            return [light, dark]
        }
    }
}

/// Validation / platform error returned by `setAppIcon` and `setAppIconChoice`.
public struct AppIconError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Process-wide application icon choice registry (`platform/app_icon.rs`).
public enum AppIconRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var currentChoice: (generation: UInt64, icon: AppIconChoice)? = nil
    nonisolated(unsafe) private static var nextGeneration: UInt64 = 1
    nonisolated(unsafe) private static var resourceIdStorage: UInt16? = nil
    #if os(Linux) || os(Windows)
    nonisolated(unsafe) private static var desktopArtwork: DesktopAppIcon?
    static func install(on window: OpaquePointer) {
        let current = lock.withLock { desktopArtwork }
        current?.install(on: window)
    }
    #endif

    public static var current: AppIconChoice? {
        lock.withLock { currentChoice?.icon }
    }

    public static var generation: UInt64 {
        lock.withLock { currentChoice?.generation ?? 0 }
    }

    public static var resourceId: UInt16? {
        lock.withLock { resourceIdStorage }
    }

    public static func setResource(_ id: UInt16) {
        lock.withLock {
            resourceIdStorage = id
            #if os(Windows)
            desktopArtwork = .resource(id)
            #endif
        }
    }

    public static func resetForTesting() {
        lock.withLock {
            currentChoice = nil
            resourceIdStorage = nil
            #if os(Linux) || os(Windows)
            desktopArtwork = nil
            #endif
        }
    }

    /// Validates `bytes` as a decodable image (macOS `NSImage` or minimal magic-byte check elsewhere).
    internal static func isValidEncodedImage(_ bytes: Data) -> Bool {
        guard !bytes.isEmpty else { return false }
        #if os(macOS)
        return NSImage(data: bytes) != nil
        #elseif canImport(UIKit)
        return UIImage(data: bytes) != nil
        #elseif os(Linux) || os(Windows)
        return (try? DecodedImage.decode(data: bytes, id: "rune:icon-validation", stillOnly: true)) != nil
        #else
        // PNG, JPEG, GIF, WebP, BMP, ICO, ICNS magic header check on headless/non-Apple platforms.
        let b = [UInt8](bytes.prefix(12))
        if b.count >= 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return true } // PNG
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return true } // JPEG
        if b.count >= 6, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return true } // GIF
        if b.count >= 4, b[0] == 0x69, b[1] == 0x63, b[2] == 0x6E, b[3] == 0x73 { return true } // ICNS
        if b.count >= 4, b[0] == 0x00, b[1] == 0x00, b[2] == 0x01, b[3] == 0x00 { return true } // ICO
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return true } // WEBP
        return false
        #endif
    }

    /// Whether a custom icon (`.image` or `.pair`) has been configured rather than the default
    /// bundle/executable icon (`platform/app_icon.rs::has_custom_icon`, `#3052`).
    public static var hasCustomIcon: Bool {
        lock.withLock {
            guard let choice = currentChoice?.1 else { return false }
            if case .bundle = choice { return false }
            return true
        }
    }

    /// Registers the one-shot macOS `NSApplicationDidFinishLaunchingNotification` observer so any
    /// pre-`run` icon waits until AppKit finishes launching (`platform/app_icon.rs::launched`, `#3052`).
    public static func observeLaunch() {
        MacOSDeferredAppIconGate.shared.observeLaunch()
    }

    /// Marks macOS launch complete and dispatches any queued pre-`run` icon (`#3052`).
    @discardableResult
    public static func finishLaunch() -> Bool {
        MacOSDeferredAppIconGate.shared.finishLaunch()
    }

    /// Event-loop fallback settling a deferred pre-`run` icon if AppKit already finished launching (`#3052`).
    @discardableResult
    public static func settle(isLaunching: Bool = false) -> Bool {
        MacOSDeferredAppIconGate.shared.settle(isLaunching: isLaunching)
    }

    /// Sets the process-wide application icon choice (`rune::set_app_icon_choice`).
    public static func setChoice(_ icon: AppIconChoice, applyNative: Bool = true) throws {
        #if os(Linux) || os(Windows)
        let prepared = try DesktopAppIcon.prepare(icon)
        #else
        for bytes in icon.images() {
            guard isValidEncodedImage(bytes) else {
                throw AppIconError("set_app_icon_choice: the bytes aren't an image AppKit reads")
            }
        }
        #endif
        let gen: UInt64 = lock.withLock {
            let g = nextGeneration
            nextGeneration &+= 1
            currentChoice = (g, icon)
            #if os(Windows)
            if applyNative { desktopArtwork = prepared ?? resourceIdStorage.map(DesktopAppIcon.resource) }
            #elseif os(Linux)
            if applyNative { desktopArtwork = prepared }
            #endif
            return g
        }
        let isCustom: Bool
        if case .bundle = icon {
            isCustom = false
        } else {
            isCustom = true
        }
        #if os(macOS)
        if applyNative {
            MacOSDeferredAppIconGate.shared.recordIconRequest(isCustom: isCustom) {
                Self.applyMacOSChoice(generation: gen)
            }
        } else {
            MacOSDeferredAppIconGate.shared.recordIconRequest(isCustom: isCustom, apply: {})
        }
        #else
        let _ = (gen, applyNative, isCustom)
        #endif
    }

    #if os(macOS)
    /// Re-applies the stored `AppIconChoice` to `NSApplication.shared.applicationIconImage`
    /// using the application's effective appearance (`platform/app_icon/mac.rs`).
    public static func applyMacOSChoice(generation expectedGen: UInt64? = nil, darkOverride: Bool? = nil) {
        let work = { @MainActor in
            let snapshot: (UInt64, AppIconChoice)? = lock.withLock { currentChoice }
            guard let (gen, choice) = snapshot else { return }
            if let expectedGen, gen != expectedGen { return }
            let isDark: Bool
            if let darkOverride {
                isDark = darkOverride
            } else {
                let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
                isDark = (match == .darkAqua)
            }
            if let bytes = choice.shown(dark: isDark), let image = NSImage(data: bytes) {
                NSApp?.applicationIconImage = image
            } else {
                NSApp?.applicationIconImage = nil
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { work() }
        }
    }
    #endif
}

/// Sets a single encoded application icon image (`rune::set_app_icon`).
public func setAppIcon(_ bytes: Data) throws {
    do {
        try AppIconRegistry.setChoice(.image(bytes))
    } catch let error as AppIconError {
        throw AppIconError(error.message.replacingOccurrences(of: "set_app_icon_choice", with: "set_app_icon"))
    }
}

/// Sets the application icon choice (`.bundle`, `.image`, or adaptive `.pair`) (`rune::set_app_icon_choice`).
public func setAppIconChoice(_ icon: AppIconChoice) throws {
    try AppIconRegistry.setChoice(icon)
}

/// Sets the Windows executable icon resource id (`rune::set_app_icon_resource`).
public func setAppIconResource(_ id: UInt16) {
    AppIconRegistry.setResource(id)
}

// MARK: - 4. DisplayLink & FramePacer (platform/display_link.rs)

/// Cross-platform frame pacing configuration and tick state (`rune::platform::display_link`).
public struct FramePacer: Sendable, Equatable {
    public var targetFPS: Double
    public private(set) var lastFrameTimestamp: Double?
    public private(set) var frameCount: UInt64 = 0

    public init(targetFPS: Double = 60.0) {
        self.targetFPS = max(1.0, targetFPS)
    }

    public var frameInterval: Double {
        1.0 / targetFPS
    }

    public mutating func step(at timestamp: Double) -> Double {
        let dt: Double
        if let prev = lastFrameTimestamp {
            dt = max(0.0, min(0.25, timestamp - prev))
        } else {
            dt = frameInterval
        }
        lastFrameTimestamp = timestamp
        frameCount &+= 1
        return dt
    }
}

/// When a display-link-paced surface's next frame draws (`platform/display_link_machine.rs::Opportunity`).
public enum DisplayLinkOpportunity: Sendable, Equatable {
    /// On this tick, which presents at its target timestamp (seconds).
    case tick(Double)
    /// At once, aimed at no tick (`rested`).
    case now
    /// At once via one-shot urgent admission, bypassing `.wait` once (`#2531`).
    case urgentNow
    /// On a later tick.
    case wait

    /// The frame's target presentation time if it draws now (`some(nil)` when aimed at no tick),
    /// or `nil` when it waits (`Opportunity::target`).
    public var target: Double?? {
        switch self {
        case .tick(let target): return .some(.some(target))
        case .now, .urgentNow: return .some(.none)
        case .wait: return nil
        }
    }

    /// Whether this opportunity bypassed display-link `.wait` via one-shot urgent admission.
    public var urgentAdmitted: Bool {
        self == .urgentNow
    }
}

/// Deterministic display-link pacing state machine (`platform/display_link.rs`).
public struct DisplayLinkPacer: Sendable, Equatable {
    public private(set) var running: Bool
    public var framePeriod: Double
    public private(set) var lastPresent: Double?
    public private(set) var lastTarget: Double?
    private var pendingTickTarget: Double?

    public init(framePeriod: Double = 1.0 / 60.0, running: Bool = false) {
        self.framePeriod = max(1e-6, framePeriod)
        self.running = running
    }

    public mutating func start() {
        running = true
    }

    public mutating func stop() {
        running = false
        pendingTickTarget = nil
    }

    public mutating func enqueueTick(target: Double) {
        pendingTickTarget = target
    }

    public mutating func presented(at timestamp: Double) {
        lastPresent = timestamp
    }

    public func tickAfter(_ now: Double) -> Double {
        now + framePeriod
    }

    public func defersStart(at now: Double) -> Bool {
        Self.defersStart(
            running: running,
            lastPresent: lastPresent,
            lastTarget: lastTarget,
            now: now,
            period: framePeriod
        )
    }

    public mutating func nextFrame(now: Double) -> DisplayLinkOpportunity {
        start()
        let tick = pendingTickTarget
        pendingTickTarget = nil
        let next = Self.opportunity(
            tick: tick,
            lastPresent: lastPresent,
            lastTarget: lastTarget,
            now: now,
            period: framePeriod
        )
        switch next {
        case .tick(let target):
            lastTarget = target
        case .now, .urgentNow:
            lastTarget = now
        case .wait:
            break
        }
        return next
    }

    public static func opportunity(
        tick: Double?,
        lastPresent: Double?,
        lastTarget: Double?,
        now: Double,
        period: Double
    ) -> DisplayLinkOpportunity {
        if let target = tick,
           permits(lastPresent: lastPresent, lastTarget: lastTarget, target: target, now: now, period: period) {
            return .tick(target)
        }
        if rested(lastPresent: lastPresent, lastTarget: lastTarget, now: now, period: period) {
            return .now
        }
        return .wait
    }

    public static func permits(
        lastPresent: Double?,
        lastTarget: Double?,
        target: Double,
        now: Double,
        period: Double
    ) -> Bool {
        // The quarter-period burst guard (#3002) now caps at 2 ms,
        // admitting on-time refreshes after a late submit.
        DisplayLinkCore.rejection(lastPresent: lastPresent, lastTarget: lastTarget, lastTick: nil,
                                  target: target, now: now, period: period, hwPeriod: period) == nil
    }

    public static func rested(
        lastPresent: Double?,
        lastTarget: Double?,
        now: Double,
        period: Double
    ) -> Bool {
        let eps = 1e-12
        let targetPassed = lastTarget.map { $0 <= now + eps } ?? true
        let presentRested = lastPresent.map { max(0.0, now - $0) + eps >= period * 1.5 } ?? true
        return targetPassed && presentRested
    }

    public static func defersStart(
        running: Bool,
        lastPresent: Double?,
        lastTarget: Double?,
        now: Double,
        period: Double
    ) -> Bool {
        !running && rested(lastPresent: lastPresent, lastTarget: lastTarget, now: now, period: period)
    }
}

// MARK: - 4b. DisplayLinkCore Machine (`platform/display_link_machine.rs`, #1814, #2109, #2118, #2531, #2664)

/// Constants for macOS display-link coasting, steering, Low Power Mode, and thermal pacing.
public enum DisplayLinkConstants {
    public static let preciseScrollWindow: Double = 0.100
    public static let lowPowerFrame: Double = 1.0 / 60.0
    public static let thermalSeriousAmbientFrame: Double = 1.0 / 30.0
    public static let thermalCriticalSteeredFrame: Double = 1.0 / 30.0
    public static let thermalCriticalAmbientFrame: Double = 1.0 / 20.0
    public static let powerPollInterval: Double = 1.0
    public static let steeredIdle: Double = 0.600
    public static let steeredRunGap: Double = 0.100
    public static let steeredRunMax: Double = 2.0
    public static let keepAlive: Double = 0.150
    public static let keepAliveMinTicks: UInt8 = 8
    public static let keepAliveMaxTicks: UInt8 = 30

    /// Number of idle ticks the display link coasts (~150 ms) before stopping.
    public static func keepAliveTicks(period: Double) -> UInt8 {
        guard period > 0, period.isFinite else { return keepAliveMaxTicks }
        let raw = (keepAlive / period).rounded()
        let clamped = min(max(raw, Double(keepAliveMinTicks)), Double(keepAliveMaxTicks))
        return UInt8(clamped)
    }

    public static func powerPollDue(lastCheck: Double?, now: Double) -> Bool {
        guard let lastCheck else { return true }
        return max(0.0, now - lastCheck) >= powerPollInterval
    }
}

/// Thermal pressure levels driving display-link frame pacing (`platform/display_link_machine.rs::ThermalState`).
public enum DisplayLinkThermalState: Int, Comparable, Sendable, Equatable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Base cap applied to all frames (including user-steered motion).
    public var steeredPeriod: Double? {
        switch self {
        case .nominal, .fair: return nil
        case .serious: return DisplayLinkConstants.lowPowerFrame
        case .critical: return DisplayLinkConstants.thermalCriticalSteeredFrame
        }
    }

    /// Cap applied to unsteered (ambient) frames.
    public var ambientPeriod: Double? {
        switch self {
        case .nominal: return nil
        case .fair: return DisplayLinkConstants.lowPowerFrame
        case .serious: return DisplayLinkConstants.thermalSeriousAmbientFrame
        case .critical: return DisplayLinkConstants.thermalCriticalAmbientFrame
        }
    }

    /// Reads the host's current thermal state (`ThermalPressure.current()`).
    public static func current() -> DisplayLinkThermalState {
        switch ThermalPressure.current() {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        }
    }
}

/// Whether an unbroken run of presented frames followed the last live input closely enough
/// to stay at full display rate past `steeredIdle` (up to `steeredRunMax`).
public enum DisplayLinkSteeredRun: Equatable, Sendable {
    case none
    case active(lastPresent: Double)
}

/// Whether recent user input is steering this window's motion (`Steering`).
public enum DisplayLinkSteering: Equatable, Sendable {
    case ambient
    case steered(lastInput: Double, run: DisplayLinkSteeredRun)

    public func isSteered(at now: Double) -> Bool {
        switch self {
        case .ambient:
            return false
        case .steered(let lastInput, let run):
            let sinceInput = max(0.0, now - lastInput)
            if sinceInput <= DisplayLinkConstants.steeredIdle + 1e-12 {
                return true
            }
            guard sinceInput <= DisplayLinkConstants.steeredRunMax + 1e-12 else { return false }
            if case .active(let lastPresent) = run {
                return max(0.0, now - lastPresent) <= DisplayLinkConstants.steeredRunGap + 1e-12
            }
            return false
        }
    }
}

public enum DisplayLinkSteeringEvent: Equatable, Sendable {
    case input(at: Double)
    case presented(at: Double)
    case focusLost
}

/// Pure transition for `DisplayLinkSteering` (`step_steering`).
public func stepDisplayLinkSteering(state: inout DisplayLinkSteering, event: DisplayLinkSteeringEvent) {
    switch (state, event) {
    case (.steered(_, .active(let lastPresent)), .input(let at)):
        let run: DisplayLinkSteeredRun =
            max(0.0, at - lastPresent) <= DisplayLinkConstants.steeredRunGap + 1e-12
            ? .active(lastPresent: lastPresent)
            : .none
        state = .steered(lastInput: at, run: run)
    case (_, .input(let at)):
        state = .steered(lastInput: at, run: .none)
    case (_, .focusLost):
        state = .ambient
    case (.ambient, .presented):
        break
    case (.steered(let lastInput, let run), .presented(let at)):
        let nextRun: DisplayLinkSteeredRun
        switch run {
        case .none:
            nextRun = max(0.0, at - lastInput) <= DisplayLinkConstants.steeredRunGap + 1e-12
                ? .active(lastPresent: at)
                : .none
        case .active(let lastPresent):
            nextRun = max(0.0, at - lastPresent) <= DisplayLinkConstants.steeredRunGap + 1e-12
                ? .active(lastPresent: at)
                : .none
        }
        let candidate = DisplayLinkSteering.steered(lastInput: lastInput, run: nextRun)
        state = candidate.isSteered(at: at) ? candidate : .ambient
    }
}

/// Operating mode of a display link (`platform/display_link_machine.rs::LinkState`).
public enum DisplayLinkState: Equatable, Sendable {
    case stopped
    case active
    case coasting(ticksLeft: UInt8)

    public var isActive: Bool {
        self == .active
    }

    public var hardwareRunning: Bool {
        self != .stopped
    }
}

public enum DisplayLinkEvent: Equatable, Sendable {
    case start
    case startFailed
    case coast(period: Double)
    case coastImmediate
    case coastTick
    case stopIfExpired
    case stop
}

public enum DisplayLinkEffect: Equatable, Sendable {
    case startLink
    case resumeActive
    case armCoast(ticksLeft: UInt8)
    case wakeToStop
    case stopLink
}

/// Pure transition for `DisplayLinkState` (`platform/display_link_machine.rs::step`).
@discardableResult
public func stepDisplayLink(state: inout DisplayLinkState, event: DisplayLinkEvent) -> [DisplayLinkEffect] {
    switch (state, event) {
    case (.stopped, .start):
        state = .active
        return [.startLink]
    case (.coasting, .start):
        state = .active
        return [.resumeActive]
    case (.active, .start):
        return []
    case (.active, .startFailed):
        state = .stopped
        return []
    case (.active, .coast(let period)), (.coasting, .coast(let period)):
        let ticks = DisplayLinkConstants.keepAliveTicks(period: period)
        state = .coasting(ticksLeft: ticks)
        return [.armCoast(ticksLeft: ticks)]
    case (.stopped, .coast):
        return []
    case (.coasting(let ticksLeft), .coastTick) where ticksLeft > 1:
        state = .coasting(ticksLeft: ticksLeft - 1)
        return []
    case (.coasting(let ticksLeft), .coastTick) where ticksLeft == 1:
        state = .coasting(ticksLeft: 0)
        return [.wakeToStop]
    case (.coasting(let ticksLeft), .stopIfExpired) where ticksLeft == 0:
        state = .stopped
        return [.stopLink]
    case (.active, .stop), (.coasting, .stop), (.active, .coastImmediate), (.coasting, .coastImmediate):
        state = .stopped
        return [.stopLink]
    default:
        return []
    }
}

/// One-shot urgent frame admission bypassing `.wait` once (`UrgentAdmission`, `#2531`).
public enum UrgentAdmission: Equatable, Sendable {
    case idle
    case armed
}

public enum UrgentEvent: Equatable, Sendable {
    case request
    case consume
}

public enum UrgentEffect: Equatable, Sendable {
    case admitOnce
}

@discardableResult
public func stepUrgentAdmission(state: inout UrgentAdmission, event: UrgentEvent) -> [UrgentEffect] {
    switch (state, event) {
    case (.idle, .request), (.armed, .request):
        state = .armed
        return []
    case (.armed, .consume):
        state = .idle
        return [.admitOnce]
    case (.idle, .consume):
        return []
    }
}

/// A rejected display tick can be distinguished from an ordinary idle wait.
public enum PacingSkip: Sendable, Equatable {
    case stale, submitGap, targetGap, drain
}

/// Clock-injected macOS display-link pacing core (`platform/display_link_machine.rs::DisplayLinkCore`).
public struct DisplayLinkCore: Equatable, Sendable {
    fileprivate struct Claim: Equatable, Sendable {
        var at: Double
        var target: Double
    }

    private var lastTick: Claim?
    private var preciseScrollUntil: Double?
    public private(set) var drain = PresentDrain()
    public private(set) var state: DisplayLinkState = .stopped
    public private(set) var lastPresent: Double? = nil
    public private(set) var lastTarget: Double? = nil
    public private(set) var period: Double
    public private(set) var capped: Bool = false
    public private(set) var thermal: DisplayLinkThermalState = .nominal
    public private(set) var ambientPeriod: Double? = nil
    public private(set) var unfocusedPeriod: Double? = nil
    public private(set) var focused: Bool = true
    public private(set) var steering: DisplayLinkSteering = .ambient
    public private(set) var urgent: UrgentAdmission = .idle

    public init(period: Double = 1.0 / 60.0) {
        self.period = period > 0 && period.isFinite ? period : (1.0 / 60.0)
    }

    public var isPaced: Bool { state.isActive }
    public var hardwareRunning: Bool { state.hardwareRunning }
    public var isUrgent: Bool { urgent == .armed }

    public var framePeriod: Double {
        var p = period
        if capped {
            p = max(p, DisplayLinkConstants.lowPowerFrame)
        }
        if let thermalPeriod = thermal.steeredPeriod {
            p = max(p, thermalPeriod)
        }
        return p
    }

    /// Effective frame period at `now`: steered frames use `framePeriod`, while unsteered frames
    /// compose monotonically with thermal ambient caps, `ambientPeriod`, and (when unfocused) `unfocusedPeriod`.
    public func capPeriod(at now: Double) -> Double? {
        var p = capped ? DisplayLinkConstants.lowPowerFrame : 0
        if let thermalPeriod = thermal.steeredPeriod { p = max(p, thermalPeriod) }
        if !steering.isSteered(at: now) {
            if let thermalAmb = thermal.ambientPeriod {
                p = max(p, thermalAmb)
            }
            if let ambient = ambientPeriod {
                p = max(p, ambient)
            }
            if !focused, let unfocused = unfocusedPeriod {
                p = max(p, unfocused)
            }
        }
        return p > 0 ? p : nil
    }

    public func framePeriod(at now: Double) -> Double {
        max(period, capPeriod(at: now) ?? 0)
    }

    public var refreshHz: Double {
        1.0 / framePeriod
    }

    public mutating func setPeriod(_ period: Double) {
        if period > 0, period.isFinite {
            if abs(self.period - period) > 0.001 + 1e-12 { drain.resetForDisplay() }
            self.period = period
        }
    }

    public mutating func setCapped(_ capped: Bool) {
        self.capped = capped
    }

    public mutating func setThermal(_ thermal: DisplayLinkThermalState) {
        self.thermal = thermal
    }

    public mutating func setAmbientPeriod(_ period: Double?) {
        if let period, period > 0, period.isFinite {
            ambientPeriod = period
        } else {
            ambientPeriod = nil
        }
    }

    public mutating func setAmbientFPS(_ fps: Float?) {
        ambientPeriod = ambientPeriodFromFps(fps)
    }

    public mutating func setUnfocusedPeriod(_ period: Double?) {
        if let period, period > 0, period.isFinite {
            unfocusedPeriod = period
        } else {
            unfocusedPeriod = nil
        }
    }

    public mutating func setUnfocusedFPS(_ fps: Float?) {
        unfocusedPeriod = ambientPeriodFromFps(fps)
    }

    public mutating func setFocused(_ focused: Bool) {
        self.focused = focused
        if !focused {
            stepDisplayLinkSteering(state: &steering, event: .focusLost)
        }
    }

    public mutating func noteInput(at now: Double) {
        stepDisplayLinkSteering(state: &steering, event: .input(at: now))
    }

    public mutating func notePreciseScroll(at now: Double, active: Bool) {
        preciseScrollUntil = active ? now + DisplayLinkConstants.preciseScrollWindow : nil
    }

    public func isPreciseScrolling(at now: Double) -> Bool {
        preciseScrollUntil.map { now <= $0 } ?? false
    }

    @discardableResult
    public mutating func start() -> [DisplayLinkEffect] {
        stepDisplayLink(state: &state, event: .start)
    }

    public mutating func startFailed() {
        _ = stepDisplayLink(state: &state, event: .startFailed)
    }

    @discardableResult
    public mutating func coast() -> [DisplayLinkEffect] {
        stepDisplayLink(state: &state, event: .coast(period: period))
    }

    @discardableResult
    public mutating func coastImmediate() -> [DisplayLinkEffect] {
        stepDisplayLink(state: &state, event: .coastImmediate)
    }

    @discardableResult
    public mutating func coastTick() -> [DisplayLinkEffect] {
        stepDisplayLink(state: &state, event: .coastTick)
    }

    @discardableResult
    public mutating func stopIfExpired(callbackExpired: Bool) -> [DisplayLinkEffect] {
        if callbackExpired, case .coasting = state {
            state = .coasting(ticksLeft: 0)
        }
        return stepDisplayLink(state: &state, event: .stopIfExpired)
    }

    public mutating func admitOnce() {
        _ = stepUrgentAdmission(state: &urgent, event: .request)
    }

    @discardableResult
    public mutating func takeUrgent() -> Bool {
        !stepUrgentAdmission(state: &urgent, event: .consume).isEmpty
    }

    @discardableResult
    public mutating func stop() -> [DisplayLinkEffect] {
        _ = takeUrgent()
        lastTick = nil
        preciseScrollUntil = nil
        drain.resetQueue()
        return stepDisplayLink(state: &state, event: .stop)
    }

    public mutating func noteSubmitted(_ drawableSeq: UInt64, target: Double, cpuWork: Double) {
        drain.recordSubmitted(drawableSeq, target: target, cpuWork: cpuWork, hwPeriod: period)
    }

    public mutating func notePresented(_ drawableSeq: UInt64, presentedAt: Double?) {
        drain.recordPresented(drawableSeq, presentedAt: presentedAt, hwPeriod: period)
    }

    public mutating func noteTransactionalFrame() { drain.cancelPendingSkip() }
    public mutating func resetDrain() { drain.resetQueue() }
    public mutating func resetDisplayDrain() { drain.resetForDisplay() }

    /// Only the values consumed while reserving a tick. Submission history
    /// can advance independently while the host checks for an unchanged frame.
    public struct ClaimRollback: Sendable, Equatable {
        fileprivate var lastTarget: Double?
        fileprivate var lastTick: Claim?
        fileprivate var urgent: UrgentAdmission
        fileprivate var drainPhase: DrainPhase
    }

    public func rollbackSnapshot() -> ClaimRollback {
        ClaimRollback(lastTarget: lastTarget, lastTick: lastTick, urgent: urgent, drainPhase: drain.phase)
    }

    public mutating func claimWithRollback(tick: Double?, now: Double)
        -> (opportunity: DisplayLinkOpportunity, rollback: ClaimRollback) {
        let saved = rollbackSnapshot()
        return (claim(tick: tick, now: now), saved)
    }

    public mutating func unclaim(_ saved: ClaimRollback) {
        lastTarget = saved.lastTarget
        lastTick = saved.lastTick
        urgent = saved.urgent
        drain.restorePhase(saved.drainPhase)
    }

    public mutating func claim(tick: Double?, now: Double) -> DisplayLinkOpportunity {
        claimWithSkip(tick: tick, staleTick: false, now: now).opportunity
    }

    public mutating func claimWithSkip(tick: Double?, staleTick: Bool, now: Double)
        -> (opportunity: DisplayLinkOpportunity, skip: PacingSkip?) {
        let p = framePeriod(at: now)
        let wasUrgent = takeUrgent()
        var reason: PacingSkip? = staleTick ? .stale : nil
        if let target = tick {
            reason = Self.rejection(lastPresent: lastPresent, lastTarget: lastTarget, lastTick: lastTick,
                                    target: target, now: now, period: p, hwPeriod: period)
            if reason == nil {
                let rested = DisplayLinkPacer.rested(lastPresent: lastPresent, lastTarget: lastTarget,
                                                     now: now, period: period)
                let decision = drain.onTickOpportunity(lastTarget: lastTarget, target: target, hwPeriod: period,
                                                       wasRested: rested, urgent: wasUrgent)
                lastTarget = target
                if decision == .skip {
                    lastTick = nil
                    return (.wait, .drain)
                }
                lastTick = Claim(at: now, target: target)
                return (.tick(target), nil)
            }
        }
        let rested = DisplayLinkPacer.rested(lastPresent: lastPresent, lastTarget: lastTarget,
                                             now: now, period: p)
        guard rested || wasUrgent else { return (.wait, reason) }
        if rested { drain.onGap() }
        lastTarget = now
        lastTick = nil
        return (rested ? .now : .urgentNow, nil)
    }

    public mutating func claimSlotRetry(tick: Double?, staleTick: Bool, now: Double,
                                        retryTarget: Double?, retryUrgent: Bool)
        -> (opportunity: DisplayLinkOpportunity, skip: PacingSkip?) {
        if let tick {
            let fresh = claimWithSkip(tick: tick, staleTick: staleTick, now: now)
            if fresh.opportunity != .wait { return fresh }
        }
        if let retryTarget {
            if now < retryTarget && lastTarget == retryTarget {
                takeUrgent()
                return (.tick(retryTarget), nil)
            }
        } else if retryUrgent && !isUrgent {
            admitOnce()
        }
        return claimWithSkip(tick: nil, staleTick: staleTick, now: now)
    }

    public func defersStart(at now: Double) -> Bool {
        !isUrgent && !state.isActive
            && DisplayLinkPacer.rested(
                lastPresent: lastPresent,
                lastTarget: lastTarget,
                now: now,
                period: framePeriod(at: now)
            )
    }

    public func tickAfter(_ now: Double) -> Double {
        now + framePeriod(at: now)
    }

    /// Hardware display refresh period before low-power/thermal/steering caps (`DisplayLinkCore::hw_period`, `#3002`).
    public var hwPeriod: Double { period }

    public mutating func presented(at timestamp: Double) {
        if let lastTick, timestamp - lastTick.at + 1e-12 >= framePeriod(at: timestamp) {
            self.lastTick = nil
        }
        lastPresent = timestamp
        if let lastTarget, timestamp > lastTarget { self.lastTarget = timestamp }
        stepDisplayLinkSteering(state: &steering, event: .presented(at: timestamp))
    }

    fileprivate static func rejection(
        lastPresent: Double?,
        lastTarget: Double?,
        lastTick: Claim?,
        target: Double,
        now: Double,
        period: Double,
        hwPeriod: Double
    ) -> PacingSkip? {
        let eps = 1e-12
        let minPresentGap = min(period * 0.25, 0.002)
        let minGap = abs(period - hwPeriod) <= eps
            ? (period * 0.75)
            : max(0.0, period - min(hwPeriod, period) * 0.25)
        guard now < target else { return .stale }
        if let previous = lastTick?.target ?? lastTarget, target + eps < previous + minGap {
            return .targetGap
        }
        let advancing = lastTick.map { target + eps >= $0.target + minGap && now + eps >= $0.at + minGap } ?? false
        if let lastPresent, now - lastPresent <= minPresentGap + eps && !(advancing && now > lastPresent) {
            return .submitGap
        }
        return nil
    }
}

public typealias ClaimRollback = DisplayLinkCore.ClaimRollback

extension DisplayLinkConstants {
    public static func minTickLead(hwPeriod: Double) -> Double { hwPeriod / 4 }

    /// Age and remaining scanout time are independent when callbacks are delayed.
    public static func tickIsFresh(tickAge: Double, targetLead: Double, hwPeriod: Double,
                                   wasCoasting: Bool) -> Bool {
        guard hwPeriod > 0, hwPeriod.isFinite, tickAge.isFinite, targetLead.isFinite else { return false }
        let minLead = minTickLead(hwPeriod: hwPeriod)
        let maxAge = wasCoasting ? hwPeriod * 0.75 : hwPeriod - min(0.0005, minLead)
        return tickAge <= maxAge && targetLead > minLead
    }

    public static func tickIsFreshForScroll(tickAge: Double, targetLead: Double, hwPeriod: Double,
                                            wasCoasting: Bool, preciseScroll: Bool) -> Bool {
        tickIsFresh(tickAge: tickAge, targetLead: targetLead, hwPeriod: hwPeriod,
                    wasCoasting: wasCoasting && !preciseScroll)
    }

    /// Whether a display-link tick that fired `tickAge` seconds ago is still fresh enough to drive
    /// a frame right now (`platform/display_link_machine.rs::tick_is_fresh`, `#3002`).
    ///
    /// Resuming from coasting rejects ticks older than `hwPeriod / 4`; active ticks tolerate up to
    /// `hwPeriod / 2`.
    public static func tickIsFresh(tickAge: Double, hwPeriod: Double, wasCoasting: Bool) -> Bool {
        let limit = wasCoasting ? (hwPeriod * 0.25) : (hwPeriod * 0.5)
        return tickAge <= limit + 1e-12
    }

    public static func tickIsFreshForScroll(tickAge: Double, hwPeriod: Double,
                                            wasCoasting: Bool, preciseScroll: Bool) -> Bool {
        tickIsFresh(tickAge: tickAge, hwPeriod: hwPeriod, wasCoasting: wasCoasting && !preciseScroll)
    }
}

/// Coherent `(target, firedAt)` snapshot & coasting state for display-link callbacks
/// (`platform/display_link.rs::Callback`, `#3002`).
///
/// Guarantees a single writer (`onTick`) and reader (`takeTarget`) never observe a torn
/// `(target, firedAt)` pair, coalesces active wakes until `takeTarget()`, and refreshes
/// `(target, firedAt)` silently during coasting until the final coast tick wakes once to stop.
public final class DisplayLinkCallbackSeqlock: @unchecked Sendable {
    private static let modeActive: UInt8 = 0
    private static let modeStopped: UInt8 = 1
    private static let modeExpired: UInt8 = 2

    private let lock = NSLock()
    private var seq: UInt64 = 0
    private var consumedSeq: UInt64 = 0
    private var target: UInt64 = 0
    private var firedAt: UInt64 = 0
    private var coast: UInt8 = modeActive
    private var wakePending: Bool = false

    public init() {}

    /// Arms coasting for `ticksLeft` ticks: ticks refresh `(target, firedAt)` silently until
    /// `ticksLeft` ticks elapse, at which point one wake is returned to stop the link.
    public func armCoast(_ ticksLeft: UInt8) {
        lock.lock()
        coast = ticksLeft.addingReportingOverflow(Self.modeExpired).overflow ? UInt8.max : (ticksLeft + Self.modeExpired)
        wakePending = false
        lock.unlock()
    }

    /// Resumes active wake mode without discarding the latest unread `(target, firedAt)`.
    public func armActive() {
        lock.lock()
        coast = Self.modeActive
        wakePending = false
        lock.unlock()
    }

    /// True once coasting has exhausted its ticks and the link should stop.
    public var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return coast == Self.modeStopped
    }

    public var isCoastExpired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return coast == Self.modeExpired
    }

    /// Handles one display-link callback tick; returns whether to wake the main thread.
    @discardableResult
    public func onTick(target newTarget: UInt64, firedAt newFiredAt: UInt64) -> Bool {
        lock.lock()
        guard coast != Self.modeStopped else {
            lock.unlock()
            return false
        }
        seq &+= 1
        target = newTarget
        firedAt = newFiredAt
        seq &+= 1

        let shouldWake: Bool
        if coast == Self.modeActive {
            if !wakePending {
                wakePending = true
                shouldWake = true
            } else {
                shouldWake = false
            }
        } else if coast > Self.modeExpired {
            coast -= 1
            shouldWake = (coast == Self.modeExpired)
        } else {
            shouldWake = false
        }
        lock.unlock()
        return shouldWake
    }

    /// Clears `wakePending` and returns the latest unread `(target, firedAt)` pair,
    /// or `(0, 0)` if no new tick arrived since the previous read or `reset()`.
    public func takeTarget() -> (target: UInt64, firedAt: UInt64) {
        let snapshot = takeTargetSeq()
        return (snapshot.target, snapshot.firedAt)
    }

    public struct Consumption: Equatable, Sendable {
        fileprivate let seq, previous: UInt64
    }

    public func takeTargetSeq() -> (target: UInt64, firedAt: UInt64, consumed: Consumption?) {
        lock.lock()
        defer { lock.unlock() }
        wakePending = false
        guard seq != consumedSeq else { return (0, 0, nil) }
        let consumed = Consumption(seq: seq, previous: consumedSeq)
        consumedSeq = seq
        return (target, firedAt, consumed)
    }

    /// Undo a tentative claim only while this remains the latest tick.
    public func unconsume(_ consumed: Consumption) {
        lock.lock()
        defer { lock.unlock() }
        if seq == consumed.seq, consumedSeq == seq, target != 0 { consumedSeq = consumed.previous }
    }

    public func pauseStopped() {
        lock.lock()
        coast = Self.modeStopped
        wakePending = false
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        coast = Self.modeStopped
        wakePending = false
        consumedSeq = seq
        target = 0
        firedAt = 0
        lock.unlock()
    }
}

// MARK: - 5. Embed (platform/embed.rs)

/// Configuration for embedding a Rune surface inside a host container view.
public struct EmbedHostConfig: Sendable, Equatable {
    public var transparentBackground: Bool
    public var forwardScrollEvents: Bool
    public var initialSize: Vec2
    public var frameLatency: UInt32?

    public init(
        transparentBackground: Bool = false,
        forwardScrollEvents: Bool = true,
        initialSize: Vec2 = Vec2(640, 480),
        frameLatency: UInt32? = nil
    ) {
        self.frameLatency = frameLatency.map { min(max($0, 1), 2) }
        self.transparentBackground = transparentBackground
        self.forwardScrollEvents = forwardScrollEvents
        self.initialSize = initialSize
    }
}

// MARK: - 6. IME State & Candidate Window (platform/ime.rs & ime/windows.rs)

/// Clause within an active IME composition string (`rune::edit::Clause`).
public struct ImeClause: Sendable, Equatable, Codable {
    public var utf8Range: Range<Int>
    public var isTarget: Bool

    public init(utf8Range: Range<Int>, isTarget: Bool = false) {
        self.utf8Range = utf8Range
        self.isTarget = isTarget
    }
}

/// Focused field text published to the platform IME for reconversion (`rune::edit::ImeText`).
public struct ImeText: Sendable, Equatable {
    public var startUTF8: Int
    public var text: String
    public var selectionUTF8: Range<Int>

    public init(startUTF8: Int = 0, text: String, selectionUTF8: Range<Int>) {
        self.startUTF8 = startUTF8
        self.text = text
        self.selectionUTF8 = selectionUTF8
    }
}

/// Active IME preedit composition state (`rune::platform::ime::ImePreedit`).
public struct ImePreedit: Sendable, Equatable {
    public var text: String
    public var cursorUTF8: Range<Int>?
    public var clauses: [ImeClause]

    public init(text: String, cursorUTF8: Range<Int>? = nil, clauses: [ImeClause] = []) {
        self.text = text
        self.cursorUTF8 = cursorUTF8
        self.clauses = clauses
    }
}

/// Screen-space anchor rectangle for the OS IME candidate window (`rune::platform::ime`).
public struct ImeCandidateWindow: Sendable, Equatable {
    public var caretRect: MotionRect
    public var isVisible: Bool

    public init(caretRect: MotionRect = .zero, isVisible: Bool = false) {
        self.caretRect = caretRect
        self.isVisible = isVisible
    }
}

/// Cross-platform input method state machine tracking composition, reconversion, and cancellation.
public struct InputMethodState: Sendable, Equatable {
    public private(set) var isEnabled: Bool = false
    public private(set) var preedit: ImePreedit?
    public private(set) var candidateWindow: ImeCandidateWindow = ImeCandidateWindow()
    public private(set) var publishedText: ImeText?

    public init() {}

    public mutating func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            cancelComposition()
        }
    }

    public mutating func updatePreedit(_ preedit: ImePreedit?) {
        self.preedit = preedit
        self.candidateWindow.isVisible = isEnabled && (preedit != nil)
    }

    public mutating func commit(_ committed: String) -> String {
        preedit = nil
        candidateWindow.isVisible = false
        return committed
    }

    public mutating func cancelComposition() {
        preedit = nil
        candidateWindow.isVisible = false
    }

    public mutating func updateCandidateRect(_ rect: MotionRect) {
        candidateWindow.caretRect = rect
    }

    public mutating func syncSurroundingText(_ text: ImeText?) {
        publishedText = text
    }
}

// MARK: - 7. MainQueueDispatcher (platform/main_queue.rs)

/// Thread-safe queue of closures drained on the platform UI thread (`rune::platform::main_queue`).
public final class MainQueueDispatcher: @unchecked Sendable {
    public static let shared = MainQueueDispatcher()

    private let lock = NSLock()
    private var pending: [@Sendable () -> Void] = []

    public init() {}

    public func enqueue(_ work: @escaping @Sendable () -> Void) {
        lock.lock()
        pending.append(work)
        lock.unlock()
        #if os(WASI)
        WASIEventLoop.wake(after: 0)
        #endif
    }

    public func drain() -> Int {
        lock.lock()
        let items = pending
        pending.removeAll(keepingCapacity: true)
        lock.unlock()
        for item in items {
            item()
        }
        return items.count
    }

    public var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }
}

// MARK: - 8. SystemPreferences & ScrollBars (platform/preferences.rs & scroll_bars.rs)

/// System high-contrast / forced-colors palette (`rune::platform::SystemContrast`).
public struct SystemContrast: Sendable, Equatable {
    public var window: Color
    public var text: Color
    public var highlight: Color
    public var highlightText: Color
    public var disabled: Color
    public var button: Color
    public var buttonText: Color
    public var link: Color

    public init(
        window: Color,
        text: Color,
        highlight: Color,
        highlightText: Color,
        disabled: Color,
        button: Color,
        buttonText: Color,
        link: Color
    ) {
        self.window = window
        self.text = text
        self.highlight = highlight
        self.highlightText = highlightText
        self.disabled = disabled
        self.button = button
        self.buttonText = buttonText
        self.link = link
    }

    /// `RUNE_CONTRAST=aquatic|desert|dusk|night-sky`: Windows 11 high-contrast preset colours (#816).
    public static func preset(named name: String) -> SystemContrast? {
        let hexes: [String]
        switch name.lowercased() {
        case "aquatic":
            hexes = ["#202020", "#ffffff", "#8ee3f0", "#263b50", "#a6a6a6", "#75e9fc"]
        case "desert":
            hexes = ["#fffaef", "#3d3d3d", "#903909", "#fff5e3", "#6d6d6d", "#1c5e75"]
        case "dusk":
            hexes = ["#2d3236", "#ffffff", "#a1bfde", "#212d3b", "#a6a6a6", "#70ebde"]
        case "night-sky", "nightsky":
            hexes = ["#000000", "#ffffff", "#d6b4fd", "#2b2b2b", "#a6a6a6", "#8080ff"]
        default:
            return nil
        }
        let c = hexes.map { Color.hex($0) ?? .black }
        return SystemContrast(
            window: c[0],
            text: c[1],
            highlight: c[2],
            highlightText: c[3],
            disabled: c[4],
            button: c[0],
            buttonText: c[1],
            link: c[5]
        )
    }

    /// Reads `RUNE_CONTRAST` from the environment if set and valid.
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> SystemContrast? {
        guard let name = env["RUNE_CONTRAST"] else { return nil }
        return preset(named: name)
    }
}

/// Platform scroll bar visibility preference (`rune::platform::scroll_bars`).
public enum ScrollBarStyle: String, Sendable, Equatable, Codable {
    case overlay
    case alwaysVisible
}

/// User's "Show scroll bars" preference (`rune::platform::scroll_bars::ScrollBars`).
public enum ScrollBars: String, Sendable, Equatable, Hashable, Codable {
    case automatic
    case whenScrolling
    case always

    public func isOverlay(scrollerOverlay: Bool) -> Bool {
        #if os(iOS) || os(tvOS) || os(visionOS)
        return true
        #else
        switch self {
        case .automatic:
            return scrollerOverlay
        case .whenScrolling:
            return true
        case .always:
            return false
        }
        #endif
    }

    public static func parseAppleShowScrollBars(_ raw: String?) -> ScrollBars {
        switch raw {
        case "Always": return .always
        case "WhenScrolling": return .whenScrolling
        default: return .automatic
        }
    }
}

/// Resolved scroll-bar settings (`rune::platform::scroll_bars::SystemScrollBars`).
public struct SystemScrollBars: Sendable, Equatable, Hashable {
    public var bars: ScrollBars
    public var scrollerOverlay: Bool
    public var jumpToClick: Bool

    public static let `default` = SystemScrollBars(bars: .whenScrolling, scrollerOverlay: true, jumpToClick: false)

    public init(bars: ScrollBars = .whenScrolling, scrollerOverlay: Bool = true, jumpToClick: Bool = false) {
        self.bars = bars
        self.scrollerOverlay = scrollerOverlay
        self.jumpToClick = jumpToClick
    }

    public var isOverlay: Bool {
        bars.isOverlay(scrollerOverlay: scrollerOverlay)
    }

    public func withOverride(_ bars: ScrollBars?) -> SystemScrollBars {
        guard let bars else { return self }
        var copy = self
        copy.bars = bars
        return copy
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: SystemScrollBars?

    public static func current() -> SystemScrollBars {
        #if os(macOS)
        lock.lock()
        defer { lock.unlock() }
        if let existing = cached {
            return existing
        }
        if Thread.isMainThread {
            let read = MainActor.assumeIsolated { readMacOS() }
            cached = read
            return read
        }
        return .default
        #elseif os(Windows)
        return WindowsPreferences.scrollBars()
        #elseif os(Linux)
        return LinuxSystemSettings.current.scrollBars
        #else
        return .default
        #endif
    }

    public static func reread() -> SystemScrollBars {
        #if os(macOS)
        lock.lock()
        defer { lock.unlock() }
        if Thread.isMainThread {
            let read = MainActor.assumeIsolated { readMacOS() }
            cached = read
            return read
        }
        return cached ?? .default
        #elseif os(Windows)
        return WindowsPreferences.rereadScrollBars()
        #elseif os(Linux)
        return LinuxSystemSettings.current.scrollBars
        #else
        return .default
        #endif
    }

    #if os(macOS)
    @MainActor
    private static func readMacOS() -> SystemScrollBars {
        let defaults = UserDefaults.standard
        let pref = defaults.string(forKey: "AppleShowScrollBars")
        let scrollerOverlay = (NSScroller.preferredScrollerStyle == .overlay)
        let jumpToClick = defaults.bool(forKey: "AppleScrollerPagingBehavior")
        return SystemScrollBars(
            bars: ScrollBars.parseAppleShowScrollBars(pref),
            scrollerOverlay: scrollerOverlay,
            jumpToClick: jumpToClick
        )
    }
    #endif
}

/// Aggregated OS accessibility & appearance preferences (`rune::platform::preferences`).
public struct SystemPreferences: Sendable, Equatable {
    public var darkMode: Bool?
    public var reducedMotion: Bool
    public var fullKeyboardAccess: Bool
    public var contrast: SystemContrast?
    public var accent: SystemAccent
    public var doubleClickInterval: Double
    public var scrollBarStyle: ScrollBarStyle

    public init(
        darkMode: Bool? = nil,
        reducedMotion: Bool = false,
        fullKeyboardAccess: Bool = true,
        contrast: SystemContrast? = nil,
        accent: SystemAccent = .default,
        doubleClickInterval: Double = 0.5,
        scrollBarStyle: ScrollBarStyle = .overlay
    ) {
        self.darkMode = darkMode
        self.reducedMotion = reducedMotion
        self.fullKeyboardAccess = fullKeyboardAccess
        self.contrast = contrast
        self.accent = accent
        self.doubleClickInterval = doubleClickInterval
        self.scrollBarStyle = scrollBarStyle
    }

    public static func current() -> SystemPreferences {
        let envContrast = SystemContrast.fromEnvironment()
        #if os(macOS)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let fka: Bool
        if Thread.isMainThread {
            fka = MainActor.assumeIsolated { NSApplication.shared.isFullKeyboardAccessEnabled }
        } else {
            fka = true
        }
        let dci = NSEvent.doubleClickInterval
        let sb = SystemScrollBars.current()
        let sbStyle: ScrollBarStyle = sb.isOverlay ? .overlay : .alwaysVisible
        return SystemPreferences(
            darkMode: nil,
            reducedMotion: rm,
            fullKeyboardAccess: fka,
            contrast: envContrast,
            accent: SystemAccent.systemAccent(),
            doubleClickInterval: dci,
            scrollBarStyle: sbStyle
        )
        #elseif canImport(UIKit) && !os(watchOS)
        let rm: Bool
        if Thread.isMainThread {
            rm = MainActor.assumeIsolated { UIAccessibility.isReduceMotionEnabled }
        } else {
            rm = false
        }
        return SystemPreferences(
            darkMode: nil,
            reducedMotion: rm,
            fullKeyboardAccess: true,
            contrast: envContrast,
            accent: .default,
            doubleClickInterval: 0.4,
            scrollBarStyle: .overlay
        )
        #elseif os(Windows)
        return WindowsPreferences.read(contrast: envContrast)
        #elseif os(Linux)
        return LinuxSystemSettings.current.preferences(contrast: envContrast)
        #elseif os(Android)
        return SystemPreferences(reducedMotion: AndroidHostSettings.reducedMotion, contrast: envContrast)
        #else
        return SystemPreferences(contrast: envContrast)
        #endif
    }
}

// MARK: - 9. ReadySignal (platform/ready_signal.rs)

/// Writes `$RUNE_READY_DIR/<bundle_id>.<pid>` when the first window becomes ready, and removes it on exit.
public enum ReadySignal {
    public static let envVar = "RUNE_READY_DIR"
    public static let runeVersion = "0.1.0"

    public enum WrittenState: Sendable, Equatable {
        case notYet
        case noFile
        case at(URL)
    }

    public struct SignalPayload: Sendable, Equatable {
        public let pid: UInt32
        public let bundleId: String
        public let readyMs: UInt64

        public init(pid: UInt32, bundleId: String, readyMs: UInt64) {
            self.pid = pid
            self.bundleId = bundleId
            self.readyMs = readyMs
        }

        private static func escapeJSONString(_ input: String) -> String {
            var out = ""
            out.reserveCapacity(input.count)
            for scalar in input.unicodeScalars {
                switch scalar.value {
                case 0x22: out += "\\\""
                case 0x5C: out += "\\\\"
                case 0x08: out += "\\b"
                case 0x0C: out += "\\f"
                case 0x0A: out += "\\n"
                case 0x0D: out += "\\r"
                case 0x09: out += "\\t"
                case 0x00..<0x20:
                    out += String(format: "\\u%04x", scalar.value)
                default:
                    out.unicodeScalars.append(scalar)
                }
            }
            return out
        }

        public func jsonLine() -> String {
            let escaped = Self.escapeJSONString(bundleId)
            return "{\"pid\":\(pid),\"bundle_id\":\"\(escaped)\",\"ready_ms\":\(readyMs),\"rune\":\"\(runeVersion)\"}"
        }

        public func write(in directory: URL?) -> URL? {
            guard let dir = directory, !dir.path.isEmpty, !dir.path.utf8.contains(0),
                  !bundleId.utf8.contains(0) else { return nil }
            do {
                #if os(Windows) || os(WASI)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                #else
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                #endif
                let cleanBundle = bundleId
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "\\", with: "_")
                let fileName = "\(cleanBundle).\(pid)"
                let target = dir.appendingPathComponent(fileName)
                let line = jsonLine() + "\n"
                #if os(WASI)
                // WASI has no global temporary directory. Stage the file in the same preopened directory.
                let staged = dir.appendingPathComponent(".rune-ready-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: staged) }
                try Data(line.utf8).write(to: staged, options: .withoutOverwriting)
                guard rename(staged.path, target.path) == 0 else { return nil }
                #else
                try Data(line.utf8).write(to: target, options: .atomic)
                #endif
                return target
            } catch {
                return nil
            }
        }
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var runStartTimestamp: TimeInterval?
    private nonisolated(unsafe) static var written: WrittenState = .notYet
    private nonisolated(unsafe) static var atExitRegistered: Bool = false

    public static var currentPID: UInt32 {
        #if os(WASI)
        return 1
        #else
        return UInt32(max(0, ProcessInfo.processInfo.processIdentifier))
        #endif
    }

    public static func defaultBundleId() -> String {
        if let id = Bundle.main.bundleIdentifier, !id.isEmpty {
            return id
        }
        #if !os(WASI)
        if let executable = Bundle.main.executableURL?.lastPathComponent, !executable.isEmpty {
            return executable
        }
        #endif
        if let exe = CommandLine.arguments.first, !exe.isEmpty {
            let base = URL(fileURLWithPath: exe).lastPathComponent
            if !base.isEmpty { return base }
        }
        return "rune-app"
    }

    public static func runStarts() {
        lock.lock()
        let first = runStartTimestamp == nil
        if first {
            runStartTimestamp = RuneExecutionContext.hostUptime
        }
        lock.unlock()
        if first { PerfLaunch.runStarts() }
    }

    public static func ready() {
        PerfLaunch.firstFrame()
        let dirPath = ProcessInfo.processInfo.environment[envVar]
        let url = dirPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        _ = readyIn(url)
    }

    @discardableResult
    public static func readyIn(_ directory: URL?, forceResetForTesting: Bool = false) -> WrittenState {
        lock.lock()
        defer { lock.unlock() }
        if forceResetForTesting {
            written = .notYet
        }
        guard written == .notYet else { return written }
        guard let dir = directory, !dir.path.isEmpty else {
            written = .noFile
            return written
        }
        let now = RuneExecutionContext.hostUptime
        let elapsedMs: UInt64
        if let age = PerfLaunch.processAge(), age.isFinite, age >= 0,
           let value = UInt64(exactly: (age * 1000).rounded(.down)) {
            elapsedMs = value
        } else if let start = runStartTimestamp {
            elapsedMs = UInt64(exactly: (max(0.0, now - start) * 1000).rounded(.down)) ?? 0
        } else {
            elapsedMs = 0
        }
        let payload = SignalPayload(pid: currentPID, bundleId: defaultBundleId(), readyMs: elapsedMs)
        if let path = payload.write(in: dir) {
            written = .at(path)
            if !atExitRegistered {
                atExitRegistered = true
                #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
                atexit {
                    ReadySignal.clear()
                }
                #endif
            }
        } else {
            written = .noFile
        }
        return written
    }

    public static func clear() {
        // An exit handler may run while the writing thread is suspended.
        // Never wait on that thread, and only remove files we published.
        guard lock.try() else { return }
        guard case .at(let url) = written else { lock.unlock(); return }
        written = .noFile
        lock.unlock()
        removeSignal(at: url)
    }

    static func removeSignal(at url: URL) {
        // A replaced path can now be a directory. Never recursively remove it.
        #if os(Windows)
        _ = url.path.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
        #else
        _ = unlink(url.path)
        #endif
    }
}

// MARK: - 10. ReopenHandler (platform/reopen.rs)

/// Tracks dock/taskbar reopen requests when no window is visible (`rune::platform::reopen`).
public final class ReopenHandler: @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: [@Sendable () -> Void] = []

    public init() {}

    public func onReopen(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        callbacks.append(handler)
        lock.unlock()
    }

    public func trigger() {
        lock.lock()
        let copy = callbacks
        lock.unlock()
        for cb in copy {
            cb()
        }
    }
}

/// Reads the OS reduced-transparency accessibility preference (`#2576`).
public func systemReducedTransparency() -> Bool {
    #if os(Android)
    return SystemPreferences.reducedTransparency()
    #elseif os(macOS)
    return NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    #elseif canImport(UIKit) && !os(watchOS)
    if Thread.isMainThread {
        return MainActor.assumeIsolated { UIAccessibility.isReduceTransparencyEnabled }
    }
    return false
    #else
    return false
    #endif
}

/// Reads the user's ordered BCP-47 preferred languages (`#2053`).
public func systemLanguages() -> [String] {
    PlatformLanguages.read()
}

/// Reads the system text scale factor (`#2575`).
public func systemTextScale() -> Float {
    SystemTextScale.current()
}

// MARK: - 11. Display Queries & Display Queue Watch (`window/displays.rs`, `window/display_queue.rs`)

internal final class DisplayQueueRegistry: @unchecked Sendable {
    static let shared = DisplayQueueRegistry()
    private struct Entry {
        let pending: () -> Bool
        let dispatch: () -> Void
    }

    private let lock = NSLock()
    private var nextId: UInt64 = 1
    private var closed = false
    private var orderedIds: [UInt64] = []
    private var entries: [UInt64: Entry] = [:]
    private var inFlight = Set<UInt64>()
    private var lastDisplays: [DisplayInfo] = []

    func register(pending: @escaping () -> Bool, dispatch: @escaping () -> Void) -> DisplayQueueWatch {
        let id: UInt64? = lock.withLock {
            if closed { return nil }
            let assigned = nextId
            nextId &+= 1
            orderedIds.append(assigned)
            entries[assigned] = Entry(pending: pending, dispatch: dispatch)
            return assigned
        }
        guard let id else {
            return DisplayQueueWatch(id: 0)
        }
        return DisplayQueueWatch(id: id) { [weak self] in
            self?.unregister(id: id)
        }
    }

    func unregister(id: UInt64) {
        guard id != 0 else { return }
        let removed = lock.withLock {
            orderedIds.removeAll { $0 == id }
            return entries.removeValue(forKey: id)
        }
        // A capture can own another watch. Release it after unlocking.
        withExtendedLifetime(removed) {}
    }

    private func withCallbacks(_ id: UInt64, _ body: (Entry) -> Bool) -> Bool {
        guard let entry = lock.withLock({ () -> Entry? in
            guard !closed, let value = entries[id], inFlight.insert(id).inserted else { return nil }
            return value
        }) else { return false }
        defer { _ = lock.withLock { inFlight.remove(id) } }
        return body(entry)
    }

    func hasWatches() -> Bool {
        lock.withLock { !closed && !entries.isEmpty }
    }

    func hasPending() -> Bool {
        let ids: [UInt64] = lock.withLock { closed ? [] : orderedIds }
        for id in ids {
            if withCallbacks(id, { $0.pending() }) { return true }
        }
        return false
    }

    /// Dispatches every registered watch whose `pending()` returns `true` in registration order.
    /// Safe when a callback drops its own `DisplayQueueWatch` or registers a new watch (`#2402`).
    func dispatchPending() {
        let ids: [UInt64] = lock.withLock { closed ? [] : orderedIds }
        for id in ids {
            _ = withCallbacks(id) { entry in
                guard entry.pending(), lock.withLock({ !closed && entries[id] != nil }) else { return false }
                entry.dispatch()
                return true
            }
        }
    }

    /// Stops every watch and drops all registered closures strictly before `App.onDisplayClose`.
    func closeAll() {
        let dropped: [Entry] = lock.withLock {
            closed = true
            let list = Array(entries.values)
            entries.removeAll()
            orderedIds.removeAll()
            return list
        }
        withExtendedLifetime(dropped) {}
    }

    func reopenForRun() {
        lock.withLock {
            closed = false
            lastDisplays.removeAll(keepingCapacity: true)
        }
    }

    func cachedDisplays() -> [DisplayInfo] {
        lock.withLock { lastDisplays }
    }

    func setCachedDisplays(_ displays: [DisplayInfo]) {
        lock.withLock { lastDisplays = displays }
    }
}

/// Registers a display-rate producer that wants to drain work on each display tick (`rune::watch_display_queue`).
public func watchDisplayQueue(
    pending: @escaping () -> Bool,
    dispatch: @escaping () -> Void
) -> DisplayQueueWatch {
    DisplayQueueRegistry.shared.register(pending: pending, dispatch: dispatch)
}

/// Known displays attached to the system (`rune::displays`).
public func displays() -> [DisplayInfo] {
    if let scope = StartupScope.current, scope.headless { return scope.displays }
    let cached = DisplayQueueRegistry.shared.cachedDisplays()
    if !cached.isEmpty { return cached }
    #if os(macOS) || os(Linux) || os(Windows)
    if Thread.isMainThread {
        let live = MainActor.assumeIsolated { (try? DesktopDisplays.connected()) ?? [] }
        if !live.isEmpty {
            DisplayQueueRegistry.shared.setCachedDisplays(live)
            return live
        }
    }
    #endif
    return []
}

/// Scale factor of the primary display, if known (`rune::primary_display_scale`, `#1705`).
public func primaryDisplayScale() -> Float? {
    let list = displays()
    if let primary = list.first(where: { $0.primary }) ?? list.first,
       primary.scale.isFinite, primary.scale > 0 {
        return Float(primary.scale)
    }
    #if os(macOS)
    if Thread.isMainThread {
        return MainActor.assumeIsolated {
            guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
            let scale = Float(screen.backingScaleFactor)
            return scale.isFinite && scale > 0 ? scale : nil
        }
    }
    #endif
    return nil
}
