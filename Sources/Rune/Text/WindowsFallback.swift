// Windows direct-file fallback before DirectWrite traversal.
// rune-text/src/fonts/system_fonts/windows_fast_path{,/state}.rs
import Foundation

internal enum WindowsFontSlot: Hashable, Sendable {
    case yahei, segoe
    var name: String { self == .yahei ? "Microsoft YaHei" : "Segoe UI" }

    static var systemDirectory: String? {
        #if os(Windows)
        let root = ProcessInfo.processInfo.environment["WINDIR"] ?? "C:\\Windows"
        return URL(fileURLWithPath: root).appendingPathComponent("Fonts").path
        #else
        return nil
        #endif
    }

    static func simplifiedChinese(_ locale: String?) -> Bool {
        guard let parts = locale?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }),
              parts.first == "zh" else { return false }
        return !parts.dropFirst().contains { ["hant", "tw", "hk", "mo"].contains($0) }
    }

    fileprivate var files: [[String]] {
        switch self {
        case .yahei:
            [["msyh.ttc", "msyh.ttf"], ["msyhbd.ttc", "msyhbd.ttf"], ["msyhl.ttc", "msyhl.ttf"]]
        case .segoe:
            [["segoeui.ttf"], ["segoeuib.ttf"], ["seguisb.ttf"], ["segoeuil.ttf"], ["segoeuisl.ttf"],
             ["segoeuii.ttf"], ["segoeuiz.ttf"], ["seguisbi.ttf"], ["seguili.ttf"], ["seguisli.ttf"]]
        }
    }
}

/// DirectWrite's closest weight differs by family. A pending face is held
/// separately from a completed one, including fallbacks to a regular file.
internal struct WindowsFontVariants: OptionSet, Hashable, Sendable {
    let rawValue: UInt16
    static let regular = Self(rawValue: 1)
    static let bold = Self(rawValue: 2)
    static let yaheiLight = Self(rawValue: 4)

    static func yahei(_ weight: Float) -> Self {
        guard weight.isFinite else { return .regular }
        if weight <= 345 { return .yaheiLight }
        return weight >= 550 ? .bold : .regular
    }

    static func segoe(_ weight: Float, italic: Bool) -> Self {
        let value = weight.isFinite ? weight : 400
        let bit: Int
        if value <= 325 { bit = 3 }
        else if value <= 375 { bit = 4 }
        else if value < 500 { bit = 0 }
        else if value < 650 { bit = 2 }
        else { bit = 1 }
        return Self(rawValue: 1 << (bit + (italic ? 5 : 0)))
    }
}

internal struct WindowsFontLoad: Hashable, Sendable {
    var slot: WindowsFontSlot
    var variants: WindowsFontVariants
    var symbols: Bool
    var directory: String

    /// nil indicates a cache miss, [] a completed probe with no suitable
    /// file. Fall back to regular only after all requested variants were tried.
    func resolve(cachedOnly: Bool, cache: SystemFontFiles = .shared) -> [SystemFontAnswer]? {
        guard !variants.isEmpty else { return [] }
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        var selected = [SystemFontAnswer]()
        func load(_ candidates: [String]) -> Bool? {
            for filename in candidates {
                let path = base.appendingPathComponent(filename).path
                let bytes: Data?
                if cachedOnly {
                    guard let answer = cache.cached(path) else { return nil }
                    bytes = answer.value
                } else {
                    bytes = cache.load(path)
                }
                guard let bytes, InstalledFontFace.count(bytes) > 0 else { continue }
                var index: Int?
                for i in 0..<InstalledFontFace.count(bytes) {
                    guard let face = InstalledFontFace(bytes, index: i) else { continue }
                    if index == nil { index = i }
                    if face.matches(slot.name) { index = i; break }
                }
                guard let index else { continue }
                let file = FontFileReference(path: path, face: index)
                if !selected.contains(where: { $0.file == file }) {
                    selected.append(SystemFontAnswer(name: slot.name, file: file, data: bytes))
                }
                return true
            }
            return false
        }
        let table = slot.files
        var needsRegular = false
        for (bit, candidates) in table.enumerated() where variants.rawValue & (1 << bit) != 0 {
            guard let found = load(candidates) else { return nil }
            if !found && bit != 0 { needsRegular = true }
        }
        if needsRegular && !variants.contains(.regular), load(table[0]) == nil { return nil }
        return selected
    }
}

internal struct WindowsFontLoadState {
    enum Request: Equatable {
        case load(WindowsFontVariants, symbols: Bool)
        case holdBack
        case settled
    }
    struct Settlement: Equatable {
        var newlyLoaded: Bool
        var relayoutHeldBack: Bool
    }

    private(set) var loaded = WindowsFontVariants()
    private(set) var pending = WindowsFontVariants()
    private(set) var symbolsPending = false
    private(set) var registered = false
    private var heldBack = false
    private var symbolsLoaded = false

    mutating func request(_ variants: WindowsFontVariants, symbols: Bool = false) -> Request {
        if symbolsPending && symbols && !symbolsLoaded {
            heldBack = true
            return .holdBack
        }
        let needed = variants.subtracting(loaded.union(pending))
        if !needed.isEmpty && !symbolsLoaded {
            return .load(needed, symbols: symbols && !symbolsPending)
        }
        if !pending.isEmpty && (!registered || !loaded.isSuperset(of: variants)) {
            heldBack = true
            return .holdBack
        }
        return .settled
    }

    mutating func enqueue(_ variants: WindowsFontVariants, symbols: Bool) {
        pending.formUnion(variants)
        symbolsPending = symbolsPending || symbols
    }

    mutating func cancel(_ variants: WindowsFontVariants, symbols: Bool) {
        pending.subtract(variants)
        if symbols { symbolsPending = false }
        if pending.isEmpty { heldBack = false }
    }

    mutating func complete(
        _ variants: WindowsFontVariants, registered: Bool, checkedSymbols: Bool = false, loadedSymbols: Bool = false
    ) -> Settlement {
        let added = !loaded.isSuperset(of: variants)
        self.registered = self.registered || registered
        loaded.formUnion(variants)
        pending.subtract(variants)
        if checkedSymbols { symbolsPending = false }
        if loadedSymbols { symbolsLoaded = true }
        let relayout = pending.isEmpty && heldBack
        if pending.isEmpty { heldBack = false; symbolsPending = false }
        return Settlement(newlyLoaded: added, relayoutHeldBack: relayout)
    }
}

/// DirectWrite may find a remote font for a regional locale even though a
/// compatible local face is installed. Retry with the script's base language
/// and the invariant locale before consulting the built-in family list.
enum WindowsScriptFallback {
    static func script(for scalar: Unicode.Scalar) -> ScriptTag? {
        switch scalar.value {
        case 0x0590...0x05FF, 0xFB1D...0xFB4F: "Hebr"
        case 0x0600...0x06FF, 0x0750...0x077F, 0x0870...0x08FF,
             0xFB50...0xFDFF, 0xFE70...0xFEFF: "Arab"
        case 0x0900...0x097F, 0xA8E0...0xA8FF: "Deva"
        case 0x0980...0x09FF: "Beng"
        case 0x0E00...0x0E7F: "Thai"
        default: nil
        }
    }

    static func retryLocales(for scalars: [Unicode.Scalar], locale: String?) -> [String] {
        let scripts = Set(scalars.compactMap(script(for:)))
        let bases: [(ScriptTag, String)] = [
            ("Hebr", "he"), ("Arab", "ar"), ("Deva", "hi"), ("Beng", "bn"), ("Thai", "th")
        ]
        let current = locale?.lowercased()
        var retry = bases.compactMap { scripts.contains($0.0) && current != $0.1 ? $0.1 : nil }
        if current != "" { retry.append("") }
        return retry
    }

    private static func defaults(for scalar: Unicode.Scalar) -> [String] {
        switch script(for: scalar) {
        case "Arab", "Hebr": ["Segoe UI", "Arial"]
        case "Deva", "Beng": ["Nirmala UI", "Nirmala Text"]
        case "Thai": ["Leelawadee UI", "Tahoma"]
        default: []
        }
    }

    static func localFace(
        for scalar: Unicode.Scalar, locale: String,
        map: (String) -> (family: String, scale: Float)?, available: (String) -> Bool
    ) -> (family: String, scale: Float)? {
        if let selected = map(locale), available(selected.family) { return selected }
        for tag in retryLocales(for: [scalar], locale: locale) {
            if let selected = map(tag), available(selected.family) { return selected }
        }
        for family in defaults(for: scalar) where available(family) {
            return (family, 1)
        }
        return nil
    }
}
