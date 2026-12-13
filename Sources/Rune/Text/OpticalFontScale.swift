// Optical fallback scale reported by DirectWrite's MapCharacters.
import Foundation

enum OpticalFontScale {
    static func sanitize(_ scale: Float) -> Float? {
        guard scale.isFinite, scale > 0, abs(scale - 1) > 0.001 else { return nil }
        return min(2.5, max(0.5, scale))
    }

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var scales: [String: Float] = [:]
    }

    private static let registry = Registry()

    @discardableResult
    static func record(_ family: String, scale: Float) -> Bool {
        guard let scale = sanitize(scale), let name = normalizeFamilyFeatureKey(family) else { return false }
        let changed = registry.lock.withLock {
            if let old = registry.scales[name], abs(old - scale) <= 0.0001 { return false }
            registry.scales[name] = scale
            return true
        }
        if changed { _ = FontFamiliesRegistry.bumpEpoch() }
        return changed
    }

    static var snapshot: [String: Float] { registry.lock.withLock { registry.scales } }
}

/// Settings are resolved after the native shaper picks a face. Explicit
/// features always win over defaults for that face. Explicit families, even
/// inside a span, use the size requested by the author.
struct ResolvedFamilySettings: Hashable, Sendable {
    private(set) var features: [String: String] = [:]
    private(set) var scales: [String: Float] = [:]
    private(set) var trackingDisabled: Set<String> = []

    init?(selection: LocalFontSelection?, stack: String, base: String, scales: [String: Float]) {
        let defaults = selection?.familyFeatureDefaults ?? [:]
        guard !defaults.isEmpty || !scales.isEmpty else { return nil }

        func aliases(for key: String) -> [String] {
            guard let selection else { return [key] }
            let resolved = selection.aliases.resolveName(key).lowercased()
            var names = [key]
            if resolved != key { names.append(resolved) }
            for face in selection.faces[resolved] ?? [] { names.append(face.nativeName.lowercased()) }
            return names
        }

        if !scales.isEmpty {
            let explicit = Set(FontFamily.candidates(in: stack)
                .compactMap(normalizeFamilyFeatureKey).flatMap(aliases))
            for (family, value) in scales {
                let names = aliases(for: family)
                if names.contains(where: explicit.contains) { continue }
                for name in names { self.scales[name] = value }
            }
        }
        if !defaults.isEmpty {
            let overrides = SpanStyle.parseCSSFeatures(base)
            for (family, features) in defaults.sorted(by: { $0.key < $1.key }) {
                let merged = normalizeFeatureList(features + overrides)
                let settings = merged.map { "\($0.tag)=\($0.value)" }.joined(separator: ",")
                let disabled = features.contains { $0.tag == "trak" && $0.value == 0 }
                for name in aliases(for: family) {
                    self.features[name] = settings
                    if disabled { trackingDisabled.insert(name) }
                    else { trackingDisabled.remove(name) }
                }
            }
        }
        if features.isEmpty && self.scales.isEmpty { return nil }
    }

    func settings(for name: String) -> (String?, Float) {
        guard let key = normalizeFamilyFeatureKey(name) else { return (nil, 1) }
        return (features[key], scales[key] ?? 1)
    }

    #if os(WASI)
    func browserSettings(base: String) -> String {
        var map = features
        map[""] = base
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(map) else { return base }
        return "\u{1f}" + String(decoding: data, as: UTF8.self)
    }
    #endif
}

#if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
import CRuneDesktopText

/// The borrowed feature pointer is read synchronously, before the next
/// resolved run invokes the callback. No native pointer survives this scope.
private final class NativeFamilyLookup {
    let settings: ResolvedFamilySettings
    var buffer: UnsafeMutablePointer<CChar>?
    var capacity = 0

    init(_ settings: ResolvedFamilySettings) { self.settings = settings }
    deinit { buffer?.deallocate() }

    func lookup(_ family: String, _ scale: UnsafeMutablePointer<Float>?) -> UnsafePointer<CChar>? {
        let (features, size) = settings.settings(for: family)
        scale?.pointee = size
        guard let features else { return nil }
        return features.withCString { bytes in
            let count = features.utf8.count + 1
            if count > capacity {
                buffer?.deallocate()
                capacity = count
                buffer = .allocate(capacity: count)
            }
            guard let buffer else { return nil }
            buffer.update(from: bytes, count: count)
            return UnsafePointer(buffer)
        }
    }
}

extension ResolvedFamilySettings {
    func apply(to line: OpaquePointer) {
        let lookup = NativeFamilyLookup(self)
        withExtendedLifetime(lookup) {
            rune_desktop_line_apply_families(line, { context, family, scale in
                guard let context, let family else { return nil }
                return Unmanaged<NativeFamilyLookup>.fromOpaque(context).takeUnretainedValue()
                    .lookup(String(cString: family), scale)
            }, Unmanaged.passUnretained(lookup).toOpaque())
        }
    }
}
#endif
