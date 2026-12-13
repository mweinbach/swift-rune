/// CLDR cardinal operands. Only the low six digits and comparisons with
/// small integers affect the rules. Keep larger numbers above the cutoff
/// while preserving every modulus, including for arbitrarily long decimals.
struct CardinalOperands {
    let i: Int // integer part
    let v: Int // visible fraction digits
    let f: Int // fraction with trailing zeroes
    let t: Int // fraction without trailing zeroes

    private static let cutoff = 1_000_000

    init(_ count: UInt64) {
        let cutoff = UInt64(Self.cutoff)
        i = count < cutoff ? Int(count) : Self.cutoff + Int(count % cutoff)
        v = 0
        f = 0
        t = 0
    }

    init(_ value: FixedDecimal) {
        var whole = 0
        for byte in value.integer.utf8 {
            whole = Self.append(whole, byte)
        }
        var fraction = 0, trimmed = 0
        for byte in value.fraction.utf8 {
            fraction = Self.append(fraction, byte)
            if byte != 48 { trimmed = fraction }
        }
        i = whole
        v = value.fractionDigits
        f = fraction
        t = trimmed
    }

    private static func append(_ number: Int, _ byte: UInt8) -> Int {
        let next = number * 10 + Int(byte - 48)
        return next < cutoff ? next : cutoff + next % cutoff
    }

    func category(_ locale: LocaleInfo) -> PluralCategory {
        // In CLDR 'n in' applies only when the absolute numeric value is
        // integral. A written "1.0" satisfies that test but still has v=1.
        let n = f == 0 ? i : -1
        let million = v == 0 && i > 0 && i % Self.cutoff == 0
        let ones = i % 10
        let pair = i % 100
        switch locale.language {
        case "en", "de", "ast", "et", "fi", "fy", "gl", "ia", "io", "ji", "lij", "nl", "sc", "sv", "sw", "ur", "yi":
            return i == 1 && v == 0 ? .one : .other
        case "fr", "pt", "ca", "it", "lld", "scn", "vec", "es":
            if million { return .many }
            if locale.language == "es" { return n == 1 ? .one : .other }
            if locale.language == "fr" || (locale.language == "pt" && locale.region != "PT") {
                return i <= 1 ? .one : .other
            }
            return i == 1 && v == 0 ? .one : .other
        case "ru", "uk", "be", "pl":
            guard locale.language == "be" ? f == 0 : v == 0 else { return .other }
            if locale.language == "pl" ? i == 1 : (ones == 1 && pair != 11) { return .one }
            if (2...4).contains(ones) && !(12...14).contains(pair) { return .few }
            return .many
        case "cs", "sk":
            if v != 0 { return .many }
            if i == 1 { return .one }
            return (2...4).contains(i) ? .few : .other
        case "lt":
            if f != 0 { return .many }
            if (11...19).contains(pair) || ones == 0 { return .other }
            return ones == 1 ? .one : .few
        case "lv", "prg":
            if (f == 0 && (ones == 0 || (11...19).contains(pair))) ||
                (v == 2 && (11...19).contains(f % 100)) { return .zero }
            if (f == 0 && ones == 1 && pair != 11) || (f % 10 == 1 && (v != 2 || f % 100 != 11)) { return .one }
            return .other
        case "ro", "mo":
            if v > 0 { return .few }
            if i == 1 { return .one }
            return i == 0 || (1...19).contains(pair) ? .few : .other
        case "sl", "dsb", "hsb":
            if v != 0 && locale.language == "sl" { return .few }
            switch v == 0 ? pair : f % 100 {
            case 1: return .one
            case 2: return .two
            case 3, 4: return .few
            default: return .other
            }
        case "hr", "sr", "bs", "sh", "mk", "is":
            let tail: Int
            if locale.language == "is" {
                tail = t == 0 ? pair : t % 100
            } else {
                tail = v == 0 ? pair : f % 100
            }
            if tail % 10 == 1 && tail != 11 { return .one }
            if locale.language != "is", locale.language != "mk", (2...4).contains(tail % 10),
               !(12...14).contains(tail) { return .few }
            return .other
        case "ga":
            if n == 1 { return .one }
            if n == 2 { return .two }
            if (3...6).contains(n) { return .few }
            return (7...10).contains(n) ? .many : .other
        case "gd":
            if n == 1 || n == 11 { return .one }
            if n == 2 || n == 12 { return .two }
            return (3...10).contains(n) || (13...19).contains(n) ? .few : .other
        case "cy":
            switch n {
            case 0: return .zero
            case 1: return .one
            case 2: return .two
            case 3: return .few
            case 6: return .many
            default: return .other
            }
        case "br":
            guard f == 0 else { return .other }
            if i != 0 && i % Self.cutoff == 0 { return .many }
            if [1, 7, 9].contains(pair / 10) { return .other }
            switch ones {
            case 1: return .one
            case 2: return .two
            case 3, 4, 9: return .few
            default: return .other
            }
        case "kw":
            guard f == 0 else { return .other }
            if i == 0 { return .zero }
            if i == 1 { return .one }
            let tail = i % 100_000
            if i % 20 == 2 || i % Self.cutoff == 100_000 ||
                (i % 1000 == 0 && ((1000...20_000).contains(tail) || [40_000, 60_000, 80_000].contains(tail))) {
                return .two
            }
            if i % 20 == 3 { return .few }
            return i % 20 == 1 ? .many : .other
        case "gv":
            if v != 0 { return .many }
            if ones == 1 { return .one }
            if ones == 2 { return .two }
            return i % 20 == 0 ? .few : .other
        case "mt", "ar", "ars":
            guard f == 0 else { return .other }
            let maltese = locale.language == "mt"
            if n == 0 { return maltese ? .few : .zero }
            if n == 1 { return .one }
            if n == 2 { return .two }
            if (3...10).contains(pair) { return .few }
            return pair >= 11 && (!maltese || pair <= 19) ? .many : .other
        case "he", "iw":
            if v != 0 { return i == 0 ? .one : .other }
            if i == 2 { return .two }
            return i == 1 ? .one : .other
        case "ceb", "fil", "tl":
            return [4, 6, 9].contains(v == 0 ? ones : f % 10) ? .other : .one
        case "ff", "hy", "kab":
            return i <= 1 ? .one : .other
        case "ak", "bho", "csw", "guw", "ln", "mg", "nso", "pa", "ti", "wa":
            return n == 0 || n == 1 ? .one : .other
        case "am", "as", "bn", "doi", "fa", "gu", "hi", "kn", "pcm", "zu", "shi":
            if locale.language == "shi", (2...10).contains(n) { return .few }
            return i == 0 || n == 1 ? .one : .other
        case "lag":
            if n == 0 { return .zero }
            return i <= 1 ? .one : .other
        case "da":
            return n == 1 || (t != 0 && i <= 1) ? .one : .other
        case "si":
            return n == 0 || n == 1 || (i == 0 && f == 1) ? .one : .other
        case "tzm":
            return n == 0 || n == 1 || (11...99).contains(n) ? .one : .other
        case "iu", "naq", "sat", "se", "sma", "smi", "smj", "smn", "sms":
            if n == 2 { return .two }
            return n == 1 ? .one : .other
        case "blo", "ksh":
            if n == 0 { return .zero }
            return n == 1 ? .one : .other
        case "af", "an", "asa", "az", "bal", "bem", "bez", "bg", "brx", "ce", "cgg", "chr", "ckb", "dv", "ee",
             "el", "eo", "eu", "fo", "fur", "gsw", "ha", "haw", "hu", "jgo", "jmc", "ka", "kaj", "kcg", "kk",
             "kkj", "kl", "ks", "ksb", "ku", "ky", "lb", "lg", "mas", "mgo", "ml", "mn", "mr", "nah", "nb",
             "nd", "ne", "nn", "nnh", "no", "nr", "ny", "nyn", "om", "or", "os", "pap", "ps", "rm", "rof",
             "rwk", "saq", "sd", "sdh", "seh", "sn", "so", "sq", "ss", "ssy", "st", "syr", "ta", "te", "teo",
             "tig", "tk", "tn", "tr", "ts", "ug", "uz", "ve", "vo", "vun", "wae", "xh", "xog":
            return n == 1 ? .one : .other
        default:
            return .other
        }
    }
}
