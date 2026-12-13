// Asynchronous host font lookup from rune-text/src/fonts/system_fonts/async_load.rs.
import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif
#if canImport(CoreText)
import CoreText
#endif
#if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
import CRuneDesktopText
#endif

internal struct FontFallbackQuery: Hashable, Sendable {
    enum Slot: Hashable, Sendable {
        case named(String)
        case script(ScriptTag)
        case symbols
        case emoji
        case math
        case mono
        case cjk
    }
    var slot: Slot
    var locale: String
    var mono: Bool
    var sample: Unicode.Scalar?
    var windows: WindowsFontLoad? = nil

    var script: ScriptTag? {
        switch slot {
        case .script(let tag): return tag
        case .math: return .math
        case .cjk:
            if let sample, case .script(let tag) = UnicodeScripts.script(of: sample) { return tag }
            return "Hani"
        default: return nil
        }
    }

    /// Linux and DirectWrite resolve a script family for the requested
    /// writing system. Keep one pending job per script and locale, allowing
    /// an untagged, simplified, traditional, Japanese and Korean Han face
    /// to coexist. Native shapers handle individual missing glyphs.
    var canonical: Self {
        guard let tag = script else { return self }
        var key = self
        key.locale = SystemFontFallbackRules.canonicalScriptCacheKey(script: tag.rawValue,
            locale: locale.isEmpty ? nil : locale).locale ?? ""
        if case .cjk = slot {
            switch tag {
            case "Hani": key.sample = "漢"
            case "Hira": key.sample = "あ"
            case "Kana": key.sample = "ア"
            case "Hang": key.sample = "한"
            default: break
            }
        }
        return key
    }

    /// Native name lookups are case insensitive.
    static func named(_ name: String) -> Self {
        Self(slot: .named(name.lowercased()), locale: "", mono: false, sample: nil)
    }
}

internal struct SystemFontAnswer: Sendable {
    var name: String
    var file: FontFileReference
    var data: Data
}

/// A process-shared cache for native fallback decisions. Slots use the
/// requested language as well as the scalar, preserving CJK variants.
private final class FallbackDirectory: @unchecked Sendable {
    static let shared = FallbackDirectory()
    private let lock = NSLock()
    private var entries = [FontFallbackQuery: FontLookup<String>]()
    private var order = [FontFallbackQuery]()
    private let lease = TextMemory.fonts.track(0)

    func cached(_ query: FontFallbackQuery) -> FontLookup<String>? {
        lock.withLock { entries[query] }
    }

    func resolve(_ query: FontFallbackQuery) -> String? {
        if let hit = cached(query) { return hit.value }
        let result = Self.find(query)
        lock.withLock {
            if entries[query] != nil { return }
            if entries.count >= 2048 { entries.removeValue(forKey: order.removeFirst()) }
            order.append(query)
            entries[query] = FontLookup(result)
            lease.set(Int64(TextLayoutLease.mapBytes(entries) + TextMemory.arrayBytes(order)))
        }
        return result
    }

    private static func find(_ query: FontFallbackQuery) -> String? {
        guard let scalar = query.sample else { return nil }
        #if canImport(CRuneDesktopText) && (os(Linux) || os(Windows))
        var buffer = [CChar](repeating: 0, count: 1024)
        #if os(Windows)
        guard let match = WindowsScriptFallback.localFace(for: scalar, locale: query.locale, map: { locale in
            var scale: Float = 1
            let count = rune_windows_fallback_family_with_scale(scalar.value, locale, query.mono ? 1 : 0,
                                                                &buffer, Int32(buffer.count), &scale)
            guard count > 0 else { return nil }
            let name = String(decoding: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return (name, scale)
        }, available: { name in
            guard let file = DefaultFontFaceCache.shared.resolve(name),
                  let data = SystemFontFiles.shared.load(file.path),
                  let face = InstalledFontFace(data, index: file.face) else { return false }
            return face.countMapped([scalar]) == 1
        }) else { return nil }
        OpticalFontScale.record(match.family, scale: match.scale)
        return match.family
        #else
        let count = rune_desktop_fallback_family(scalar.value, query.locale, query.mono ? 1 : 0,
                                                 &buffer, Int32(buffer.count))
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #endif
        #elseif canImport(CoreText)
        let text = String(scalar) as CFString
        let locale = query.locale.isEmpty ? nil : query.locale as CFString
        let base = CTFontCreateUIFontForLanguage(query.mono ? .userFixedPitch : .system, 14, locale)
            ?? CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let font = CTFontCreateForString(base, text, CFRange(location: 0, length: CFStringGetLength(text)))
        return InstalledFontDirectory.appleFallback(font, scalar: scalar, locale: query.locale)
        #elseif os(Android)
        let android = AndroidFontConfig.systemDefault()
        for path in android.fallbackPaths(forLanguage: query.locale) {
            guard let data = SystemFontFiles.shared.load(path) else { continue }
            for index in 0..<InstalledFontFace.count(data) {
                guard let face = InstalledFontFace(data, index: index), face.countMapped([scalar]) == 1 else { continue }
                if let name = face.family { return name }
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    func lookup(_ query: FontFallbackQuery, cachedOnly: Bool) -> FontLookup<SystemFontAnswer>? {
        if let windows = query.windows {
            guard let entries = windows.resolve(cachedOnly: cachedOnly) else { return nil }
            for answer in entries {
                if let sample = query.sample {
                    guard let face = InstalledFontFace(answer.data, index: answer.file.face),
                          face.countMapped([sample]) == 1 else { continue }
                }
                return .found(answer)
            }
            // DirectWrite can supply another family if a direct file is
            // absent, unsupported, or lacks this particular character.
            var ordinary = query
            ordinary.windows = nil
            return lookup(ordinary, cachedOnly: cachedOnly)
        }
        let name: String
        if case .named(let family) = query.slot { name = family }
        else if cachedOnly {
            guard let cached = cached(query) else { return nil }
            guard let family = cached.value else { return .missing }
            name = family
        } else {
            guard let match = resolve(query) else { return .missing }
            name = match
        }
        let face: FontFileReference
        let bytes: Data
        if cachedOnly {
            guard let cached = DefaultFontFaceCache.shared.cached(name) else { return nil }
            guard let value = cached.value else { return .missing }
            face = value
            guard let cached = SystemFontFiles.shared.cached(value.path) else { return nil }
            guard let data = cached.value else { return .missing }
            bytes = data
        } else {
            guard let f = DefaultFontFaceCache.shared.resolve(name),
                  let data = SystemFontFiles.shared.load(f.path) else { return .missing }
            face = f
            bytes = data
        }
        return .found(SystemFontAnswer(name: name, file: face, data: bytes))
    }
}

final class SystemFontJobs: @unchecked Sendable {
    static let shared = SystemFontJobs()
    private let worker: OnDemandFontWorker<FontFallbackQuery>
    init(worker: OnDemandFontWorker<FontFallbackQuery> = .init(name: "rune-system-fonts")) {
        self.worker = worker
    }
    private let lock = NSLock()
    private typealias Handler = @Sendable (FontLookup<SystemFontAnswer>?) -> Void
    private var listeners = [FontFallbackQuery: [Handler]]()

    func submit(_ query: FontFallbackQuery, reply: @escaping @Sendable (FontLookup<SystemFontAnswer>?) -> Void) {
        let first = lock.withLock {
            listeners[query, default: []].append(reply)
            return listeners[query]?.count == 1
        }
        guard first else { return }
        let accepted = worker.enqueue(query, run: { [self] task in
            let result = FallbackDirectory.shared.lookup(task, cachedOnly: false) ?? .missing
            finish(task, result)
        }, onAbort: { [self] task in finish(task, nil) })
        if !accepted { finish(query, nil) }
    }

    private func finish(_ query: FontFallbackQuery, _ result: FontLookup<SystemFontAnswer>?) {
        let callbacks = lock.withLock { listeners.removeValue(forKey: query) ?? [] }
        for callback in callbacks { callback(result) }
    }

    func warm(_ query: FontFallbackQuery) {
        // Already on the prewarm worker. Avoid starting a second thread and
        // keep all preload operations within the deferred-eviction window.
        _ = FallbackDirectory.shared.lookup(query.canonical, cachedOnly: false)
    }
}

/// Pending queries belong to a text system. Completion never mutates a layout
/// on the worker. It publishes results to the current live-wake lane, then the
/// frame thread adopts them together before measuring any new text.
internal final class AsyncSystemFonts: @unchecked Sendable {
    typealias Wake = @Sendable () -> Void
    private let jobs: SystemFontJobs
    init(jobs: SystemFontJobs = .shared) { self.jobs = jobs }

    /// Native lookups and file mappings use the same coalesced work queue
    /// as on-demand requests. The queue releases all locks between queries.
    static func preloadCommonFallbacks() {
        #if !os(WASI)
        let worker = SystemFontJobs.shared
        #if os(Linux)
        for name in SystemFontFallbackRules.linuxSymbolFallbacks {
            guard systemFontsEnabled() else { return }
            worker.warm(.named(name))
        }
        #elseif os(Windows)
        for name in ["Segoe UI", "Segoe UI Symbol", "Segoe UI Emoji", "Cambria Math"] {
            guard systemFontsEnabled() else { return }
            worker.warm(.named(name))
        }
        #endif
        guard systemFontsEnabled() else { return }
        worker.warm(.init(slot: .emoji, locale: "", mono: false, sample: "😀"))
        for (sample, locale) in SystemFontFallbackRules.commonCJKPrewarmQueries {
            guard systemFontsEnabled() else { return }
            worker.warm(.init(slot: .cjk, locale: locale ?? "", mono: false, sample: sample))
        }
        guard systemFontsEnabled() else { return }
        worker.warm(.init(slot: .mono, locale: "", mono: true, sample: "M"))
        for name in FontFamily.systemMonoFamilies {
            guard systemFontsEnabled() else { return }
            worker.warm(.named(name))
        }
        #endif
    }

    private let lock = NSLock()
    private var callback: Wake?
    private var checked = Set<FontFallbackQuery>()
    private var queriedNames = Set<String>()
    private var pendingNames = Set<String>()
    private var ready: [(FontFallbackQuery, FontLookup<SystemFontAnswer>)] = []
    private var scripts = [ScriptFallbackCacheKey: [String]]()
    private var monospaceScripts = [ScriptFallbackCacheKey: [String]]()
    private(set) var loadedFiles = LoadedSystemFonts.shared
    private var seenFaces = Set<FontFileReference>()

    /// Invoked while constructing an isolated text system, before publication.
    func isolateCollection() { loadedFiles = LoadedSystemFonts() }
    private var seenCJK = Set<Unicode.Scalar>()
    var windowsDirectory = WindowsFontSlot.systemDirectory
    private var windows = [WindowsFontSlot: WindowsFontLoadState]()
    var preparesFonts: Bool { isEnabled || windowsDirectory != nil }

    #if os(Linux) || os(Windows)
    private let enabled = Atomic(false)
    private let published = Atomic(false)
    var isEnabled: Bool { enabled.load(ordering: .acquiring) }
    var isReady: Bool { published.load(ordering: .acquiring) }
    #else
    var isEnabled: Bool { lock.withLock { callback != nil } }
    var isReady: Bool { lock.withLock { !ready.isEmpty } }
    #endif

    private let lookupLease = TextMemory.fonts.track(0)
    private var familyNameBytes = 0
    private var scriptBytes = 0
    var heapBytes: Int { Int(lookupLease.bytes) }

    /// Private fallback tables. File paths and registered names belong to
    /// loadedFiles. Pending answers hold handles to independently owned Data.
    private func syncLookupGauge() {
        var bytes = familyNameBytes + scriptBytes
        bytes += queriedNames.capacity * MemoryLayout<String>.stride
        bytes += pendingNames.capacity * MemoryLayout<String>.stride
        bytes += checked.capacity * MemoryLayout<FontFallbackQuery>.stride
        bytes += seenCJK.capacity * MemoryLayout<Unicode.Scalar>.stride
        bytes += seenFaces.capacity * MemoryLayout<FontFileReference>.stride
        bytes += TextLayoutLease.mapBytes(windows) + TextMemory.arrayBytes(ready)
        bytes += TextLayoutLease.mapBytes(scripts) + TextLayoutLease.mapBytes(monospaceScripts)
        lookupLease.set(Int64(bytes))
    }

    var pendingFamilies: Set<String> {
        guard isEnabled else { return [] }
        return lock.withLock { pendingNames }
    }

    func setWaker(_ wake: Wake?) {
        #if os(WASI)
        return
        #else
        let notify = lock.withLock {
            callback = wake
            #if os(Linux) || os(Windows)
            enabled.store(wake != nil, ordering: .releasing)
            #endif
            return !ready.isEmpty
        }
        if notify { wake?() }
        #endif
    }

    func registered(mono: Bool, language: String?) -> ScriptFallbackMap {
        guard preparesFonts else { return [:] }
        let current = lock.withLock { (scripts, monospaceScripts) }
        var result = ScriptFallbackMap()
        func append(_ key: ScriptFallbackCacheKey, _ names: [String]) {
            guard key == SystemFontFallbackRules.canonicalScriptCacheKey(script: key.script, locale: language) else { return }
            let tag = ScriptTag(key.script)
            for name in names where result[tag]?.contains(name) != true { result[tag, default: []].append(name) }
        }
        if mono { for (key, names) in current.1 { append(key, names) } }
        for (key, names) in current.0 { append(key, names) }
        if !mono { for (key, names) in current.1 { append(key, names) } }
        return result
    }

    func needsNames(_ css: String) -> Bool {
        guard !css.isEmpty else { return false }
        return lock.withLock {
            guard !queriedNames.contains(css) else { return false }
            if queriedNames.count < 512 {
                queriedNames.insert(css)
                familyNameBytes += TextMemory.stringBytes(css)
                syncLookupGauge()
            }
            return true
        }
    }

    /// Try Windows' small fixed set of UI font files before the native
    /// family traversal. Windows uses the same probe in synchronous hosts.
    func requestWindows(_ request: FontFallbackQuery, load: WindowsFontLoad) -> Bool {
        let decision = lock.withLock {
            let capacity = windows.capacity
            let result = windows[load.slot, default: .init()].request(load.variants, symbols: load.symbols)
            if capacity != windows.capacity { syncLookupGauge() }
            return result
        }
        switch decision {
        case .holdBack: return false
        case .settled:
            let present = lock.withLock { windows[load.slot]?.registered == true }
            if !present { return self.request(request) }
            return false
        case .load(let variants, let symbols):
            var query = request.canonical
            var work = load
            work.variants = variants
            work.symbols = symbols
            query.windows = work
            if let cached = FallbackDirectory.shared.lookup(query, cachedOnly: isEnabled) {
                return lock.withLock { apply(query, cached) }
            }
            lock.withLock { windows[load.slot, default: .init()].enqueue(variants, symbols: symbols) }
            jobs.submit(query) { [weak self, query] result in
                self?.publish(query, result)
            }
            return false
        }
    }

    /// A cached result can be used synchronously. An uncached result wakes the
    /// current handler once the worker publishes it, including a negative result.
    @discardableResult
    func request(_ request: FontFallbackQuery) -> Bool {
        let query = request.canonical
        let fresh = lock.withLock {
            guard callback != nil, !checked.contains(query) else { return false }
            if case .cjk = query.slot, let scalar = query.sample {
                if seenCJK.count >= 512 && !seenCJK.contains(scalar) { return false }
                seenCJK.insert(scalar)
            }
            if checked.count >= 4096 { return false }
            checked.insert(query)
            syncLookupGauge()
            return true
        }
        guard fresh else { return false }
        if let hit = FallbackDirectory.shared.lookup(query, cachedOnly: true) {
            return lock.withLock { apply(query, hit) }
        }
        if case .named(let family) = query.slot {
            lock.withLock {
                pendingNames.insert(family)
                syncLookupGauge()
            }
        }
        jobs.submit(query) { [weak self] result in
            self?.publish(query, result)
        }
        return false
    }

    private func publish(_ query: FontFallbackQuery, _ result: FontLookup<SystemFontAnswer>?) {
        // Thread startup failure is not a negative font lookup. Roll every
        // pending claimant back so its next layout may retry the same slot.
        guard let result else {
            lock.withLock {
                checked.remove(query)
                if let work = query.windows {
                    windows[work.slot, default: .init()].cancel(work.variants, symbols: work.symbols)
                }
                if case .named(let name) = query.slot {
                    pendingNames.remove(name)
                    queriedNames.removeAll(keepingCapacity: true)
                    familyNameBytes = 0
                    syncLookupGauge()
                }
            }
            return
        }
        let wake: Wake? = lock.withLock {
            let shouldWake = ready.isEmpty
            ready.append((query, result))
            syncLookupGauge()
            #if os(Linux) || os(Windows)
            published.store(true, ordering: .releasing)
            #endif
            return shouldWake ? callback : nil
        }
        wake?()
    }

    private func apply(_ query: FontFallbackQuery, _ result: FontLookup<SystemFontAnswer>) -> Bool {
        if case .named(let name) = query.slot { pendingNames.remove(name) }
        var changed = false
        if let work = query.windows {
            let direct = result.value?.name == work.slot.name
            let settled = windows[work.slot, default: .init()].complete(
                work.variants, registered: direct, checkedSymbols: work.symbols,
                loadedSymbols: work.symbols && result.value != nil && !direct)
            changed = settled.relayoutHeldBack || (settled.newlyLoaded && direct)
        }
        guard let face = result.value, let name = loadedFiles.adopt(face) else { return changed }
        changed = seenFaces.insert(face.file).inserted || changed
        defer { syncLookupGauge() }
        if let tag = query.script {
            let key = ScriptFallbackCacheKey(script: tag.rawValue, locale: query.locale.isEmpty ? nil : query.locale)
            if query.mono {
                if monospaceScripts[key]?.contains(name) != true {
                    let old = monospaceScripts[key]?.capacity ?? 0
                    monospaceScripts[key, default: []].append(name)
                    scriptBytes += ((monospaceScripts[key]?.capacity ?? 0) - old) * MemoryLayout<String>.stride
                    changed = true
                }
            } else if scripts[key]?.contains(name) != true {
                let old = scripts[key]?.capacity ?? 0
                scripts[key, default: []].append(name)
                scriptBytes += ((scripts[key]?.capacity ?? 0) - old) * MemoryLayout<String>.stride
                changed = true
            }
        }
        return changed
    }

    func drain(allowed: Bool) -> Bool {
        guard isReady else { return false }
        return lock.withLock {
            var changed = false
            for (query, result) in ready {
                if allowed { changed = apply(query, result) || changed }
                else {
                    checked.remove(query)
                    if let work = query.windows { windows[work.slot] = nil }
                    if case .named(let name) = query.slot { pendingNames.remove(name) }
                }
            }
            ready.removeAll(keepingCapacity: true)
            #if os(Linux) || os(Windows)
            published.store(false, ordering: .releasing)
            #endif
            return changed
        }
    }
}

/// Resolve each detected language once. All tags participate in script
/// segmentation, but a run only receives families selected for its paragraph.
struct ParagraphScriptFamilies {
    let languages: ParagraphLanguages
    private let primary: ScriptFallbackMap
    private var others: [String?: ScriptFallbackMap] = [:]
    private(set) var registered: ScriptFallbackMap

    init(_ languages: ParagraphLanguages, system: TextSystem, style: TextStyle) {
        self.languages = languages
        primary = system.shapingScriptFamilies(style, locale: languages.base)
        registered = primary
        for span in languages.overrides where others[span.tag] == nil {
            let families = system.shapingScriptFamilies(style, locale: span.tag)
            others[span.tag] = families
            for (tag, names) in families where registered[tag] == nil { registered[tag] = names }
        }
    }

    func at(_ byte: Int) -> ScriptFallbackMap {
        guard !others.isEmpty else { return primary }
        return others[languages.tag(at: byte)] ?? primary
    }
}

public extension TextSystem {
    func setAsyncFallbackWaker(_ wake: (@Sendable () -> Void)?) {
        asyncSystemFonts.setWaker(wake)
    }

    var asyncFallbacksEnabled: Bool { asyncSystemFonts.isEnabled }
    var asyncFallbacksReady: Bool { asyncSystemFonts.isReady }

    @discardableResult
    func followAsyncFallbacks() -> Bool {
        guard asyncSystemFonts.drain(allowed: systemFontsAllowed) else { return false }
        invalidateMeasurements()
        return true
    }

    internal func shapingScriptFamilies(_ style: TextStyle, text: String) -> ScriptFallbackMap {
        shapingScriptFamilies(style, locale: TextLanguageRegistry.effectiveLanguageTag(for: text, chosen: language))
    }

    internal func shapingScriptFamilies(_ style: TextStyle, locale: String?) -> ScriptFallbackMap {
        var result = scriptFallbacks.snapshot
        func append(_ families: [String], to tag: ScriptTag) {
            guard !families.isEmpty else { return }
            var requested = result[tag] ?? []
            for family in families where !requested.contains(family) { requested.append(family) }
            result[tag] = requested
        }
        if let selection = localFontSelection {
            let primary = families()
            var cjk = selection.localCJKFamilies(sans: primary.sans, mono: primary.mono)
            if cjk.count > 1, let locale, let writing = TextLanguageRegistry.parseWriting(from: locale)?.writing {
                cjk = TextLanguageRegistry.fallbackOrder(names: cjk, writing: writing).map { cjk[$0] }
            }
            if !cjk.isEmpty {
                for tag: ScriptTag in ["Hani", "Hira", "Kana", "Hang", "Bopo"] { append(cjk, to: tag) }
            }
        }
        if asyncSystemFonts.preparesFonts {
            let dynamic = asyncSystemFonts.registered(mono: style.family.isMonospace, language: locale)
            for (tag, families) in dynamic { append(families, to: tag) }
        }
        return result
    }

    /// Browser fallback runs have no SFNT glyph identity. Native async
    /// systems consult only what the worker has already resolved.
    func onDemandPlatformCovers(_ scalar: Unicode.Scalar, mono: Bool) -> Bool {
        #if os(WASI)
        return false
        #else
        guard systemFontsAllowed else { return false }
        let query = FontFallbackQuery(slot: .symbols, locale: language ?? "", mono: mono, sample: scalar)
        let directory = FallbackDirectory.shared
        if asyncSystemFonts.preparesFonts { return directory.cached(query)?.value != nil }
        return directory.resolve(query) != nil
        #endif
    }

    internal func prepareSystemFonts(_ text: String, style: TextStyle, spans: [TextSpan]?) {
        guard asyncSystemFonts.preparesFonts, systemFontsAllowed else { return }
        var changed = false
        defer { if changed { invalidateMeasurements() } }
        let chosen = families()
        func names(_ css: String, literal: Bool = false) {
            guard !css.isEmpty, css != DefaultFonts.sansFamily, css != DefaultFonts.monoFamily,
                  (literal || css != "ui-monospace"),
                  asyncSystemFonts.needsNames((literal ? "name:" : "slot:") + css) else { return }
            let local = localFontSelection
            for family in FontFamily.namedCandidates(in: css, singleLiteral: literal) {
                guard family != DefaultFonts.sansFamily, family != DefaultFonts.monoFamily,
                      local?.canonical([family]) == nil else { continue }
                changed = asyncSystemFonts.request(.named(family)) || changed
            }
        }
        func explicit(_ family: FontFamily) {
            switch family {
            case .systemUI: names(chosen.sans)
            case .monospace, .systemMono: names(chosen.mono)
            case .custom(let css): names(css, literal: true); names(chosen.sans)
            }
        }
        explicit(style.family)
        for run in style.spanStyles { if let family = run.spanFamily { explicit(family.fontFamily) } }
        if let spans {
            for span in spans { if let family = span.fontFamily { explicit(family.fontFamily) } }
        }
        // Avoid scalar/script work on ASCII, including hot code-editor lines.
        guard text.utf8.contains(where: { $0 >= 0x80 }) else { return }
        let languages = ParagraphLanguages(text, chosen: language)
        var windowsVisited = Set<WindowsFontLoad>()
        let typography = RunTypography(text: text, spans: spans, style: style)
        let spans = spans ?? []
        var spanIndex = 0
        var spanEnd = spans.first?.text.utf8.count ?? 0
        var offset = 0
        let userScripts = scriptFallbacks.snapshot
        var visited = Set<FontFallbackQuery>()
        let local = localFontSelection
        var coverage = [FamilyCoverageKey: FamilyCoverage]()
        for scalar in text.unicodeScalars {
            defer { offset += scalar.utf8.count }
            guard scalar.value > 0x7f else { continue }
            while spanIndex < spans.count, offset >= spanEnd {
                spanIndex += 1
                if spanIndex < spans.count { spanEnd += spans[spanIndex].text.utf8.count }
            }
            let override = typography.at(offset)?.spanFamily
            let span = spanIndex < spans.count ? spans[spanIndex] : nil
            let family = override?.fontFamily ?? span?.fontFamily?.fontFamily ??
                (span?.monospace == true ? .monospace : style.family)
            let mono = family.isMonospace
            let weight = span?.weight ?? style.weight
            let italic = style.italic || span?.italic == true
            if let local, !local.faces.isEmpty {
                let key = FamilyCoverageKey(family: family, weight: weight, italic: italic)
                if coverage[key] == nil {
                    let stack = family.stack(sans: chosen.sans, mono: chosen.mono)
                    coverage[key] = local.coverage(in: stack, weight: weight, italic: italic)
                }
                if coverage[key]?.covers(scalar, colorOnly: scalar.properties.isEmojiPresentation) == true {
                    continue
                }
            }
            let slot: FontFallbackQuery.Slot
            if style.family == .systemUI && isKeyboardSymbol(scalar) {
                // Bundled Inter already maps all these keys except ⌤.
                // Native Apple UI glyphs resolve through the system CTFont.
                if scalar != "⌤" { continue }
                slot = .symbols
            } else if (0x2190...0x2199).contains(scalar.value) || scalar.value == 0x21aa {
                // All bundled UI and code faces already map these arrows.
                continue
            } else if UnicodeScripts.isMathSymbol(scalar) {
                slot = .math
            } else if SystemFontFallbackRules.isCJK(scalar) {
                slot = .cjk
            } else if scalar.properties.isEmojiPresentation {
                slot = .emoji
                if let family = emojiFamily { names(family) }
            } else if case .script(let tag) = UnicodeScripts.script(of: scalar) {
                if tag == "Latn" || tag == "Cyrl" || tag == "Grek" { continue }
                if let user = userScripts[tag] { for family in user { names(family) } }
                slot = .script(tag)
            } else {
                guard !isPUA(scalar), scalar.value > 0x2000,
                      !scalar.properties.isDefaultIgnorableCodePoint else { continue }
                slot = .symbols
            }
            let locale = languages.tag(at: offset) ?? ""
            let request = FontFallbackQuery(slot: slot, locale: locale, mono: mono, sample: scalar)
            if let directory = asyncSystemFonts.windowsDirectory {
                let load: WindowsFontLoad?
                switch slot {
                case .cjk where WindowsFontSlot.simplifiedChinese(locale):
                    load = .init(slot: .yahei, variants: .yahei(weight), symbols: false, directory: directory)
                case .symbols where !mono, .script where !mono:
                    let symbols = slot == .symbols
                    load = .init(slot: .segoe, variants: .segoe(weight, italic: italic), symbols: symbols,
                                 directory: directory)
                default:
                    load = nil
                }
                if let load {
                    if windowsVisited.insert(load).inserted {
                        changed = asyncSystemFonts.requestWindows(request, load: load) || changed
                    }
                    continue
                }
            }
            let visit: FontFallbackQuery.Slot
            if case .cjk = slot, case .script(let tag) = UnicodeScripts.script(of: scalar) { visit = .script(tag) }
            else { visit = slot }
            let key = FontFallbackQuery(slot: visit, locale: locale, mono: mono, sample: nil)
            guard visited.insert(key).inserted else { continue }
            changed = asyncSystemFonts.request(request) || changed
        }
    }
}

extension Runtime {
    /// Enabled on interactive native hosts. Headless windows, tests and
    /// explicit captures keep synchronous, deterministic system font lookup.
    internal func enableAsyncSystemFallbacks() {
        let wake = liveLane.waker
        textSystem.setAsyncFallbackWaker { [weak wake] in wake?.notify() }
        if textSystem.systemFontsAllowed { SystemFontPrewarm.prewarm() }
    }
}
