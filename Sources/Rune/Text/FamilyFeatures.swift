// Per-face OpenType defaults from rune-text/src/fonts/family_features.rs.
import Foundation

public typealias FamilyFeatureMap = [String: [FontFeature]]

/// Keys follow CSS family names. Matching outer quotes and whitespace are
/// stripped, while the ordering and case of OpenType tags stay untouched.
public func normalizeFamilyFeatureKey(_ family: String) -> String? {
    var name = family.trimmingCharacters(in: .whitespacesAndNewlines)
    if let first = name.first, first == "\"" || first == "'", name.last == first, name.utf8.count >= 2 {
        name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return name.isEmpty ? nil : name.lowercased()
}

public func normalizeFeatureList(_ features: [FontFeature]) -> [FontFeature] {
    var result: [FontFeature] = []
    for feature in features { SpanStyle.pushFeature(&result, feature) }
    return result
}

extension Dictionary where Key == String, Value == [FontFeature] {
    mutating func setFeatureList(_ family: String, _ features: [FontFeature]) {
        guard let key = normalizeFamilyFeatureKey(family) else { return }
        let normalized = normalizeFeatureList(features)
        self[key] = normalized.isEmpty ? nil : normalized
    }

    func defaults(for family: String) -> [FontFeature] {
        guard !isEmpty, let key = normalizeFamilyFeatureKey(family) else { return [] }
        return self[key] ?? []
    }
}

public func buildFamilyFeatureMap(_ entries: [(String, String)]) -> FamilyFeatureMap {
    var map = FamilyFeatureMap()
    for (name, css) in entries { map.setFeatureList(name, SpanStyle.parseCSSFeatures(css)) }
    return map
}

/// The same folded multiplication and byte-string hash used by the
/// upstream layout cache. Empty maps preserve all existing cache keys.
private struct FeatureKey {
    private(set) var value: UInt64 = 0
    mutating func push(_ word: UInt64) {
        let result = (value ^ word ^ 0x243f_6a88_85a3_08d3).multipliedFullWidth(by: 0x9e37_79b9_7f4a_7c15)
        value = result.low ^ result.high
    }
    mutating func bytes(_ text: String) { push(InteractionHash.of(text) ^ UInt64(text.utf8.count)) }
}

func familyFeaturesMapHash(_ map: FamilyFeatureMap) -> UInt64 {
    if map.isEmpty { return 0 }
    var key = FeatureKey()
    key.push(0x6661_6d66_6561_7401)
    for (family, features) in map.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
        key.bytes(family)
        key.push(0xff)
        key.push(UInt64(features.count))
        for entry in features {
            key.push(4)
            key.bytes(entry.tag)
            key.push(UInt64(entry.value))
        }
    }
    return max(1, key.value)
}

public func mixFamilyFeatures(_ key: UInt64, _ features: FamilyFeatureMap) -> UInt64 {
    mixFamilyFeaturesHash(key, familyFeaturesMapHash(features))
}

func mixFamilyFeaturesHash(_ key: UInt64, _ mapHash: UInt64) -> UInt64 {
    guard mapHash != 0 else { return key }
    var result = FeatureKey()
    result.push(key)
    result.push(mapHash)
    return result.value
}

/// A window adopts the thread's most recent choice at its next frame.
/// A text system may also have its own map until that choice changes.
enum FamilyFeaturesRegistry {
    struct Choice {
        var epoch: UInt64 = 0
        var map: FamilyFeatureMap = [:]
    }

    private static let key = "rune.text.familyFeatures"
    private static let serialKey = key + ".serial"
    static var chosen: Choice { RuneExecutionContext.locals[key] as? Choice ?? Choice() }

    static func choose(_ map: FamilyFeatureMap) {
        let old = chosen
        guard old.map != map else { return }
        // Restoring a font scope must not reissue a generation to a
        // different map. Systems surviving a nested scope may still
        // remember its generation.
        let epoch = ((RuneExecutionContext.locals[serialKey] as? UInt64) ?? old.epoch) &+ 1
        RuneExecutionContext.locals[serialKey] = epoch
        RuneExecutionContext.locals[key] = Choice(epoch: epoch, map: map)
        FontFamiliesRegistry.noteFamilyFeatures(map)
    }

    static func choose(_ family: String, _ features: [FontFeature]) {
        var map = chosen.map
        map.setFeatureList(family, features)
        choose(map)
    }

    static func restore(_ previous: Choice) {
        if previous.epoch == 0 { RuneExecutionContext.locals.removeObject(forKey: key) }
        else { RuneExecutionContext.locals[key] = previous }
    }
}

public func setFamilyFeatures(_ family: String, _ css: String) {
    chooseFamilyFeatures(family, css)
}

public func setAllFamilyFeatures(_ entries: [(String, String)]) {
    chooseAllFamilyFeatures(buildFamilyFeatureMap(entries))
}

public func clearFamilyFeatures() {
    chooseAllFamilyFeatures([:])
}

public func chooseFamilyFeatures(_ family: String, _ css: String?) {
    chooseFamilyFeatureList(family, css.map(SpanStyle.parseCSSFeatures) ?? [])
}

public func chooseFamilyFeatureList(_ family: String, _ features: [FontFeature]) {
    FamilyFeaturesRegistry.choose(family, features)
}

public func chooseAllFamilyFeatures(_ features: FamilyFeatureMap) {
    FamilyFeaturesRegistry.choose(features)
}

extension TextSystem {
    /// Installs defaults for this collection only. These defaults are
    /// applied before explicit TextStyle and span feature settings.
    @discardableResult
    public func setFamilyFeatures(_ family: String, _ css: String) -> Bool {
        setFamilyFeatureList(family, SpanStyle.parseCSSFeatures(css))
    }

    @discardableResult
    public func setFamilyFeatureList(_ family: String, _ features: [FontFeature]) -> Bool {
        var next = familyFeaturesMap
        next.setFeatureList(family, features)
        return replaceFamilyFeatures(next, publish: true)
    }

    @discardableResult
    public func clearFamilyFeatures(_ family: String) -> Bool { setFamilyFeatureList(family, []) }

    @discardableResult
    public func clearAllFamilyFeatures() -> Bool { replaceFamilyFeatures([:], publish: true) }

    @discardableResult
    public func setAllFamilyFeatures(_ entries: [(String, String)]) -> Bool {
        replaceFamilyFeatures(buildFamilyFeatureMap(entries), publish: true)
    }

    public func familyFeatures(_ family: String) -> [FontFeature] {
        familyFeaturesMap.defaults(for: family)
    }
}

extension FontConfig {
    public func familyFeatures(_ family: String, _ css: String) -> Self {
        familyFeatureList(family, SpanStyle.parseCSSFeatures(css))
    }

    public func familyFeatureList(_ family: String, _ features: [FontFeature]) -> Self {
        var copy = self
        copy.familyFeatureDefaults.setFeatureList(family, features)
        return copy
    }
}
