import Foundation
#if canImport(CoreText)
import CoreText
#elseif canImport(CRuneDesktopText)
import CRuneDesktopText
import RuneRef
#endif

/// Bundled fallback font faces (`Inter` and `IBM Plex Mono`) matching upstream
/// `crates/rune/src/text/default_fonts.rs`.
///
/// `FontFamiliesRegistry` defaults to empty overrides (`""`) so `TextSystem.setFamilies(sans: "", mono: "")`
/// remains a no-op; `TextSystem.resolveCTFont` falls back to these bundled families whenever no
/// override or matching installed family is active.
public enum DefaultFonts {
    public static let sansFamily = "Inter"
    public static let monoFamily = "IBM Plex Mono"

    // Match TextSystem::default and FontConfig on native platforms. Resolve
    // ui-monospace per platform while preserving explicit app family lists.
    // The browser selects its bundled monospace face before any system fallback.
    static var defaultMonoSlot: String {
        #if os(WASI)
        monoFamily
        #else
        "ui-monospace"
        #endif
    }

    /// Asset filenames (without `.ttf`) bundled under `Resources/Fonts`.
    public static let bundledFontNames: [String] = [
        "Inter-Regular",
        "Inter-Medium",
        "Inter-SemiBold",
        "IBMPlexMono-Regular",
    ]

    private static let registrationResult: Bool = {
        for name in bundledFontNames {
            if let url = fontURL(named: name), let data = try? Data(contentsOf: url) {
                FamilyAliasesRegistry.recordFontData(data)
            }
        }
        #if canImport(CoreText)
        var allOK = true
        for name in bundledFontNames {
            guard let url = fontURL(named: name) else {
                allOK = false
                continue
            }
            var error: Unmanaged<CFError>?
            let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            if !ok {
                if let cfError = error?.takeRetainedValue(),
                   CFErrorGetCode(cfError) == CTFontManagerError.alreadyRegistered.rawValue {
                    continue
                }
                allOK = false
            }
        }
        return allOK
        #elseif os(WASI)
        // Browser FontFace assets are loaded before the reactor mounts. A standalone
        // WASI process may have no filesystem or resource bundle.
        return false
        #elseif canImport(CRuneDesktopText)
        var allOK = true
        for name in bundledFontNames {
            guard let url = fontURL(named: name),
                  rune_desktop_register_font_file(url.path) != 0 else {
                allOK = false
                continue
            }
        }
        return allOK
        #else
        return false
        #endif
    }()

    /// Registers the bundled faces with the native text backend for this process.
    @discardableResult
    public static func registerIfNeeded() -> Bool {
        #if os(Android) && canImport(CRuneDesktopText)
        // NativeActivity registers APK assets before constructing the Runtime.
        return rune_android_bundled_fonts_ready() != 0
        #else
        return registrationResult
        #endif
    }

    public static var resourceBundle: Bundle { Bundle.runeModule }

    public static func fontURL(named name: String) -> URL? {
        #if os(WASI)
        // SwiftPM's Bundle.module traps when a browser has no mounted resources.
        // The web host registers the shipped faces through FontFace instead.
        nil
        #else
        Bundle.runeModule.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.runeModule.resourceURL?.appendingPathComponent("Fonts/\(name).ttf")
            .takeIfExists()
            ?? Bundle.runeModule.url(forResource: name, withExtension: "ttf", subdirectory: "Resources/Fonts")
            ?? Bundle.runeModule.url(forResource: name, withExtension: "ttf")
        #endif
    }
}

#if canImport(CRuneDesktopText) && !canImport(CoreText)
/// Application font bytes stay available to layouts for the lifetime of the process.
internal final class DesktopAppFonts: @unchecked Sendable {
    static let shared = DesktopAppFonts()
    private let lock = NSLock()
    private var registered: Set<[UInt8]> = []

    #if os(Linux)
    // Fontconfig ranks an opsz range before weight. At small sizes this
    // can hide an app's variable face behind a bundled static face of the
    // same family. Prefer the private name, retaining normal fallbacks for
    // missing glyphs, slants and weights outside the variable range.
    private struct VariableFace {
        let name: String
        let italic: Bool
        let weights: ClosedRange<Float>
    }
    private var variableFaces: [String: [VariableFace]] = [:]

    func variableCandidates(_ candidates: [String], weight: Float, italic: Bool) -> [String] {
        lock.withLock {
            guard !variableFaces.isEmpty else { return candidates }
            var result = [String]()
            for name in candidates {
                if let faces = variableFaces[name.lowercased()] {
                    for face in faces where face.italic == italic && face.weights.contains(weight) {
                        result.append(face.name)
                    }
                }
                result.append(name)
            }
            return result
        }
    }

    private func registerVariableFaces(_ font: Data) {
        let count = InstalledFontFace.count(font)
        guard count > 0, count <= 256,
              (0..<count).contains(where: { InstalledFontFace(font, index: $0)?.attributes.weights != nil })
        else { return }
        for face in LocalFontFaces.register(font) where face.variable {
            guard let weights = InstalledFontFace(font, index: face.faceIndex)?.attributes.weights else { continue }
            variableFaces[face.name.lowercased(), default: []].append(
                VariableFace(name: face.nativeName, italic: face.italic, weights: weights))
        }
    }
    #endif

    func register(_ fonts: [Data]) {
        guard !fonts.isEmpty else { return }
        DefaultFonts.registerIfNeeded()
        var changed = false
        for raw in fonts {
            guard let font = decodeIfWOFF2(raw), let length = UInt32(exactly: font.count) else { continue }
            let digest = Blake3.hash(Array(font))
            lock.lock()
            if !registered.contains(digest) {
                let ok = font.withUnsafeBytes {
                    rune_desktop_register_font_bytes($0.bindMemory(to: UInt8.self).baseAddress, length) != 0
                }
                if ok {
                    registered.insert(digest)
                    #if os(Linux)
                    registerVariableFaces(font)
                    #endif
                    FamilyAliasesRegistry.recordFontData(font)
                    changed = true
                }
            }
            lock.unlock()
        }
        if changed { FontFamiliesRegistry.bumpEpoch() }
    }
}
#endif

private extension URL {
    func takeIfExists() -> URL? {
        FileManager.default.fileExists(atPath: path) ? self : nil
    }
}
