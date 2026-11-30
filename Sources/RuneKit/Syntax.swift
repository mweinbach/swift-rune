import Foundation
import Rune
import RuneHighlights

/// A kind of token in code, each with its own color in a `SyntaxTheme` (`rune_kit::syntax::Syntax`).
public enum Syntax: Int, CaseIterable, Sendable, Hashable {
    case keyword = 0
    case string = 1
    case number = 2
    case comment = 3
    case type = 4
    case function = 5
    case property = 6
    case punctuation = 7
    case inserted = 8
    case deleted = 9
    case parameter = 10
    case heading = 11
    case link = 12
    case `operator` = 13
    case regex = 14
    case attribute = 15
    case variable = 16

    public static let count = Syntax.allCases.count

    /// Whether the built-in `RuneHighlights` lexer recognizes `language` (excluding `plain`/`text`).
    public static func known(_ language: String) -> Bool {
        guard let lang = Language.fromName(language) else { return false }
        return lang != .plain
    }

    /// Maps a `RuneHighlights.HighlightToken` (or its parent capture name) to a `Syntax` kind.
    public static func kind(for token: HighlightToken) -> Syntax? {
        tokenTable[token.index]
    }

    /// Uncached built-in syntax highlighting via `RuneHighlights`, capped at 128 KiB and 32,768 spans.
    public static func builtin(language: String?, code: String) -> [SyntaxHighlight] {
        guard let language, let lang = Language.fromName(language), lang != .plain else {
            return []
        }
        let limitedCode = limitedSource(code)
        guard !limitedCode.isEmpty else { return [] }
        return lexerState.highlights(language: lang, code: limitedCode)
    }

    /// Built-in highlights for an already-bounded `code` slice (`syntax::builtin_rc`).
    fileprivate static func builtinBounded(language: String?, code: String) -> [SyntaxHighlight] {
        guard let language, let lang = Language.fromName(language), lang != .plain else {
            return []
        }
        guard !code.isEmpty else { return [] }
        return lexerState.highlights(language: lang, code: code)
    }

    /// Cached built-in syntax highlighting.
    public static func highlight(language: String?, code: String) -> [SyntaxHighlight] {
        SyntaxHighlighter.builtin.highlight(language: language, code: code)
    }

    /// Returns the `RuneHighlights` language name for a file path (`syntax/paths.rs`).
    public static func langForPath(_ path: String) -> String? {
        let name: String
        if let sep = path.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(path[path.index(after: sep)...])
        } else {
            name = path
        }
        if name.isEmpty { return nil }

        var found = pathTable[name]
        if found == nil, let firstDot = name.firstIndex(of: ".") {
            let rest = String(name[name.index(after: firstDot)...])
            if rest.contains(".") {
                found = pathTable[rest]
            }
        }
        if found == nil, let lastDot = name.lastIndex(of: ".") {
            let ext = String(name[name.index(after: lastDot)...])
            found = pathTable[ext]
        }
        guard let resolved = found, !resolved.isEmpty else { return nil }
        return resolved
    }

    // MARK: - Internals

    internal static let maxSourceBytes = 128 * 1024
    internal static let maxTokens = 32 * 1024
    internal static let maxStreams = 4
    internal static let maxLast = 4
    internal static let streamCacheBytes = 4 << 20

    internal static func limitedSource(_ code: String) -> String {
        let utf8 = code.utf8
        guard utf8.count > maxSourceBytes else { return code }
        let prefixEnd = utf8.index(utf8.startIndex, offsetBy: maxSourceBytes)
        if let nl = utf8[..<prefixEnd].lastIndex(of: 0x0A) {
            return String(decoding: utf8[..<nl], as: UTF8.self)
        }
        return ""
    }

    private final class RestHookFlag: @unchecked Sendable {
        var registered = false
    }

    internal static func ensureRestHookRegistered() {
        let flag = runeExecutionLocal(forKey: "rune.kit.syntaxRestRegistered", create: RestHookFlag.init)
        if !flag.registered {
            flag.registered = true
            RuntimeRestHooks.register {
                Syntax.restSyntaxCache()
            }
        }
    }

    internal static func restSyntaxCache() {
        SyntaxHighlighter.restCache()
        lexerState.rest()
    }

    private final class MappedTokensBox: @unchecked Sendable {
        var count: Int = 0
    }

    private static var mappedTokensBox: MappedTokensBox {
        runeExecutionLocal(forKey: "rune.kit.syntaxMappedTokens", create: MappedTokensBox.init)
    }

    internal static func resetLexersAndCount() {
        lexerState.resetAll()
        mappedTokensBox.count = 0
    }

    internal static func takeMappedTokens() -> Int {
        let box = mappedTokensBox
        let value = box.count
        box.count = 0
        return value
    }

    internal static func pushHighlights<S: Sequence>(
        _ out: inout [SyntaxHighlight],
        capped: inout Bool,
        runs: S
    ) where S.Element == HighlightSpan {
        if capped { return }
        var mapped = 0
        for span in runs {
            mapped += 1
            guard let k = kind(for: span.token) else { continue }
            let r = span.utf8Range
            if let last = out.last,
               last.range.upperBound == r.lowerBound,
               case .kind(let prev) = last.paint,
               prev == k {
                out[out.count - 1].range = last.range.lowerBound..<r.upperBound
                continue
            }
            if out.count == maxTokens {
                capped = true
                break
            }
            out.append(SyntaxHighlight(range: r, paint: .kind(k)))
        }
        if mapped > 0 {
            mappedTokensBox.count += mapped
        }
    }

    /// One active streaming lexer paired with its already-mapped settled highlights (`CachedStream`).
    internal struct CachedStream: @unchecked Sendable {
        var stream: HighlightStream
        var highlights: [SyntaxHighlight] = []
        var settled: Int = 0
        var capped: Bool = false
        var mergedTailEnd: Int? = nil
        var commit: UInt64

        init(language: Language) {
            self.stream = HighlightStream(language: language)
            self.commit = commitGeneration()
        }

        mutating func update(_ code: String) {
            commit = commitGeneration()
            if capped && stream.continues(code) {
                return
            }
            let hadTail = highlights.count > settled || mergedTailEnd != nil
            let step = stream.highlightRuns(code)
            if !step.reset && !hadTail && step.newlySettled.isEmpty && step.tail.isEmpty {
                return
            }
            if step.reset {
                highlights.removeAll(keepingCapacity: true)
                settled = 0
                capped = false
                mergedTailEnd = nil
            } else {
                if highlights.count > settled {
                    highlights.removeSubrange(settled...)
                }
                if let end = mergedTailEnd {
                    mergedTailEnd = nil
                    if !highlights.isEmpty {
                        highlights[highlights.count - 1].range = highlights[highlights.count - 1].range.lowerBound..<end
                    }
                }
            }
            Syntax.pushHighlights(&highlights, capped: &capped, runs: step.newlySettled)
            settled = highlights.count
            if !capped && !step.tail.isEmpty {
                let savedEnd = highlights.last?.range.upperBound
                var tailCapped = false
                Syntax.pushHighlights(&highlights, capped: &tailCapped, runs: step.tail)
                if let orig = savedEnd, settled > 0, settled - 1 < highlights.count {
                    let curEnd = highlights[settled - 1].range.upperBound
                    if curEnd != orig {
                        mergedTailEnd = orig
                    }
                }
            }
        }

        var estimatedBytes: Int {
            stream.settledBytes
                + highlights.capacity * MemoryLayout<SyntaxHighlight>.stride
                + highlights.count * MemoryLayout<HighlightSpan>.stride
                + 512 * 1024
        }
    }

    internal static var lexerState: LexerState {
        ensureRestHookRegistered()
        return runeExecutionLocal(forKey: "rune.kit.syntaxLexer", create: LexerState.init)
    }

    internal final class LexerState: @unchecked Sendable {
        private let whole = Highlighter()
        internal var streams: [CachedStream] = []
        internal var last: [(Language, String)] = []

        func resetAll() {
            streams.removeAll()
            last.removeAll()
        }

        private func streamFor(language: Language, code: String) -> Int? {
            // 1. Existing stream that continues `code` (longest settled prefix wins; ties go to MRU).
            var bestIdx: Int? = nil
            var bestSettled = -1
            for (i, s) in streams.enumerated() {
                if s.stream.language == language && s.stream.continues(code) {
                    let sb = s.stream.settledBytes
                    if sb >= bestSettled {
                        bestSettled = sb
                        bestIdx = i
                    }
                }
            }
            if let i = bestIdx {
                let back = streams.count - 1
                if i != back {
                    let item = streams.remove(at: i)
                    streams.append(item)
                }
                return back
            }

            // 2. A recent whole source that `code` strictly extends with at least one finished line.
            if code.utf8.contains(0x0A) {
                var bestLastIdx: Int? = nil
                var bestLen = -1
                for (i, entry) in last.enumerated() {
                    if entry.0 == language && code.utf8.count > entry.1.utf8.count && code.utf8.starts(with: entry.1.utf8) {
                        let plen = entry.1.utf8.count
                        if plen >= bestLen {
                            bestLen = plen
                            bestLastIdx = i
                        }
                    }
                }
                if let i = bestLastIdx {
                    last.remove(at: i)
                    streams.append(CachedStream(language: language))
                    evictStreams()
                    return streams.count - 1
                }
            }

            // 3. One-shot source: remember it in `last` to detect growth on the next chunk.
            rememberLast(language: language, code: code)
            return nil
        }

        private func rememberLast(language: Language, code: String) {
            var bestIdx: Int? = nil
            var bestLen = -1
            for (i, entry) in last.enumerated() {
                if entry.0 == language && code.utf8.starts(with: entry.1.utf8) {
                    let plen = entry.1.utf8.count
                    if plen >= bestLen {
                        bestLen = plen
                        bestIdx = i
                    }
                }
            }
            if let i = bestIdx {
                let back = last.count - 1
                if i != back {
                    let item = last.remove(at: i)
                    last.append(item)
                }
                if code.utf8.count > last[back].1.utf8.count {
                    last[back].1 = code
                }
                return
            }
            if last.count >= Syntax.maxLast {
                last.removeFirst()
            }
            last.append((language, code))
        }

        internal var streamBytes: Int {
            streams.reduce(0) { $0 + $1.estimatedBytes }
        }

        private func evictStreams() {
            while streams.count > Syntax.maxStreams
                    || (streams.count > 1 && streamBytes > Syntax.streamCacheBytes) {
                streams.removeFirst()
            }
        }

        func highlights(language: Language, code: String) -> [SyntaxHighlight] {
            if let i = streamFor(language: language, code: code) {
                streams[i].update(code)
                let out = streams[i].highlights
                evictStreams()
                return out
            }
            let tokens = whole.highlight(code, language: language)
            var out: [SyntaxHighlight] = []
            out.reserveCapacity(min(tokens.count, Syntax.maxTokens))
            var capped = false
            Syntax.pushHighlights(&out, capped: &capped, runs: tokens)
            return out
        }

        internal func rest() {
            let now = commitGeneration()
            streams.removeAll { !(now > 0 && $0.commit == now) }
            last.removeAll(keepingCapacity: false)
        }
    }

    private static let kindMap: [String: Syntax?] = [
        "attribute": .attribute,
        "boolean": .number,
        "comment": .comment,
        "constant": .number,
        "constructor": .type,
        "diff.minus": .deleted,
        "diff.plus": .inserted,
        "embedded": nil,
        "emphasis": nil,
        "enum": .type,
        "function": .function,
        "hint": .comment,
        "keyword": .keyword,
        "keyword.operator": .operator,
        "label": .number,
        "link_text": .link,
        "link_uri": .keyword,
        "namespace": .number,
        "number": .number,
        "operator": .operator,
        "predictive": .comment,
        "preproc": .keyword,
        "primary": .link,
        "property": .property,
        "punctuation": .punctuation,
        "punctuation.special": .keyword,
        "selector": .keyword,
        "selector.class": .attribute,
        "selector.id": .function,
        "selector.pseudo": .operator,
        "string": .string,
        "string.escape": .number,
        "string.regex": .regex,
        "string.special": .number,
        "tag": .keyword,
        "tag.component.jsx": .type,
        "text": nil,
        "text.literal": .string,
        "title": .heading,
        "type": .type,
        "variable": .variable,
        "variable.parameter": .parameter,
        "variable.special": .number,
        "variant": .number,
    ]

    private static let tokenTable: [Syntax?] = {
        HighlightToken.all.map { token in
            var current: String? = token.name
            while let name = current {
                if let entry = kindMap[name] {
                    return entry
                }
                if let dot = name.lastIndex(of: ".") {
                    current = String(name[..<dot])
                } else {
                    current = nil
                }
            }
            return nil
        }
    }()

    private static let pathTable: [String: String] = [
        "1c": "", "Appraisals": "ruby", "BUCK": "python", "BUILD": "python", "Berksfile": "ruby",
        "Brewfile": "ruby", "CMakeLists.txt": "cmake", "CODEOWNERS": "", "COMMIT_EDITMSG": "git-commit", "Capfile": "ruby",
        "Dangerfile": "ruby", "Dockerfile": "dockerfile", "Gemfile": "ruby", "Guardfile": "ruby", "Makefile": "makefile",
        "P": "", "PACKAGE": "python", "R": "r", "Rakefile": "ruby", "Thorfile": "ruby",
        "Tiltfile": "python", "Vagrantfile": "ruby", "WORKSPACE": "python", "abap": "", "ada": "",
        "adb": "", "ado": "", "adoc": "", "ads": "", "apl": "",
        "applescript": "", "ara": "", "arb": "ruby", "as": "", "asciidoc": "",
        "asm": "asm", "astro": "astro", "awk": "", "bal": "", "bas": "",
        "bash": "zsh", "bat": "cmd", "bazel": "python", "be": "", "beancount": "",
        "bib": "", "bicep": "", "blade.php": "", "bsl": "", "builder": "ruby",
        "bxl": "python", "bzl": "python", "bzlmod": "python", "c": "c", "cairo": "",
        "cbl": "", "cc": "cpp", "cdc": "", "cfg": "", "cjs": "javascript",
        "cl": "lisp", "clar": "", "clj": "clojure", "cljc": "clojure", "cljs": "clojure",
        "cls": "tex", "cmake": "cmake", "cmd": "cmd", "cob": "", "cobol": "",
        "coffee": "", "component.html": "angular-html", "component.ts": "angular-ts", "conf": "", "config": "",
        "cpp": "cpp", "cql": "", "cr": "", "cs": "csharp", "cshtml": "",
        "css": "css", "csv": "", "cts": "typescript", "cue": "", "cxx": "cpp",
        "cyp": "", "cypher": "", "d": "", "dart": "dart", "dax": "",
        "desktop": "", "device": "", "diff": "diff", "dm": "", "do": "",
        "dockerfile": "dockerfile", "dta": "", "edge": "", "el": "emacs-lisp", "elm": "elm",
        "env": "", "erb": "", "erl": "erlang", "ex": "elixir", "exs": "elixir",
        "f": "fortran-fixed-form", "f03": "f03", "f08": "f08", "f18": "", "f77": "f77",
        "f90": "fortran-free-form", "f95": "fortran-free-form", "feature": "", "fish": "", "fnl": "",
        "for": "fortran-fixed-form", "frag": "glsl", "fs": "fsharp", "fsi": "fsharp", "fsx": "fsharp",
        "ftl": "", "fx": "hlsl", "gd": "gdscript", "gdshader": "gdshader", "gemspec": "ruby",
        "git-rebase-todo": "git-rebase", "gjs": "", "gleam": "gleam", "glsl": "glsl", "gnuplot": "",
        "go": "go", "gp": "", "gql": "graphql", "graphql": "graphql", "groovy": "groovy",
        "gs": "", "gts": "", "gvy": "groovy", "h": "objective-cpp", "hack": "",
        "haml": "", "handlebars": "", "hbs": "", "hcl": "hcl", "hh": "cpp",
        "hjson": "", "hlsl": "hlsl", "hpp": "cpp", "hrl": "erlang", "hs": "haskell",
        "htaccess": "", "htm": "html", "html": "html", "http": "", "hx": "",
        "hxml": "", "hy": "", "imba": "", "ini": "", "j2": "",
        "jade": "", "java": "java", "jbuilder": "ruby", "jinja": "", "jinja2": "",
        "jison": "", "jl": "julia", "js": "javascript", "json": "json", "json5": "json5",
        "jsonc": "jsonc", "jsonl": "jsonl", "jsonnet": "", "jssm": "", "jsx": "jsx",
        "kql": "", "kt": "kotlin", "kts": "kts", "lean": "", "less": "less",
        "lhs": "haskell", "libsonnet": "", "liquid": "", "lisp": "lisp", "lit": "",
        "ll": "", "log": "", "logo": "", "lsp": "lisp", "ltx": "tex",
        "lua": "lua", "luau": "", "m": "", "makefile": "makefile", "markdown": "markdown",
        "marko": "", "mat": "matlab", "md": "markdown", "mdc": "", "mdx": "mdx",
        "mediawiki": "", "mermaid": "", "mips": "", "mjs": "javascript", "mk": "makefile",
        "ml": "ocaml", "mli": "ocaml", "mll": "ocaml", "mly": "ocaml", "mm": "objective-cpp",
        "mmd": "", "mojo": "", "move": "", "mts": "typescript", "nar": "",
        "nb": "", "nf": "", "nim": "nim", "nimble": "nim", "nims": "nim",
        "nix": "nix", "nu": "", "odin": "", "p": "pascal", "p6": "",
        "pas": "pascal", "patch": "diff", "pcss": "", "php": "php", "phtml": "php",
        "pl": "", "pl6": "", "pls": "", "plt": "", "pm": "perl",
        "po": "", "podspec": "ruby", "polar": "", "pot": "", "potx": "",
        "pp": "", "pq": "", "pqm": "", "prisma": "", "pro": "",
        "properties": "", "proto": "protobuf", "ps1": "powershell", "psd1": "powershell", "psm1": "powershell",
        "pug": "", "purs": "", "py": "python", "pyi": "python", "pyw": "python",
        "ql": "", "qml": "", "qmldir": "", "qss": "", "r": "r",
        "rabl": "ruby", "rake": "ruby", "raku": "", "razor": "", "rb": "ruby",
        "rbw": "ruby", "reg": "", "regex": "", "rel": "", "res": "gdresource",
        "rest": "", "rkt": "", "rktl": "", "rq": "", "rs": "rust",
        "rst": "", "ru": "ruby", "s": "", "sas": "", "sass": "sass",
        "sc": "scala", "scala": "scala", "scm": "scheme", "scpt": "", "scss": "scss",
        "sdbl": "", "service": "", "sh": "zsh", "shader": "", "shadergraph": "",
        "sky": "python", "sld": "scheme", "socket": "", "sol": "solidity", "soy": "",
        "sparql": "", "spl": "", "sql": "sql", "ss": "scheme", "st": "",
        "star": "python", "sty": "tex", "styl": "", "stylus": "", "sv": "",
        "svelte": "svelte", "svh": "", "swift": "swift", "t": "perl", "talon": "",
        "tasl": "", "tcl": "", "templ": "", "tex": "tex", "tf": "tf",
        "tfvars": "tfvars", "timer": "", "toml": "toml", "tres": "gdresource", "trigger": "",
        "ts": "typescript", "tsp": "", "tsv": "", "tsx": "tsx", "ttl": "",
        "twig": "", "typ": "", "v": "", "vala": "", "vapi": "",
        "vb": "", "vbs": "", "vert": "glsl", "vh": "", "vhd": "",
        "vhdl": "", "vim": "", "vine.ts": "", "vue": "vue", "vv": "",
        "vy": "", "wasm": "wasm", "wat": "wasm", "wgsl": "wgsl", "wiki": "",
        "wit": "", "wl": "", "wy": "", "xml": "xml", "xsl": "",
        "xslt": "", "yaml": "yaml", "yml": "yml", "zig": "zig", "zs": "",
        "zsh": "zsh", "🔥": "",
    ]
}

/// What colors a highlighted UTF-8 byte range (`rune_kit::syntax::Paint`).
public enum SyntaxPaint: Sendable, Equatable, Hashable {
    case kind(Syntax)
    case color(Color)
}

/// A highlighted UTF-8 byte range of code (`rune_kit::syntax::Highlight`).
public struct SyntaxHighlight: Sendable, Equatable, Hashable {
    public var range: Range<Int>
    public var paint: SyntaxPaint

    public init(range: Range<Int>, paint: SyntaxPaint) {
        self.range = range
        self.paint = paint
    }
}

/// Cached syntax highlighter (`rune_kit::syntax::Highlighter`).
public struct SyntaxHighlighter: Sendable {
    private let fn: (@Sendable (String?, String) -> [SyntaxHighlight])?
    private var identity: KitSourceKey
    var id: String { identity.source }

    public static let builtin = SyntaxHighlighter(builtinID: "builtin")

    private init(builtinID: String) {
        self.fn = nil
        self.identity = KitSourceKey(builtinID)
    }

    /// Highlighters constructed at the same call site share their per-thread results.
    /// Supply a key for captured settings that change how a block is highlighted.
    public init(
        id: String? = nil, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ fn: @escaping @Sendable (String?, String) -> [SyntaxHighlight]
    ) {
        self.fn = fn
        self.identity = KitSourceKey(id.map { "custom:\($0)" } ?? "closure:\(file):\(line):\(column)")
    }

    public var isBuiltin: Bool { fn == nil }

    /// Separates cached output by an additional key (e.g. `"dark"` vs `"light"`).
    public func key(_ key: String) -> SyntaxHighlighter {
        var copy = self
        copy.identity = KitSourceKey("key:\(id.utf8.count):\(id)\(key)")
        return copy
    }

    public func highlight(language: String?, code: String) -> [SyntaxHighlight] {
        let limited = Syntax.limitedSource(code)
        let cache = Self.cache
        let cacheKey = CacheKey(id: identity, language: language.map(KitSourceKey.init), code: KitSourceKey(limited))
        if let hit = cache.get(cacheKey) {
            return hit
        }
        let result: [SyntaxHighlight]
        if let fn {
            result = Self.tidy(fn(language, limited), source: limited)
        } else {
            result = Syntax.builtinBounded(language: language, code: limited)
        }
        let estimatedBytes = limited.utf8.count + result.count * MemoryLayout<SyntaxHighlight>.stride + 96
        cache.insert(cacheKey, value: result, bytes: estimatedBytes)
        return result
    }

    private struct CacheKey: Hashable, Sendable {
        let id: KitSourceKey
        let language: KitSourceKey?
        let code: KitSourceKey
    }

    private static var cache: BudgetCache<CacheKey, [SyntaxHighlight]> {
        Syntax.ensureRestHookRegistered()
        return runeExecutionLocal(forKey: "rune.kit.syntaxHighlights", create: { BudgetCache(limitBytes: 4 << 20) })
    }

    internal static func restCache() {
        cache.rest()
    }

    private static func tidy(_ input: [SyntaxHighlight], source: String) -> [SyntaxHighlight] {
        let utf8 = source.utf8
        let totalBytes = utf8.count
        var valid = input.filter { item in
            guard item.range.lowerBound >= 0,
                  item.range.lowerBound < item.range.upperBound,
                  item.range.upperBound <= totalBytes else { return false }
            let startIdx = utf8.index(utf8.startIndex, offsetBy: item.range.lowerBound)
            let endIdx = utf8.index(utf8.startIndex, offsetBy: item.range.upperBound)
            return startIdx.samePosition(in: source.unicodeScalars) != nil && endIdx.samePosition(in: source.unicodeScalars) != nil
        }
        valid.sort { $0.range.lowerBound < $1.range.lowerBound }
        var out: [SyntaxHighlight] = []
        var last = 0
        for item in valid {
            if item.range.lowerBound >= last {
                out.append(item)
                last = item.range.upperBound
                if out.count >= 32 * 1024 { break }
            }
        }
        return out
    }
}

/// Color and optional weight per `Syntax` kind (`rune_kit::syntax::SyntaxTheme`).
public struct SyntaxTheme: Sendable, Equatable, Hashable {
    public var colors: [Color]
    public var weights: [Float?]

    public init(colors: [Color], weights: [Float?] = Array(repeating: nil, count: Syntax.count)) {
        self.colors = colors
        self.weights = weights
    }

    public static func fromKit(_ kit: Kit) -> SyntaxTheme {
        let c = kit.c
        let textL = c.textBase.toLanes()[0]
        let (l, chroma): (Float, Float) = kit.dark
            ? ((textL - 0.16).clamped(to: 0.62...0.84), 0.10)
            : ((textL + 0.30).clamped(to: 0.38...0.52), 0.12)
        func paint(_ hue: Float) -> Color { oklch(l, chroma, hue) }

        var colors = Array(repeating: c.textBase, count: Syntax.count)
        colors[Syntax.keyword.rawValue] = paint(305)
        colors[Syntax.string.rawValue] = paint(145)
        colors[Syntax.number.rawValue] = paint(60)
        colors[Syntax.comment.rawValue] = c.textMuted.mix(with: c.textFaint, t: 0.4)
        colors[Syntax.type.rawValue] = paint(195)
        colors[Syntax.function.rawValue] = paint(255)
        colors[Syntax.property.rawValue] = paint(15)
        colors[Syntax.punctuation.rawValue] = c.textMuted
        colors[Syntax.inserted.rawValue] = c.success.icon
        colors[Syntax.deleted.rawValue] = c.danger.icon
        colors[Syntax.heading.rawValue] = paint(335)
        colors[Syntax.link.rawValue] = paint(225)
        colors[Syntax.operator.rawValue] = c.textMuted.mix(with: c.textBase, t: 0.5)
        colors[Syntax.regex.rawValue] = paint(170)
        colors[Syntax.attribute.rawValue] = paint(40)
        colors[Syntax.variable.rawValue] = c.textBase.mix(with: c.textContrast, t: 0.25)
        return SyntaxTheme(colors: colors)
    }

    public static func neutral(dark: Bool) -> SyntaxTheme {
        fromKit(Kit.neutral(dark: dark))
    }

    public func color(for kind: Syntax) -> Color {
        colors[kind.rawValue]
    }

    public func with(_ kind: Syntax, _ color: Color) -> SyntaxTheme {
        var copy = self
        copy.colors[kind.rawValue] = color
        return copy
    }

    public func withWeight(_ kind: Syntax, _ weight: Float) -> SyntaxTheme {
        var copy = self
        copy.weights[kind.rawValue] = weight.isNaN ? nil : weight.clamped(to: 1...1000).rounded(.towardZero)
        return copy
    }

    public func weight(for kind: Syntax) -> Float? {
        weights[kind.rawValue]
    }

    public func paint(_ p: SyntaxPaint) -> Color {
        switch p {
        case .kind(let k): color(for: k)
        case .color(let c): c
        }
    }

    /// Byte-range Rune spans for highlighted code embedded at a UTF-8 offset.
    public func spans(_ highlights: [SyntaxHighlight], offset: Int) -> [RichSpan] {
        highlights.map { item in
            var span = RichSpan((item.range.lowerBound + offset)..<(item.range.upperBound + offset))
            span.color = paint(item.paint)
            if case let .kind(kind) = item.paint { span.weight = weight(for: kind) }
            return span
        }
    }

    /// Converts `highlights` over `code` into `Rune.TextSpan` slices for `El.richText(...)`.
    public func spans(
        for code: String,
        highlights: [SyntaxHighlight],
        defaultColor: Color? = nil,
        monospace: Bool = true
    ) -> [TextSpan] {
        guard !code.isEmpty else { return [] }
        let utf8 = code.utf8
        let total = utf8.count
        var result: [TextSpan] = []
        var cursor = 0

        for h in highlights {
            let start = max(cursor, min(h.range.lowerBound, total))
            let end = max(start, min(h.range.upperBound, total))
            if start > cursor {
                let plain = sliceUTF8(code, from: cursor, to: start)
                if !plain.isEmpty {
                    result.append(TextSpan(plain, color: defaultColor, monospace: monospace))
                }
            }
            if end > start {
                let text = sliceUTF8(code, from: start, to: end)
                if !text.isEmpty {
                    let w: Float? = if case .kind(let k) = h.paint { weight(for: k) } else { nil }
                    result.append(TextSpan(text, color: paint(h.paint), weight: w, monospace: monospace))
                }
            }
            cursor = end
        }

        if cursor < total {
            let tail = sliceUTF8(code, from: cursor, to: total)
            if !tail.isEmpty {
                result.append(TextSpan(tail, color: defaultColor, monospace: monospace))
            }
        }
        return result
    }

    private func sliceUTF8(_ source: String, from startByte: Int, to endByte: Int) -> String {
        let utf8 = source.utf8
        guard let s = utf8.index(utf8.startIndex, offsetBy: startByte, limitedBy: utf8.endIndex),
              let e = utf8.index(utf8.startIndex, offsetBy: endByte, limitedBy: utf8.endIndex) else {
            return ""
        }
        return String(decoding: utf8[s..<e], as: UTF8.self)
    }
}

extension Kit {
    /// Syntax-highlighted code block and optional line-numbered viewer powered by `RuneHighlights`.
    public func codeBlock<State>(
        key: String = "code-block",
        code: String,
        language: String? = nil,
        showLineNumbers: Bool = true,
        lineSelection: LineSelection? = nil,
        highlighter: SyntaxHighlighter = .builtin,
        theme: SyntaxTheme? = nil
    ) -> El<State> {
        let resolvedTheme = theme ?? SyntaxTheme.fromKit(self)
        let normalized = code.replacingOccurrences(of: "\r\n", with: "\n")
        let highlights = highlighter.highlight(language: language, code: normalized)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let lineCount = max(1, lines.count)
        let gutterWidth = Float(max(2, String(lineCount).count) * 8 + 16)

        var header: El<State> = row()
            .justifyBetween()
            .itemsCenter()
            .px(12)
            .py(6)
            .bg(c.layer02)
            .borderSides(bottom: 1.0, color: c.borderMuted)

        if let language, !language.isEmpty {
            header = header.child(
                text(language.lowercased()).font(ty.smallMedium).color(c.textMuted)
            )
        } else {
            header = header.child(
                text("code").font(ty.small).color(c.textFaint)
            )
        }
        header = header.child(
            text("\(lineCount) \(lineCount == 1 ? "line" : "lines")").font(ty.small).color(c.textFaint)
        )

        var body: El<State> = col()
            .wFull()
            .py(6)

        body.children.reserveCapacity(lines.count)
        var firstHighlight = 0
        var lineStart = 0
        for (idx, lineText) in lines.enumerated() {
            let lineNum = idx + 1
            let selected = lineSelection?.contains(lineNum) ?? false
            let lineEnd = lineStart + lineText.utf8.count
            while firstHighlight < highlights.count && highlights[firstHighlight].range.upperBound <= lineStart {
                firstHighlight += 1
            }
            var lineHighlights: [SyntaxHighlight] = []
            for highlight in highlights[firstHighlight...] {
                if highlight.range.lowerBound >= lineEnd { break }
                let start = max(lineStart, highlight.range.lowerBound)
                let end = min(lineEnd, highlight.range.upperBound)
                if start < end {
                    lineHighlights.append(SyntaxHighlight(range: (start - lineStart)..<(end - lineStart), paint: highlight.paint))
                }
            }
            let spans = resolvedTheme.spans(for: String(lineText), highlights: lineHighlights, defaultColor: c.textBase, monospace: false)
            lineStart = lineEnd + 1

            var lineRow: El<State> = row()
                .key("\(key)-line-\(lineNum)")
                .wFull()
                .px(10)
                .py(1)
                .itemsCenter()
            if selected {
                lineRow = lineRow.bg(c.bgAccent.alpha(0.16))
            }

            if showLineNumbers {
                lineRow = lineRow.child(
                    el()
                        .w(gutterWidth)
                        .pr(10)
                        .justifyEnd()
                        .child(text("\(lineNum)").font(ty.mono).size(11).color(selected ? c.textAccent : c.textFaint))
                )
            }

            if spans.isEmpty {
                lineRow = lineRow.child(text(" ").font(ty.mono).color(c.textBase))
            } else {
                lineRow = lineRow.child(
                    rich(spans)
                        .font(ty.mono)
                        .color(c.textBase)
                        .grow(1)
                        .minW(0)
                )
            }
            body.children.append(lineRow)
        }

        return col()
            .key(key)
            .wFull()
            .rounded(radius.md)
            .bg(c.layer01)
            .border(1.0, c.borderMuted)
            .clip(true)
            .child(header)
            .child(body)
    }
}
