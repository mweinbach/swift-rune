// rune-psychoscript/src/ui/view.rs and ui/values.rs

/// Stable across processes and machines. Hashing charges long strings as well
/// as array entries so a list cannot bypass the aggregate version budget.
struct VersionHasher {
    static let listLimit = 1_048_576
    private var state: UInt64 = 0x243F6A8885A308D3
    private var remaining = 4_096

    private static func mix(_ x: UInt64) -> UInt64 {
        var x = x
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        return x ^ (x >> 31)
    }
    private mutating func write(_ word: UInt64) {
        state = Self.mix((state &+ 0x9E3779B97F4A7C15) ^ Self.mix(word &+ 0x517CC1B727220A95))
    }
    private mutating func spend(_ count: Int, _ total: inout Int) throws {
        guard count <= remaining else {
            throw JsError.runtime("a memo version exceeds max per-key budget (4096)")
        }
        guard count <= total else {
            throw JsError.runtime("memo versions exceed max aggregate budget (\(Self.listLimit))")
        }
        remaining -= count
        total -= count
    }
    private mutating func append(_ ctx: HostCtx, _ v: Val, depth: Int, total: inout Int) throws {
        if let n = ctx.arrayLen(v) {
            guard depth < 8 else { throw JsError.runtime("a memo version array exceeds max nesting depth (8)") }
            try spend(max(n, depth == 0 ? 1 : 0), &total)
            write(4)
            write(UInt64(n))
            for i in 0..<n {
                try append(ctx, ctx.tryArrayGet(v, i), depth: depth + 1, total: &total)
            }
            write(0xFE)
            return
        }
        if depth == 0 { try spend(1, &total) }
        if v.isNullish { write(0) }
        else if let b = v.asBool { write(1); write(b ? 1 : 0) }
        else if let n = v.asF64 {
            write(2)
            write(n == 0 ? 0 : n.isNaN ? Double.nan.bitPattern : n.bitPattern)
        } else if let s = ctx.asStr(v) {
            try spend(s.utf8.count / 256, &total)
            write(3)
            write(UInt64(s.utf8.count))
            var word: UInt64 = 0
            var shift = 0
            for byte in s.utf8 {
                word |= UInt64(byte) << shift
                shift += 8
                if shift == 64 { write(word); word = 0; shift = 0 }
            }
            if shift != 0 { write(word) }
        } else {
            throw JsError.runtime("a memo version must be null, undefined, a boolean, a number, a string, or an array of them, got \(ctx.valueName(v))")
        }
    }
    static func hash(_ ctx: HostCtx, _ value: Val, budget: inout Int) throws -> UInt64 {
        var hash = VersionHasher()
        try hash.append(ctx, value, depth: 0, total: &budget)
        return mix(hash.state)
    }
    static func hash(_ ctx: HostCtx, _ value: Val) throws -> UInt64 {
        var total = 4_096
        return try hash(ctx, value, budget: &total)
    }
}

func scriptMix(_ words: UInt64...) -> UInt64 {
    let hash = words.reduce(UInt64(0)) { ($0 &+ $1) &* 0xF1357AEA2E62A9C5 }
    return hash << 26 | hash >> 38
}

func scriptSalt(_ salt: UInt64, _ dark: Bool, _ reduced: Bool, _ tag: UInt64?) -> UInt64 {
    let d: UInt64 = dark ? 1 : 0, r: UInt64 = reduced ? 1 : 0
    return tag.map { scriptMix(salt, d, r, 1, $0) } ?? scriptMix(salt, d, r, 0)
}

func tagged(_ name: String, _ tag: UInt64?) -> String { tag.map { name + "@\($0)" } ?? name }

func scriptNumber(_ n: Double) -> String {
    if let integer = Int64(exactly: n), abs(n) < 1e15 { return String(integer) }
    if n.isNaN { return "NaN" }
    // Rust's Display expands the shortest decimal instead of using scientific notation.
    let raw = String(n)
    guard let e = raw.firstIndex(of: "e"), let power = Int(raw[raw.index(after: e)...]) else {
        return raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
    }
    let sign = n.sign == .minus ? "-" : ""
    let digits = raw[..<e].filter { $0 != "." && $0 != "-" }
    let point = power + 1
    if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
    if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) }
    return sign + digits.prefix(point) + "." + digits.dropFirst(point)
}

extension HostCtx {
    func valueName(_ v: Val) -> String {
        if v.isNullish { return "null" }
        if isArray(v) { return "array" }
        return typeName(v)
    }
    func stringOrNumber(_ v: Val) -> String? { asStr(v) ?? v.asF64.map(scriptNumber) }
}
