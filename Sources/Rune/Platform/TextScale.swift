import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit) && !os(watchOS)
import UIKit
#elseif os(Windows)
import CRuneWin32
#endif

extension SystemTextScale {
    public static let macOSDefaultBodyPoints: Double = 13

    public static func fromMacOSBodyPoints(_ points: Double) -> Float? {
        fromDouble(points / macOSDefaultBodyPoints)
    }

    public static func resolveMacOSScale(preferredBodyPoints: Double?, systemFontSize: Double?) -> Float {
        preferredBodyPoints.flatMap(fromMacOSBodyPoints) ?? systemFontSize.flatMap(fromMacOSBodyPoints) ?? defaultScale
    }

    /// NSFont must be queried on the AppKit thread. GTK and X11 have a
    /// similar restriction, so the native host publishes preferences as
    /// they change and all other readers see its latest value.
    private final class Reading: @unchecked Sendable {
        let lock = NSLock()
        var value: Float = 1
    }
    private static let reading = Reading()

    @discardableResult
    static func publish(_ value: Float) -> Float {
        let next = sanitize(value) ?? defaultScale
        reading.lock.withLock { reading.value = next }
        return next
    }

    public static func cached(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Float {
        if let value = preset(env) { return value }
        #if os(Linux)
        if PreferencesLeftToApp.isLeft { return defaultScale }
        #endif
        return reading.lock.withLock { reading.value }
    }

    static func readPlatform(_ env: [String: String]) -> Float {
        #if os(macOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                let preferred = NSFont.preferredFont(forTextStyle: .body, options: [:])
                return publish(resolveMacOSScale(preferredBodyPoints: Double(preferred.pointSize),
                                                 systemFontSize: Double(NSFont.systemFontSize)))
            }
        }
        #elseif canImport(UIKit) && !os(watchOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                let pt = Double(UIFont.preferredFont(forTextStyle: .body).pointSize)
                return publish(fromIOSBodyPoints(pt) ?? defaultScale)
            }
        }
        #elseif os(Windows)
        return publish(fromDouble(rune_win_text_scale()) ?? defaultScale)
        #endif
        #if !os(Windows)
        return cached(env)
        #endif
    }

    public enum LinuxDisplay: Sendable, Equatable {
        case unknown, wayland, x11
    }

    static func winitX11ScaleOverride(_ raw: String?) -> Bool {
        raw?.isEmpty == false
    }

    /// An X11 host that already incorporated Xft.dpi into the window's
    /// pixel scale must not apply the GNOME text factor a second time.
    static func resolveLinuxScale(display: LinuxDisplay, xftDPI: Double?,
                                  winitScaleOverride: Bool, osScale: Float) -> Float {
        if display == .x11, !winitScaleOverride, let dpi = xftDPI, dpi.isFinite, dpi > 0 {
            return defaultScale
        }
        return sanitize(osScale) ?? defaultScale
    }

    final class LinuxDisplayState: @unchecked Sendable {
        private let lock = NSLock()
        private var currentDisplay: LinuxDisplay = .unknown
        private var xftActive: Bool?
        private var generation: UInt64 = 0

        var display: LinuxDisplay { lock.withLock { currentDisplay } }

        func setDisplay(wayland: Bool, leftToApp: Bool, winitScaleOverride: Bool,
                        readXftDPI: () -> Double?) {
            lock.withLock {
                generation &+= 1
                currentDisplay = wayland ? .wayland : .x11
                xftActive = wayland ? false : nil
            }
            if !wayland, !leftToApp {
                refreshX11DPI(winitScaleOverride: winitScaleOverride, readXftDPI: readXftDPI)
            }
        }

        func refreshX11DPI(winitScaleOverride: Bool, readXftDPI: () -> Double?) {
            let request = lock.withLock { () -> UInt64? in
                generation &+= 1
                guard currentDisplay == .x11, !winitScaleOverride else {
                    xftActive = false
                    return nil
                }
                return generation
            }
            guard let request else { return }
            let active = readXftDPI().map { $0.isFinite && $0 > 0 } ?? false
            lock.withLock {
                if generation == request { xftActive = active }
            }
        }

        func resolveCurrent(leftToApp: Bool, winitScaleOverride: Bool,
                            readXftDPI: () -> Double?, readOSScale: () -> Float) -> Float {
            if leftToApp { return defaultScale }
            if lock.withLock({ currentDisplay == .x11 && (winitScaleOverride || xftActive == nil) }) {
                refreshX11DPI(winitScaleOverride: winitScaleOverride, readXftDPI: readXftDPI)
            }
            return resolveCached(leftToApp: false, readOSScale: readOSScale)
        }

        func resolveCached(leftToApp: Bool, readOSScale: () -> Float) -> Float {
            if leftToApp { return defaultScale }
            let (display, active) = lock.withLock { (currentDisplay, xftActive == true) }
            return resolveLinuxScale(display: display, xftDPI: active ? 96 : nil,
                                     winitScaleOverride: false, osScale: active ? defaultScale : readOSScale())
        }
    }
}
