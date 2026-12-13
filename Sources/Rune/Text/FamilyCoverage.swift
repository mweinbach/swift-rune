/// A short-lived view over selected, app-owned faces. It never queries
/// platform font services or requests files on the shaping thread.
internal struct FamilyCoverage {
    let faces: [LocalFontFaces.Face]

    var families: [String] { names(colorOnly: false) }
    var colorFamilies: [String] { names(colorOnly: true) }

    private func names(colorOnly: Bool) -> [String] {
        var result = [String]()
        for face in faces where (!colorOnly || face.color) && !result.contains(face.name) {
            result.append(face.name)
        }
        return result
    }

    func covers(_ scalar: Unicode.Scalar, colorOnly: Bool = false) -> Bool {
        for face in faces where !colorOnly || face.color {
            if face.source?.countMapped([scalar]) == 1 { return true }
        }
        return false
    }
}

internal struct FamilyCoverageKey: Hashable {
    let family: FontFamily
    let weight: Float
    let italic: Bool
}
