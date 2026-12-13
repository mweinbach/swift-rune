// The compact natural-order fallback from rune-text's Latin tables.
// A stride of sixteen leaves room between base letters for locale-specific
// entries. Secondary accents only affect ordering after comparing all bases.

enum LatinCollation {
    enum Language {
        case root, turkish, swedish, danoNorw, spanish, polish, czech, southSlavic
        case lithuanian, latvian, estonian, hungarian, icelandic

        init(_ tag: String?) {
            guard let tag else { self = .root; return }
            switch tag.prefix(while: { $0 != "-" && $0 != "_" }).lowercased() {
            case "tr", "az": self = .turkish
            case "sv", "fi": self = .swedish
            case "da", "nb", "nn", "no": self = .danoNorw
            case "es": self = .spanish
            case "pl": self = .polish
            case "cs", "sk": self = .czech
            case "hr", "sl", "bs", "sr": self = .southSlavic
            case "lt": self = .lithuanian
            case "lv": self = .latvian
            case "et": self = .estonian
            case "hu": self = .hungarian
            case "is": self = .icelandic
            default: self = .root
            }
        }
    }

    enum Weight {
        case single(UInt32, UInt32)
        case pair(UInt32, UInt32, UInt32)
    }

    private static let acute: UInt32 = 1
    private static let grave: UInt32 = 2
    private static let breve: UInt32 = 3
    private static let circumflex: UInt32 = 4
    private static let caron: UInt32 = 5
    private static let ring: UInt32 = 6
    private static let diaeresis: UInt32 = 7
    private static let doubleAcute: UInt32 = 8
    private static let tilde: UInt32 = 9
    private static let dotAbove: UInt32 = 10
    private static let cedilla: UInt32 = 11
    private static let ogonek: UInt32 = 12
    private static let macron: UInt32 = 13
    private static let commaBelow: UInt32 = 14
    private static let dotBelow: UInt32 = 15
    private static let hookAbove: UInt32 = 16
    private static let horn: UInt32 = 17
    private static let stroke: UInt32 = 18
    private static let dotless: UInt32 = 19
    private static let ligature: UInt32 = 20
    private static let variant: UInt32 = 21

    static func markRank(_ scalar: Unicode.Scalar) -> UInt32 {
        switch scalar {
        case "\u{0301}": return acute
        case "\u{0300}": return grave
        case "\u{0306}": return breve
        case "\u{0302}": return circumflex
        case "\u{030C}": return caron
        case "\u{030A}": return ring
        case "\u{0308}": return diaeresis
        case "\u{030B}": return doubleAcute
        case "\u{0303}": return tilde
        case "\u{0307}": return dotAbove
        case "\u{0327}": return cedilla
        case "\u{0328}": return ogonek
        case "\u{0304}": return macron
        case "\u{0326}": return commaBelow
        case "\u{0323}": return dotBelow
        case "\u{0309}": return hookAbove
        case "\u{031B}": return horn
        case "\u{0335}", "\u{0337}", "\u{0338}": return stroke
        default: return 32 + (scalar.value - 0x300)
        }
    }

    static func compose(_ base: Unicode.Scalar, mark: Unicode.Scalar) -> Unicode.Scalar? {
        if base == "I" && mark == "\u{0307}" { return "İ" }
        switch (Unicode.Scalar(UInt8(base.value) | 0x20), mark) {
        case ("a", "\u{0300}"): return "à"
        case ("a", "\u{0301}"): return "á"
        case ("a", "\u{0302}"): return "â"
        case ("a", "\u{0303}"): return "ã"
        case ("a", "\u{0308}"): return "ä"
        case ("a", "\u{030A}"): return "å"
        case ("a", "\u{0328}"): return "ą"
        case ("c", "\u{0301}"): return "ć"
        case ("c", "\u{030C}"): return "č"
        case ("c", "\u{0327}"): return "ç"
        case ("d", "\u{030C}"): return "ď"
        case ("e", "\u{0300}"): return "è"
        case ("e", "\u{0301}"): return "é"
        case ("e", "\u{0302}"): return "ê"
        case ("e", "\u{0308}"): return "ë"
        case ("e", "\u{030C}"): return "ě"
        case ("e", "\u{0328}"): return "ę"
        case ("g", "\u{0306}"): return "ğ"
        case ("g", "\u{0327}"): return "ģ"
        case ("i", "\u{0300}"): return "ì"
        case ("i", "\u{0301}"): return "í"
        case ("i", "\u{0302}"): return "î"
        case ("i", "\u{0308}"): return "ï"
        case ("k", "\u{0327}"): return "ķ"
        case ("l", "\u{0327}"): return "ļ"
        case ("n", "\u{0301}"): return "ń"
        case ("n", "\u{0303}"): return "ñ"
        case ("n", "\u{030C}"): return "ň"
        case ("n", "\u{0327}"): return "ņ"
        case ("o", "\u{0300}"): return "ò"
        case ("o", "\u{0301}"): return "ó"
        case ("o", "\u{0302}"): return "ô"
        case ("o", "\u{0303}"): return "õ"
        case ("o", "\u{0308}"): return "ö"
        case ("o", "\u{030B}"): return "ő"
        case ("r", "\u{030C}"): return "ř"
        case ("s", "\u{0301}"): return "ś"
        case ("s", "\u{030C}"): return "š"
        case ("s", "\u{0326}"): return "ș"
        case ("s", "\u{0327}"): return "ş"
        case ("t", "\u{030C}"): return "ť"
        case ("t", "\u{0326}"): return "ț"
        case ("u", "\u{0300}"): return "ù"
        case ("u", "\u{0301}"): return "ú"
        case ("u", "\u{0302}"): return "û"
        case ("u", "\u{0308}"): return "ü"
        case ("u", "\u{030A}"): return "ů"
        case ("u", "\u{030B}"): return "ű"
        case ("y", "\u{0301}"): return "ý"
        case ("y", "\u{0308}"): return "ÿ"
        case ("z", "\u{0301}"): return "ź"
        case ("z", "\u{0307}"): return "ż"
        case ("z", "\u{030C}"): return "ž"
        default: return nil
        }
    }

    static func weight(_ c: Unicode.Scalar, language: Language) -> Weight? {
        switch (language, c) {
        case (.turkish, "Ç"), (.turkish, "ç"): return .single(48 + 4, 0)
        case (.turkish, "Ğ"), (.turkish, "ğ"): return .single(112 + 4, 0)
        case (.turkish, "I"), (.turkish, "ı"): return .single(144 - 4, 0)
        case (.turkish, "İ"), (.turkish, "i"): return .single(144, 0)
        case (.turkish, "Ö"), (.turkish, "ö"): return .single(240 + 4, 0)
        case (.turkish, "Ş"), (.turkish, "ş"): return .single(304 + 4, 0)
        case (.turkish, "Ü"), (.turkish, "ü"): return .single(336 + 4, 0)
        case (.swedish, "Å"), (.swedish, "å"): return .single(416 + 16, 0)
        case (.swedish, "Ä"), (.swedish, "ä"): return .single(416 + 32, 0)
        case (.swedish, "Æ"), (.swedish, "æ"): return .single(416 + 32, ligature)
        case (.swedish, "Ö"), (.swedish, "ö"): return .single(416 + 48, 0)
        case (.swedish, "Ø"), (.swedish, "ø"): return .single(416 + 48, stroke)
        case (.swedish, "Ü"), (.swedish, "ü"): return .single(400, diaeresis)
        case (.danoNorw, "Æ"), (.danoNorw, "æ"): return .single(416 + 16, 0)
        case (.danoNorw, "Ä"), (.danoNorw, "ä"): return .single(416 + 16, diaeresis)
        case (.danoNorw, "Ø"), (.danoNorw, "ø"): return .single(416 + 32, 0)
        case (.danoNorw, "Ö"), (.danoNorw, "ö"): return .single(416 + 32, diaeresis)
        case (.danoNorw, "Å"), (.danoNorw, "å"): return .single(416 + 48, 0)
        case (.spanish, "Ñ"), (.spanish, "ñ"): return .single(224 + 4, 0)
        case (.polish, "Ą"), (.polish, "ą"): return .single(16 + 4, 0)
        case (.polish, "Ć"), (.polish, "ć"): return .single(48 + 4, 0)
        case (.polish, "Ę"), (.polish, "ę"): return .single(80 + 4, 0)
        case (.polish, "Ł"), (.polish, "ł"): return .single(192 + 4, 0)
        case (.polish, "Ń"), (.polish, "ń"): return .single(224 + 4, 0)
        case (.polish, "Ó"), (.polish, "ó"): return .single(240 + 4, 0)
        case (.polish, "Ś"), (.polish, "ś"): return .single(304 + 4, 0)
        case (.polish, "Ź"), (.polish, "ź"): return .single(416 + 4, 0)
        case (.polish, "Ż"), (.polish, "ż"): return .single(416 + 8, 0)
        case (.czech, "Č"), (.czech, "č"): return .single(48 + 4, 0)
        case (.czech, "Ř"), (.czech, "ř"): return .single(288 + 4, 0)
        case (.czech, "Š"), (.czech, "š"): return .single(304 + 4, 0)
        case (.czech, "Ž"), (.czech, "ž"): return .single(416 + 4, 0)
        case (.southSlavic, "Č"), (.southSlavic, "č"): return .single(48 + 4, 0)
        case (.southSlavic, "Ć"), (.southSlavic, "ć"): return .single(48 + 8, 0)
        case (.southSlavic, "Đ"), (.southSlavic, "đ"): return .single(64 + 4, 0)
        case (.southSlavic, "Š"), (.southSlavic, "š"): return .single(304 + 4, 0)
        case (.southSlavic, "Ž"), (.southSlavic, "ž"): return .single(416 + 4, 0)
        case (.lithuanian, "Č"), (.lithuanian, "č"): return .single(48 + 4, 0)
        case (.lithuanian, "Š"), (.lithuanian, "š"): return .single(304 + 4, 0)
        case (.lithuanian, "Ž"), (.lithuanian, "ž"): return .single(416 + 4, 0)
        case (.latvian, "Č"), (.latvian, "č"): return .single(48 + 4, 0)
        case (.latvian, "Ģ"), (.latvian, "ģ"): return .single(112 + 4, 0)
        case (.latvian, "Ķ"), (.latvian, "ķ"): return .single(176 + 4, 0)
        case (.latvian, "Ļ"), (.latvian, "ļ"): return .single(192 + 4, 0)
        case (.latvian, "Ņ"), (.latvian, "ņ"): return .single(224 + 4, 0)
        case (.latvian, "Š"), (.latvian, "š"): return .single(304 + 4, 0)
        case (.latvian, "Ž"), (.latvian, "ž"): return .single(416 + 4, 0)
        case (.estonian, "Š"), (.estonian, "š"): return .single(304 + 2, 0)
        case (.estonian, "Z"), (.estonian, "z"): return .single(304 + 4, 0)
        case (.estonian, "Ž"), (.estonian, "ž"): return .single(304 + 6, 0)
        case (.estonian, "Õ"), (.estonian, "õ"): return .single(368 + 2, 0)
        case (.estonian, "Ä"), (.estonian, "ä"): return .single(368 + 4, 0)
        case (.estonian, "Ö"), (.estonian, "ö"): return .single(368 + 6, 0)
        case (.estonian, "Ü"), (.estonian, "ü"): return .single(368 + 8, 0)
        case (.hungarian, "Ö"), (.hungarian, "ö"): return .single(240 + 4, 0)
        case (.hungarian, "Ő"), (.hungarian, "ő"): return .single(240 + 4, doubleAcute)
        case (.hungarian, "Ü"), (.hungarian, "ü"): return .single(336 + 4, 0)
        case (.hungarian, "Ű"), (.hungarian, "ű"): return .single(336 + 4, doubleAcute)
        case (.icelandic, "Ð"), (.icelandic, "ð"): return .single(64 + 4, 0)
        case (.icelandic, "Þ"), (.icelandic, "þ"): return .single(416 + 16, 0)
        case (.icelandic, "Æ"), (.icelandic, "æ"): return .single(416 + 32, 0)
        case (.icelandic, "Ö"), (.icelandic, "ö"): return .single(416 + 48, 0)
        case (.icelandic, "Ø"), (.icelandic, "ø"): return .single(416 + 48, stroke)
        default: break
        }
        switch c.value {
        case 65...90, 97...122: return .single(((c.value | 0x20) - 96) * 16, 0)
        default: break
        }
        switch c {

        // Latin-1 Supplement (U+00C0..=U+00FF)
        case "À", "à": return .single(16, grave)
        case "Á", "á": return .single(16, acute)
        case "Â", "â": return .single(16, circumflex)
        case "Ã", "ã": return .single(16, tilde)
        case "Ä", "ä": return .single(16, diaeresis)
        case "Å", "å": return .single(16, ring)
        case "Æ", "æ": return .pair(16, 80, ligature)
        case "Ç", "ç": return .single(48, cedilla)
        case "È", "è": return .single(80, grave)
        case "É", "é": return .single(80, acute)
        case "Ê", "ê": return .single(80, circumflex)
        case "Ë", "ë": return .single(80, diaeresis)
        case "Ì", "ì": return .single(144, grave)
        case "Í", "í": return .single(144, acute)
        case "Î", "î": return .single(144, circumflex)
        case "Ï", "ï": return .single(144, diaeresis)
        case "Ð", "ð": return .single(64, stroke)
        case "Ñ", "ñ": return .single(224, tilde)
        case "Ò", "ò": return .single(240, grave)
        case "Ó", "ó": return .single(240, acute)
        case "Ô", "ô": return .single(240, circumflex)
        case "Õ", "õ": return .single(240, tilde)
        case "Ö", "ö": return .single(240, diaeresis)
        case "Ø", "ø": return .single(240, stroke)
        case "Ù", "ù": return .single(336, grave)
        case "Ú", "ú": return .single(336, acute)
        case "Û", "û": return .single(336, circumflex)
        case "Ü", "ü": return .single(336, diaeresis)
        case "Ý", "ý": return .single(400, acute)
        case "Þ", "þ": return .pair(320, 128, ligature)
        case "ß", "ẞ": return .pair(304, 304, ligature)
        case "ÿ", "Ÿ": return .single(400, diaeresis)

        // Latin Extended-A (U+0100..=U+017F)
        case "Ā", "ā": return .single(16, macron)
        case "Ă", "ă": return .single(16, breve)
        case "Ą", "ą": return .single(16, ogonek)
        case "Ć", "ć": return .single(48, acute)
        case "Ĉ", "ĉ": return .single(48, circumflex)
        case "Ċ", "ċ": return .single(48, dotAbove)
        case "Č", "č": return .single(48, caron)
        case "Ď", "ď": return .single(64, caron)
        case "Đ", "đ": return .single(64, stroke)
        case "Ē", "ē": return .single(80, macron)
        case "Ĕ", "ĕ": return .single(80, breve)
        case "Ė", "ė": return .single(80, dotAbove)
        case "Ę", "ę": return .single(80, ogonek)
        case "Ě", "ě": return .single(80, caron)
        case "Ĝ", "ĝ": return .single(112, circumflex)
        case "Ğ", "ğ": return .single(112, breve)
        case "Ġ", "ġ": return .single(112, dotAbove)
        case "Ģ", "ģ": return .single(112, cedilla)
        case "Ĥ", "ĥ": return .single(128, circumflex)
        case "Ħ", "ħ": return .single(128, stroke)
        case "Ĩ", "ĩ": return .single(144, tilde)
        case "Ī", "ī": return .single(144, macron)
        case "Ĭ", "ĭ": return .single(144, breve)
        case "Į", "į": return .single(144, ogonek)
        case "İ": return .single(144, dotAbove)
        case "ı": return .single(144, dotless)
        case "Ĳ", "ĳ": return .pair(144, 160, ligature)
        case "Ĵ", "ĵ": return .single(160, circumflex)
        case "Ķ", "ķ": return .single(176, cedilla)
        case "ĸ": return .single(176, variant)
        case "Ĺ", "ĺ": return .single(192, acute)
        case "Ļ", "ļ": return .single(192, cedilla)
        case "Ľ", "ľ": return .single(192, caron)
        case "Ŀ", "ŀ": return .single(192, dotAbove)
        case "Ł", "ł": return .single(192, stroke)
        case "Ń", "ń": return .single(224, acute)
        case "Ņ", "ņ": return .single(224, cedilla)
        case "Ň", "ň": return .single(224, caron)
        case "ŉ": return .single(224, variant)
        case "Ŋ", "ŋ": return .single(224, variant + 1)
        case "Ō", "ō": return .single(240, macron)
        case "Ŏ", "ŏ": return .single(240, breve)
        case "Ő", "ő": return .single(240, doubleAcute)
        case "Œ", "œ": return .pair(240, 80, ligature)
        case "Ŕ", "ŕ": return .single(288, acute)
        case "Ŗ", "ŗ": return .single(288, cedilla)
        case "Ř", "ř": return .single(288, caron)
        case "Ś", "ś": return .single(304, acute)
        case "Ŝ", "ŝ": return .single(304, circumflex)
        case "Ş", "ş": return .single(304, cedilla)
        case "Š", "š": return .single(304, caron)
        case "Ţ", "ţ": return .single(320, cedilla)
        case "Ť", "ť": return .single(320, caron)
        case "Ŧ", "ŧ": return .single(320, stroke)
        case "Ũ", "ũ": return .single(336, tilde)
        case "Ū", "ū": return .single(336, macron)
        case "Ŭ", "ŭ": return .single(336, breve)
        case "Ů", "ů": return .single(336, ring)
        case "Ű", "ű": return .single(336, doubleAcute)
        case "Ų", "ų": return .single(336, ogonek)
        case "Ŵ", "ŵ": return .single(368, circumflex)
        case "Ŷ", "ŷ": return .single(400, circumflex)
        case "Ź", "ź": return .single(416, acute)
        case "Ż", "ż": return .single(416, dotAbove)
        case "Ž", "ž": return .single(416, caron)
        case "ſ": return .single(304, variant)

        // Common Latin Extended-B (Romanian, Vietnamese horns, Pinyin carons)
        case "Ơ", "ơ": return .single(240, horn)
        case "Ư", "ư": return .single(336, horn)
        case "Ǎ", "ǎ": return .single(16, caron)
        case "Ǐ", "ǐ": return .single(144, caron)
        case "Ǒ", "ǒ": return .single(240, caron)
        case "Ǔ", "ǔ": return .single(336, caron)
        case "Ș", "ș": return .single(304, commaBelow)
        case "Ț", "ț": return .single(320, commaBelow)

        // Latin Extended Additional. Vietnamese precomposed vowels (upper/lower adjacent pairs)
        case "\u{1EA0}"..."\u{1EB7}": return .single(16, 200 + ((c.value - 0x1EA0) / 2))
        case "\u{1EB8}"..."\u{1EC7}": return .single(80, 200 + ((c.value - 0x1EB8) / 2))
        case "\u{1EC8}"..."\u{1ECB}": return .single(144, 200 + ((c.value - 0x1EC8) / 2))
        case "\u{1ECC}"..."\u{1EE3}": return .single(240, 200 + ((c.value - 0x1ECC) / 2))
        case "\u{1EE4}"..."\u{1EF1}": return .single(336, 200 + ((c.value - 0x1EE4) / 2))
        case "\u{1EF2}"..."\u{1EF9}": return .single(400, 200 + ((c.value - 0x1EF2) / 2))
        default: return nil
        }
    }
}
