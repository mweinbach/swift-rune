import Foundation
import Rune
import RuneHighlights
import RunePerf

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

    /// Whether a tag uses a dedicated grammar or the automatic code scanner.
    public static func known(_ language: String) -> Bool {
        Language.fromNameOrAuto(language) != .plain
    }

    /// Set the URL for the optional browser-only dedicated lexer.
    public static func setWebHighlightsURL(_ url: String) { RuneHighlights.setWebHighlightsURL(url) }
    public static func setWebWaker(_ callback: @escaping @Sendable () -> Void) {
        RuneHighlights.setWebWaker(callback)
    }
    public static func webReadyGeneration() -> UInt64 { RuneHighlights.webReadyGeneration() }
    internal static func webModuleGeneration() -> UInt64 { RuneHighlights.webModuleGeneration() }

    /// Maps a `RuneHighlights.HighlightToken` (or its parent capture name) to a `Syntax` kind.
    public static func kind(for token: HighlightToken) -> Syntax? {
        tokenTable[token.index]
    }

    /// Uncached built-in syntax highlighting via `RuneHighlights`, capped at 128 KiB and 32,768 spans.
    public static func builtin(language: String?, code: String) -> [SyntaxHighlight] {
        guard let lang = language.map(Language.fromNameOrAuto), lang != .plain else {
            return []
        }
        let limitedCode = limitedSource(code)
        guard !limitedCode.isEmpty else { return [] }
        return lexerState.highlights(language: lang, code: limitedCode)
    }

    /// Built-in highlights for an already-bounded `code` slice (`syntax::builtin_rc`).
    fileprivate static func builtinBounded(
        language: String?, code: String
    ) -> ([SyntaxHighlight], Bool) {
        guard let lang = language.map(Language.fromNameOrAuto), lang != .plain, !code.isEmpty
        else { return ([], false) }
        let lexer = lexerState
        let highlights = lexer.highlights(language: lang, code: code)
        return (highlights, lexer.lastProvisional)
    }

    /// Token scopes for use by Kit components that provide their own cache.
    internal static func lexBuiltinUncached(language: String?, code: String) -> [HighlightSpan] {
        lexBuiltinChecked(language: language, code: code).tokens
    }

    internal static func lexBuiltinChecked(
        language: String?, code: String
    ) -> (tokens: [HighlightSpan], provisional: Bool) {
        guard let lang = language.map(Language.fromNameOrAuto), lang != .plain else { return ([], false) }
        let limited = limitedSource(code)
        guard !limited.isEmpty else { return ([], false) }
        let lexer = lexerState
        let tokens = lexer.lexUncached(language: lang, code: limited)
        return (tokens, lexer.lastProvisional)
    }

    /// Cached built-in syntax highlighting.
    public static func highlight(language: String?, code: String) -> [SyntaxHighlight] {
        SyntaxHighlighter.builtin.highlight(language: language, code: code)
    }

    /// Resolve a dedicated language before the universal code scanner.
    /// Explicit plain formats, dotfiles and unrecognized bare names stay plain.
    public static func langForPath(_ path: String) -> String? {
        let name: String
        if let sep = path.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(path[path.index(after: sep)...])
        } else {
            name = path
        }
        guard !name.isEmpty else { return nil }
        let lower = String(decoding: name.utf8.map { byte in
            byte >= 65 && byte <= 90 ? byte + 32 : byte
        }, as: UTF8.self)
        guard !lower.hasPrefix(".env.") else { return nil }
        if let known = pathTable[name] ?? reservedFileNames[lower] {
            return known.isEmpty ? nil : known
        }
        let trimmed = lower.first == "." ? lower.dropFirst() : lower[...]
        guard let dot = trimmed.firstIndex(of: "."), dot != trimmed.startIndex else { return nil }
        let stem = trimmed[..<dot]
        let rest = trimmed[trimmed.index(after: dot)...]
        if rest.contains("."), let known = pathTable[String(rest)], !known.isEmpty {
            return known
        }
        let ext = String(rest.lastIndex(of: ".").map { rest[rest.index(after: $0)...] } ?? rest)
        let known = pathTable[ext]
        if let known, !known.isEmpty { return known }
        guard !ext.isEmpty, !ext.hasSuffix("~"), !ext.utf8.allSatisfy({ (48...57).contains($0) }),
              !nonCodeExtensions.contains(ext) else { return nil }
        // An explicit blank in Desktop's table disambiguates m, pl, pp and s.
        if known == nil, let alias = Language.fromName(ext), alias != .plain {
            return alias.name
        }
        return stem == "license" || stem == "copying" ? nil : "auto"
    }

    private static let reservedFileNames: [String: String] = {
        let names = [
            "Appraisals", "BUCK", "BUILD", "Berksfile", "Brewfile",
            "CMakeLists.txt", "CODEOWNERS", "COMMIT_EDITMSG", "Capfile", "Dangerfile",
            "Dockerfile", "Gemfile", "Guardfile", "Makefile", "PACKAGE",
            "Rakefile", "Thorfile", "Tiltfile", "Vagrantfile", "WORKSPACE"
        ]
        return Dictionary(uniqueKeysWithValues: names.map { ($0.lowercased(), pathTable[$0]!) })
    }()

    /// Non-code extensions from rune-kit-core/src/syntax/paths.rs.
    internal static let nonCodeExtensions: Set<String> = [
        "7z", "a", "aac", "adoc", "ai", "apk", "arrow", "asc", "asciidoc", "avi", "avif", "avro",
        "bak", "bib", "bin", "bmp", "bz2", "cer", "cfg", "changelog", "citation", "class", "conf",
        "config", "copying", "crt", "csv", "dat", "db", "deb", "der", "desktop", "device", "dist",
        "dll", "dmg", "doc", "dockerignore", "docx", "ds_store", "dta", "dylib", "editorconfig",
        "eml", "env", "eot", "eps", "epub", "err", "eslintignore", "example", "exe", "feather",
        "feature", "flac", "gif", "gitattributes", "gitignore", "gitkeep", "gitmodules", "gpg", "gz",
        "htaccess", "http", "icns", "ico", "ignore", "ini", "ipa", "iso", "jar", "jpeg", "jpg",
        "key", "lib", "license", "local", "lock", "lockb", "log", "logs", "lz4", "m4a", "m4v",
        "mailmap", "man", "mbox", "mdc", "mediawiki", "mkv", "mov", "mp3", "mp4", "msi", "news",
        "notice", "npmignore", "o", "obj", "ogg", "old", "opus", "orc", "org", "orig", "otf", "out",
        "p12", "parquet", "patents", "path", "pdf", "pem", "pfx", "pkg", "plain", "plist", "png",
        "po", "pod", "pot", "potx", "ppt", "pptx", "prettierignore", "properties", "ps", "psd", "psv",
        "pub", "pyc", "pyd", "pyo", "qmldir", "rar", "readme", "reg", "rej", "rest", "rlib", "rmeta",
        "rpm", "rst", "rtf", "sample", "service", "sha256", "sha512", "sig", "snap", "so", "socket",
        "sqlite", "sqlite3", "srt", "ssv", "sum", "swo", "swp", "tar", "target", "temp", "texi",
        "text", "tgz", "tif", "tiff", "timer", "tmp", "todo", "tsv", "ttf", "txt", "vtt", "war",
        "wav", "webm", "webp", "whl", "wiki", "woff", "woff2", "xls", "xlsx", "xz", "zip", "zst",
    ]

    // MARK: - Internals

    internal static let maxSourceBytes = 128 * 1024
    internal static let maxTokens = 32 * 1024
    internal static let maxStreams = 4
    internal static let maxLast = 4
    internal static let streamCacheBytes = 2 << 20
    internal static let memoryGauge = MemoryGauge.heap("rune.kit.syntax")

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
            registerThreadRestHook {
                Syntax.restSyntaxCache()
            }
            RuntimeTrimHooks.register {
                Syntax.trimUnused()
            }
        }
    }

    internal static func restSyntaxCache() {
        SyntaxHighlighter.restCache()
        lexerState.rest()
    }

    internal static func trimUnused() {
        SyntaxHighlighter.trimCache()
        lexerState.trimUnused()
    }

    internal static func noteMapped(_ count: Int) { mappedTokensBox.count += count }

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

/// A single source allocation can be shared across token and theme caches.
/// Both caches charge its size to their own limits, but telemetry counts it
/// once, until the last cache or editor entry releases its reference.
internal final class SyntaxSharedSource: Sendable {
    let key: KitSourceKey
    private let lease: MemoryLease
    var source: String { key.source }
    var leasedBytes: Int { Int(lease.bytes) }

    init(_ key: KitSourceKey) {
        self.key = key
        lease = Syntax.memoryGauge.track(Int64(key.source.utf8.count))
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
        highlightWithSource(language: language, code: code).highlights
    }

    internal func highlightWithSource(
        language: String?, code: String
    ) -> (source: SyntaxSharedSource, highlights: [SyntaxHighlight]) {
        let result = highlightWithSourceChecked(language: language, code: code)
        return (result.source, result.highlights)
    }

    internal func highlightWithSourceChecked(
        language: String?, code: String
    ) -> (source: SyntaxSharedSource, highlights: [SyntaxHighlight], provisional: Bool) {
        let limited = Syntax.limitedSource(code)
        let cache = Self.cache
        let key = CacheKey(id: identity, language: language.map(KitSourceKey.init), code: KitSourceKey(limited))
        if let hit = cache.get(key) { return (hit.0, hit.1, false) }
        let result: [SyntaxHighlight], provisional: Bool
        if let fn {
            result = Self.tidy(fn(language, limited), source: limited)
            provisional = false
        } else {
            (result, provisional) = Syntax.builtinBounded(language: language, code: limited)
        }
        let entry = (SyntaxSharedSource(key.code), result)
        if provisional { return (entry.0, result, true) }
        let bytes = (language?.utf8.count ?? 0) + result.count * MemoryLayout<SyntaxHighlight>.stride + 96
        cache.insertWithWeights(key, value: entry, bytes: limited.utf8.count + bytes, gaugeBytes: bytes)
        return (entry.0, result, false)
    }

    /// A growing source keeps an incremental session without filling the settled-code cache.
    /// A custom highlighter keeps its usual identity and source normalization.
    public func highlightStreaming(language: String?, code: String) -> [SyntaxHighlight] {
        if !isBuiltin { return highlight(language: language, code: code) }
        let limited = Syntax.limitedSource(code)
        guard !limited.isEmpty, let lang = language.map(Language.fromNameOrAuto), lang != .plain else {
            return []
        }
        return Syntax.lexerState.highlightsStreaming(language: lang, code: limited)
    }

    /// Copies of the theme result share storage until mutation.
    public func sharedSpans(
        language: String?, code: String, theme: SyntaxTheme, offset: Int = 0
    ) -> [RichSpan] {
        if case let .full(spans) = themedSpans(
            language: language, code: code, theme: theme, offset: offset, compact: false
        ) { return spans }
        return []
    }

    /// A weighted theme needs rich spans. An empty array means no tokens
    /// were colored, while nil requests a fallback to rich text.
    public func sharedColorSpans(
        language: String?, code: String, theme: SyntaxTheme, offset: Int = 0
    ) -> [ColorSpan]? {
        guard !theme.hasWeights else { return nil }
        if case let .colors(spans) = themedSpans(
            language: language, code: code, theme: theme, offset: offset, compact: true
        ) { return spans }
        return []
    }

    private func themedSpans(
        language: String?, code: String, theme: SyntaxTheme, offset: Int, compact: Bool
    ) -> ThemedSpans {
        if isBuiltin && language.map(Syntax.known) != true { return .full([]) }
        let limited = Syntax.limitedSource(code)
        guard !limited.isEmpty else { return .full([]) }
        let cache = Self.themed
        let tag = language.map(KitSourceKey.init)
        func key(_ source: KitSourceKey) -> ThemedKey {
            ThemedKey(source: CacheKey(id: identity, language: tag, code: source),
                      theme: theme, offset: offset, compact: compact)
        }
        if let hit = cache.get(key(KitSourceKey(limited))) { return hit.spans }
        let (source, highlights, provisional) = highlightWithSourceChecked(language: language, code: limited)
        let spans: ThemedSpans = compact
            ? .colors(theme.colorSpans(highlights, offset: offset))
            : .full(theme.spans(highlights, offset: offset))
        guard !provisional else { return spans }
        let bytes = (language?.utf8.count ?? 0) + spans.bytes + 96
        cache.insertWithWeights(key(source.key), value: (source, spans),
                                bytes: source.leasedBytes + bytes, gaugeBytes: bytes)
        return spans
    }

    public func colorSpansStreaming(
        language: String?, code: String, theme: SyntaxTheme, offset: Int = 0
    ) -> [ColorSpan]? {
        guard !theme.hasWeights else { return nil }
        if !isBuiltin { return sharedColorSpans(language: language, code: code, theme: theme, offset: offset) }
        let limited = Syntax.limitedSource(code)
        guard !limited.isEmpty, let lang = language.map(Language.fromNameOrAuto), lang != .plain else {
            return []
        }
        return Syntax.lexerState.colorSpansStreaming(language: lang, code: limited, theme: theme, offset: offset)
    }

    public func certifiedSpans(
        language: String?, code: String, theme: SyntaxTheme, offset: Int = 0
    ) -> CertifiedSpans {
        theme.certifiedSpans(highlight(language: language, code: code), offset: offset)
    }

    /// Extends a cached proof for complete lines. Replaces only the unsettled tail on append.
    public func certifiedSpansStreaming(
        language: String?, code: String, theme: SyntaxTheme, offset: Int = 0
    ) -> CertifiedSpans {
        if !isBuiltin { return certifiedSpans(language: language, code: code, theme: theme, offset: offset) }
        let limited = Syntax.limitedSource(code)
        guard !limited.isEmpty, let lang = language.map(Language.fromNameOrAuto), lang != .plain else {
            return CertifiedSpans()
        }
        return Syntax.lexerState.certifiedSpansStreaming(language: lang, code: limited, theme: theme, offset: offset)
    }

    private struct ThemedKey: Hashable, Sendable {
        let source: CacheKey
        let theme: SyntaxTheme
        let offset: Int
        let compact: Bool
    }

    private enum ThemedSpans: Sendable {
        case full([RichSpan])
        case colors([ColorSpan])

        var bytes: Int {
            switch self {
            case let .full(spans): spans.count * MemoryLayout<RichSpan>.stride
            case let .colors(spans): spans.count * MemoryLayout<ColorSpan>.stride
            }
        }
    }

    private struct CacheKey: Hashable, Sendable {
        let id: KitSourceKey
        let language: KitSourceKey?
        let code: KitSourceKey
        let generation = Syntax.webModuleGeneration()
    }

    private typealias CachedHighlights = (source: SyntaxSharedSource, highlights: [SyntaxHighlight])
    private typealias CachedThemed = (source: SyntaxSharedSource, spans: ThemedSpans)

    private static var cache: BudgetCache<CacheKey, CachedHighlights> {
        Syntax.ensureRestHookRegistered()
        return runeExecutionLocal(forKey: "rune.kit.syntaxHighlights", create: {
            BudgetCache(limitBytes: 2 << 20, gauge: Syntax.memoryGauge)
        })
    }

    private static var themed: BudgetCache<ThemedKey, CachedThemed> {
        Syntax.ensureRestHookRegistered()
        return runeExecutionLocal(forKey: "rune.kit.syntaxSpans", create: {
            BudgetCache(limitBytes: 1 << 20, gauge: Syntax.memoryGauge)
        })
    }

    internal static var cacheStats: (Int, Int) { (cache.count, cache.bytes) }

    /// Inspect the settled cache without promoting or reviving an entry.
    internal func cacheContains(language: String?, code: String) -> Bool {
        let key = CacheKey(id: identity, language: language.map(KitSourceKey.init),
                           code: KitSourceKey(Syntax.limitedSource(code)))
        return Self.cache.peek(key) != nil
    }
    internal func cachedSpanSource(
        language: String?, code: String, theme: SyntaxTheme, offset: Int = 0, compact: Bool
    ) -> SyntaxSharedSource? {
        let key = CacheKey(id: identity, language: language.map(KitSourceKey.init),
                           code: KitSourceKey(Syntax.limitedSource(code)))
        return Self.themed.peek(ThemedKey(source: key, theme: theme, offset: offset, compact: compact))?.source
    }

    internal static var sharedSpanCacheStats: (Int, Int) { (themed.count, themed.bytes) }

    internal static func restCache() {
        cache.rest()
        themed.rest()
    }

    internal static func trimCache() {
        cache.trimUnused()
        themed.trimUnused()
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
        let textL = c.textBase.toOKLab()[0]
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
        colors[Syntax.inserted.rawValue] = kit.roleColor(.added)
        colors[Syntax.deleted.rawValue] = kit.roleColor(.removed)
        colors[Syntax.heading.rawValue] = paint(335)
        colors[Syntax.link.rawValue] = paint(225)
        colors[Syntax.operator.rawValue] = c.textMuted.mix(with: c.textBase, t: 0.5)
        colors[Syntax.regex.rawValue] = paint(170)
        colors[Syntax.attribute.rawValue] = paint(40)
        colors[Syntax.variable.rawValue] = c.textBase.mix(with: c.textContrast, t: 0.25)
        let floor = kit.textFloor()
        let surfaces = kit.textSurfaces()
        for i in colors.indices {
            colors[i] = legibleOnAll(opaqueOver(colors[i], c.bgBase), surfaces, min: floor)
        }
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

    public var hasWeights: Bool { weights.contains { ($0 ?? 0) > 0 } }

    public func colorSpans(_ highlights: [SyntaxHighlight], offset: Int = 0) -> [ColorSpan] {
        var out: [ColorSpan] = []
        out.reserveCapacity(highlights.count)
        appendColorSpans(highlights, offset: offset, into: &out)
        return out
    }

    public func appendColorSpans<C: Collection>(
        _ highlights: C, offset: Int = 0, into out: inout [ColorSpan]
    ) where C.Element == SyntaxHighlight {
        recordSpansConverted(highlights.count)
        for item in highlights {
            let (start, startOverflow) = item.range.lowerBound.addingReportingOverflow(offset)
            let (end, endOverflow) = item.range.upperBound.addingReportingOverflow(offset)
            guard !startOverflow, !endOverflow, offset >= 0, item.range.lowerBound >= 0,
                  UInt32(exactly: end) != nil else { break }
            out.append(ColorSpan(start, end, paint(item.paint)))
        }
    }

    public func colorSpansShared(_ highlights: [SyntaxHighlight], offset: Int = 0) -> [ColorSpan]? {
        hasWeights ? nil : colorSpans(highlights, offset: offset)
    }

    public func paint(_ p: SyntaxPaint) -> Color {
        switch p {
        case .kind(let k): color(for: k)
        case .color(let c): c
        }
    }

    /// Byte-range Rune spans for highlighted code embedded at a UTF-8 offset.
    public func spans(_ highlights: [SyntaxHighlight], offset: Int = 0) -> [RichSpan] {
        certifiedSpans(highlights, offset: offset).asSlice
    }

    public func certifiedSpans(_ highlights: [SyntaxHighlight], offset: Int = 0) -> CertifiedSpans {
        var out = CertifiedSpans(capacity: highlights.count)
        appendCertifiedSpans(highlights, offset: offset, into: &out)
        return out
    }

    public func appendCertifiedSpans<C: Collection>(
        _ highlights: C, offset: Int = 0, into out: inout CertifiedSpans
    ) where C.Element == SyntaxHighlight {
        recordSpansConverted(highlights.count)
        for item in highlights {
            let (start, startOverflow) = item.range.lowerBound.addingReportingOverflow(offset)
            let (end, endOverflow) = item.range.upperBound.addingReportingOverflow(offset)
            guard !startOverflow, !endOverflow, start >= 0, offset >= 0, item.range.lowerBound >= 0,
                  UInt32(exactly: end) != nil else {
                out.invalidateProof()
                break
            }
            var span = RichSpan(start..<end)
            span.color = paint(item.paint)
            if case let .kind(kind) = item.paint { span.weight = weight(for: kind) }
            out.push(span)
        }
    }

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
                Rune.text(language.lowercased()).font(ty.smallMedium).color(c.textMuted)
            )
        } else {
            header = header.child(
                Rune.text("code").font(ty.small).color(c.textFaint)
            )
        }
        header = header.child(
            Rune.text("\(lineCount) \(lineCount == 1 ? "line" : "lines")").font(ty.small).color(c.textFaint)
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
                        .child(Rune.text("\(lineNum)").font(ty.mono).size(11).color(selected ? c.textAccent : c.textFaint))
                )
            }

            if spans.isEmpty {
                lineRow = lineRow.child(Rune.text(" ").font(ty.mono).color(c.textBase))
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
