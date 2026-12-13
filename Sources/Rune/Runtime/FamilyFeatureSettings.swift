// Window-level feature selection from runtime/font_families.rs.
extension Runtime {
    public func setFamilyFeatures(_ family: String, _ css: String) {
        setFamilyFeatureList(family, SpanStyle.parseCSSFeatures(css))
    }

    public func setFamilyFeatureList(_ family: String, _ features: [FontFeature]) {
        let changed: Bool
        if textSystem.isIsolated {
            changed = textSystem.setFamilyFeatureList(family, features)
        } else {
            chooseFamilyFeatureList(family, features)
            changed = textSystem.followFamilyFeatures()
        }
        if changed { invalidateFontFamilyLayout(at: currentTime) }
    }

    public func clearFamilyFeatures(_ family: String) {
        setFamilyFeatureList(family, [])
    }

    public func familyFeatures(_ family: String) -> [FontFeature] {
        textSystem.familyFeatures(family)
    }

    func configureFamilyFeatures(_ features: FamilyFeatureMap) {
        guard !features.isEmpty else { return }
        let changed: Bool
        if textSystem.isIsolated {
            changed = textSystem.replaceFamilyFeatures(features, publish: false)
        } else {
            chooseAllFamilyFeatures(features)
            changed = textSystem.followFamilyFeatures()
        }
        if changed { invalidateFontFamilyLayout(at: currentTime) }
    }
}

extension Tx {
    struct FamilyFeatureUpdate {
        let key: String
        let features: [FontFeature]
    }

    static let familyFeatureKey = "font.familyFeatureUpdates"

    var familyFeatureUpdates: [FamilyFeatureUpdate] {
        get { runtimeActions[Tx.familyFeatureKey] as? [FamilyFeatureUpdate] ?? [] }
        set { runtimeActions[Tx.familyFeatureKey] = newValue }
    }

    public mutating func setFamilyFeatures(_ family: String, _ css: String) {
        setFamilyFeatureList(family, SpanStyle.parseCSSFeatures(css))
    }

    public mutating func setFamilyFeatureList(_ family: String, _ features: [FontFeature]) {
        guard let key = normalizeFamilyFeatureKey(family) else { return }
        familyFeatureUpdates.append(.init(key: key, features: normalizeFeatureList(features)))
    }

    public mutating func clearFamilyFeatures(_ family: String) {
        setFamilyFeatureList(family, [])
    }
}

extension App {
    public func familyFeatures(_ family: String, _ css: String) -> Self {
        familyFeatureList(family, SpanStyle.parseCSSFeatures(css))
    }

    public func familyFeatureList(_ family: String, _ features: [FontFeature]) -> Self {
        var copy = self
        copy.familyFeatureDefaults.setFeatureList(family, features)
        return copy
    }
}

extension AppSpec {
    public func familyFeatures(_ family: String, _ css: String) -> Self {
        familyFeatureList(family, SpanStyle.parseCSSFeatures(css))
    }

    public func familyFeatureList(_ family: String, _ features: [FontFeature]) -> Self {
        var copy = self
        copy.familyFeatureDefaults.setFeatureList(family, features)
        return copy
    }
}

extension AppWindowSpec {
    public func familyFeatures(_ family: String, _ css: String) -> Self {
        mapApp { $0.familyFeatures(family, css) }
    }

    public func familyFeatureList(_ family: String, _ features: [FontFeature]) -> Self {
        mapApp { $0.familyFeatureList(family, features) }
    }
}
