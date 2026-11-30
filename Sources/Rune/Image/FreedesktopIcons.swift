import Foundation

// MARK: - Freedesktop Icon Theme Lookup & Bounded LRU Cache (`crates/rune-image/src/freedesktop.rs`)

/// Freedesktop Icon Theme Specification lookup, desktop theme detection, and bounded theme index
/// caching (`themed_icon_rgba`, `ImageCache.themedIcon`, `#1979`).
public enum FreedesktopIconTheme: Sendable {
    public static let maxCachedThemes: Int = 64
    public static let maxCacheBytes: Int = 4 * 1024 * 1024
    public static let maxChainLength: Int = 64
    public static let maxTextFileBytes: UInt64 = 2 * 1024 * 1024
    public static let maxIconFileBytes: UInt64 = 16 * 1024 * 1024
    public static let maxIconSide: UInt32 = 1024

    public enum DirType: String, Sendable, Equatable, Hashable {
        case fixed = "Fixed"
        case scalable = "Scalable"
        case threshold = "Threshold"
    }

    public struct ThemeDir: Sendable, Equatable, Hashable {
        public var relPath: String
        public var size: UInt32
        public var scale: UInt32
        public var dirType: DirType
        public var minSize: UInt32
        public var maxSize: UInt32
        public var threshold: UInt32
        public var context: String?

        public init(
            relPath: String,
            size: UInt32,
            scale: UInt32 = 1,
            dirType: DirType = .threshold,
            minSize: UInt32? = nil,
            maxSize: UInt32? = nil,
            threshold: UInt32 = 2,
            context: String? = nil
        ) {
            self.relPath = relPath
            self.size = size
            self.scale = max(1, scale)
            self.dirType = dirType
            let minS = minSize ?? size
            self.minSize = minS
            self.maxSize = max(maxSize ?? size, minS)
            self.threshold = threshold
            self.context = context
        }

        /// Freedesktop Icon Theme Specification `DirectoryMatchesSize`.
        public func matchesSize(_ targetSize: UInt32, scale targetScale: UInt32) -> Bool {
            guard scale == targetScale else { return false }
            switch dirType {
            case .fixed:
                return size == targetSize
            case .scalable:
                return minSize <= targetSize && targetSize <= maxSize
            case .threshold:
                let lo = size > threshold ? (size - threshold) : 0
                let (hi, ov) = size.addingReportingOverflow(threshold)
                return targetSize >= lo && targetSize <= (ov ? UInt32.max : hi)
            }
        }

        /// Freedesktop Icon Theme Specification `DirectorySizeDistance`.
        public func sizeDistance(_ targetSize: UInt32, scale targetScale: UInt32) -> UInt32 {
            let target = targetSize.saturatingMul(targetScale)
            func rangeDist(_ lo: UInt32, _ hi: UInt32) -> UInt32 {
                if target < lo { return lo - target }
                if target > hi { return target - hi }
                return 0
            }
            switch dirType {
            case .fixed:
                let eff = size.saturatingMul(scale)
                return eff >= target ? (eff - target) : (target - eff)
            case .scalable:
                return rangeDist(minSize.saturatingMul(scale), maxSize.saturatingMul(scale))
            case .threshold:
                let lo = (size > threshold ? size - threshold : 0).saturatingMul(scale)
                let hi = size.saturatingAdd(threshold).saturatingMul(scale)
                return rangeDist(lo, hi)
            }
        }

        /// Whether this directory's largest effective size covers `size * scale` without upscaling.
        public func covers(_ targetSize: UInt32, scale targetScale: UInt32) -> Bool {
            let upper: UInt32
            switch dirType {
            case .fixed: upper = size
            case .scalable: upper = maxSize
            case .threshold: upper = size.saturatingAdd(threshold)
            }
            return upper.saturatingMul(scale) >= targetSize.saturatingMul(targetScale)
        }

        internal var approxBytes: Int {
            64 + relPath.utf8.count + (context?.utf8.count ?? 0)
        }
    }

    public struct ThemeIndex: Sendable, Equatable {
        public var inherits: [String]
        public var directories: [ThemeDir]
        public var themeRoots: [URL]
        public var approxBytes: Int

        public init(inherits: [String] = [], directories: [ThemeDir] = [], themeRoots: [URL] = []) {
            self.inherits = inherits
            self.directories = directories
            self.themeRoots = themeRoots
            self.approxBytes = 0
            self.recomputeBytes()
        }

        public mutating func recomputeBytes() {
            let inh = inherits.reduce(0) { $0 + 24 + $1.utf8.count }
            let dirs = directories.reduce(0) { $0 + $1.approxBytes }
            let roots = themeRoots.reduce(0) { $0 + 24 + $1.path.utf8.count }
            approxBytes = 64 + inh + dirs + roots
        }
    }

    /// Bounded LRU cache of parsed icon-theme indices (`maxEntries` and `maxBytes`).
    /// Filesystem I/O always runs outside the lock.
    public final class ThemeCache: @unchecked Sendable {
        private struct Key: Hashable {
            let theme: String
            let iconDirs: [String]
            var approxBytes: Int {
                48 + theme.utf8.count + iconDirs.reduce(0) { $0 + 24 + $1.utf8.count }
            }
        }

        private struct Entry {
            let index: ThemeIndex
            var lastUsed: UInt64
            let bytes: Int
        }

        private let lock = NSLock()
        private var entries: [Key: Entry] = [:]
        private var totalBytesStorage: Int = 0
        private var tick: UInt64 = 0
        public let maxEntries: Int
        public let maxBytes: Int

        public init(maxEntries: Int = FreedesktopIconTheme.maxCachedThemes, maxBytes: Int = FreedesktopIconTheme.maxCacheBytes) {
            self.maxEntries = maxEntries
            self.maxBytes = maxBytes
        }

        public var count: Int { lock.withLock { entries.count } }
        public var totalBytes: Int { lock.withLock { totalBytesStorage } }

        public func contains(theme: String, iconDirs: [URL]) -> Bool {
            let key = Key(theme: theme, iconDirs: iconDirs.map(\.path))
            return lock.withLock { entries[key] != nil }
        }

        public func getOrLoad(theme: String, iconDirs: [URL]) -> ThemeIndex {
            let key = Key(theme: theme, iconDirs: iconDirs.map(\.path))
            if let hit = lock.withLock({ () -> ThemeIndex? in
                tick &+= 1
                guard var entry = entries[key] else { return nil }
                entry.lastUsed = tick
                entries[key] = entry
                return entry.index
            }) {
                return hit
            }

            let loaded = FreedesktopIconTheme.loadThemeIndex(theme: theme, iconDirs: iconDirs)
            let entryBytes = key.approxBytes + loaded.approxBytes

            return lock.withLock {
                tick &+= 1
                if var existing = entries[key] {
                    existing.lastUsed = tick
                    entries[key] = existing
                    return existing.index
                }
                if maxEntries == 0 || entryBytes > maxBytes {
                    return loaded
                }
                while entries.count >= maxEntries || totalBytesStorage + entryBytes > maxBytes {
                    guard let evictKey = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else { break }
                    if let removed = entries.removeValue(forKey: evictKey) {
                        totalBytesStorage = max(0, totalBytesStorage - removed.bytes)
                    }
                }
                totalBytesStorage += entryBytes
                entries[key] = Entry(index: loaded, lastUsed: tick, bytes: entryBytes)
                return loaded
            }
        }
    }

    public static let globalCache = ThemeCache()

    /// Computes `(nominalPx, scaleInt, rasterPx)` matching `freedesktop::themed_icon_dims`.
    public static func dims(sizePt: Float, scale: Float) -> (nominalPx: UInt32, scaleInt: UInt32, rasterPx: UInt32) {
        let nominal = sizePt.rounded(.up)
        let nominalPx: UInt32 = nominal.isFinite ? UInt32(min(max(nominal, 1.0), 1024.0)) : 1
        let s = scale.rounded(.up)
        let scaleInt: UInt32 = s.isFinite ? UInt32(min(max(s, 1.0), 8.0)) : 1
        let rawRaster = (sizePt * scale).rounded(.up)
        let rasterPx: UInt32 = rawRaster.isFinite ? UInt32(min(max(rawRaster, 1.0), 1024.0)) : 1
        return (nominalPx, scaleInt, rasterPx)
    }

    public static func isSafeThemeName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.contains("\0") && name != "." && name != ".."
    }

    public static func isSafeRelSubdir(_ rel: String) -> Bool {
        if rel.isEmpty || rel.contains("\0") || rel.contains("\\") || rel.hasPrefix("/") {
            return false
        }
        let comps = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard !comps.isEmpty else { return false }
        for c in comps {
            if c.isEmpty || c == "." || c == ".." { return false }
        }
        return true
    }

    /// Parses a Freedesktop `index.theme` document into `ThemeIndex`.
    public static func parseIndexTheme(_ text: String) -> ThemeIndex {
        struct RawDir {
            var size: UInt32?
            var scale: UInt32?
            var dirType: DirType?
            var minSize: UInt32?
            var maxSize: UInt32?
            var threshold: UInt32?
            var context: String?
        }

        var currentGroup: String?
        var inherits: [String] = []
        var dirOrder: [String] = []
        var dirSeen: Set<String> = []
        var rawDirs: [String: RawDir] = [:]

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") && line.count >= 2 {
                currentGroup = String(line.dropFirst().dropLast())
                continue
            }
            guard let group = currentGroup, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if group == "Icon Theme" {
                switch key {
                case "Inherits":
                    for item in val.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where isSafeThemeName(item) {
                        inherits.append(item)
                    }
                case "Directories", "ScaledDirectories":
                    for rawItem in val.split(separator: ",") {
                        var item = rawItem.trimmingCharacters(in: .whitespaces)
                        while item.hasSuffix("/") { item.removeLast() }
                        if isSafeRelSubdir(item) && dirSeen.insert(item).inserted {
                            dirOrder.append(item)
                        }
                    }
                default:
                    break
                }
            } else {
                var entry = rawDirs[group] ?? RawDir()
                switch key {
                case "Size":
                    if let n = UInt32(val), n > 0 { entry.size = n }
                case "Scale":
                    if let n = UInt32(val), n > 0 { entry.scale = n }
                case "Type":
                    entry.dirType = DirType(rawValue: val)
                case "MinSize":
                    if let n = UInt32(val), n > 0 { entry.minSize = n }
                case "MaxSize":
                    if let n = UInt32(val), n > 0 { entry.maxSize = n }
                case "Threshold":
                    if let n = UInt32(val) { entry.threshold = n }
                case "Context":
                    if !val.isEmpty { entry.context = val }
                default:
                    break
                }
                rawDirs[group] = entry
            }
        }

        var directories: [ThemeDir] = []
        directories.reserveCapacity(dirOrder.count)
        for rel in dirOrder {
            guard let raw = rawDirs.removeValue(forKey: rel), let size = raw.size else { continue }
            directories.append(ThemeDir(
                relPath: rel,
                size: size,
                scale: max(1, raw.scale ?? 1),
                dirType: raw.dirType ?? .threshold,
                minSize: raw.minSize ?? size,
                maxSize: max(raw.maxSize ?? size, raw.minSize ?? size),
                threshold: raw.threshold ?? 2,
                context: raw.context
            ))
        }
        return ThemeIndex(inherits: inherits, directories: directories, themeRoots: [])
    }

    public static func loadThemeIndex(theme: String, iconDirs: [URL]) -> ThemeIndex {
        guard isSafeThemeName(theme) else { return ThemeIndex() }
        let fm = FileManager.default
        let themeRoots = iconDirs
            .map { $0.appendingPathComponent(theme, isDirectory: true) }
            .filter { url in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
        guard !themeRoots.isEmpty else { return ThemeIndex() }
        for root in themeRoots {
            if let text = readBoundedText(root.appendingPathComponent("index.theme")) {
                var idx = parseIndexTheme(text)
                idx.themeRoots = themeRoots
                idx.recomputeBytes()
                return idx
            }
        }
        return synthesizeThemeIndex(themeRoots: themeRoots)
    }

    private static func synthesizeThemeIndex(themeRoots: [URL]) -> ThemeIndex {
        let fm = FileManager.default
        var seen: Set<String> = []
        var dirs: [ThemeDir] = []
        for root in themeRoots {
            guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for path in children {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let label = path.lastPathComponent
                guard let parsed = parseDirLabel(label) else { continue }
                func push(_ rel: String) {
                    if isSafeRelSubdir(rel) && seen.insert(rel).inserted {
                        dirs.append(ThemeDir(
                            relPath: rel,
                            size: parsed.size,
                            scale: parsed.scale,
                            dirType: parsed.type,
                            minSize: parsed.minSize,
                            maxSize: parsed.maxSize,
                            threshold: 0,
                            context: nil
                        ))
                    }
                }
                var foundSub = false
                if let subs = try? fm.contentsOfDirectory(at: path, includingPropertiesForKeys: [.isDirectoryKey]) {
                    for sub in subs {
                        var subIsDir: ObjCBool = false
                        if fm.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue {
                            foundSub = true
                            push("\(label)/\(sub.lastPathComponent)")
                        }
                    }
                }
                if !foundSub { push(label) }
            }
        }
        dirs.sort { a, b in
            let ra = a.dirType == .scalable ? 1 : 0
            let rb = b.dirType == .scalable ? 1 : 0
            if ra != rb { return ra < rb }
            let sa = a.size.saturatingMul(a.scale)
            let sb = b.size.saturatingMul(b.scale)
            if sa != sb { return sa < sb }
            return a.relPath < b.relPath
        }
        return ThemeIndex(inherits: [], directories: dirs, themeRoots: themeRoots)
    }

    private static func parseDirLabel(_ label: String) -> (type: DirType, size: UInt32, scale: UInt32, minSize: UInt32, maxSize: UInt32)? {
        if label == "scalable" {
            return (.scalable, 128, 1, 128, 1024)
        }
        let parts = label.split(separator: "@", maxSplits: 1)
        let dimsStr = String(parts[0])
        let scaleStr = parts.count > 1 ? String(parts[1]) : "1"
        guard let scale = UInt32(scaleStr), scale > 0 else { return nil }
        let wh = dimsStr.split(separator: "x", maxSplits: 1)
        guard wh.count == 2, let w = UInt32(wh[0]), w > 0, let h = UInt32(wh[1]), h > 0 else { return nil }
        return (.fixed, w, scale, w, w)
    }

    /// Breadth-first `Inherits` chain starting at `startTheme`, ending at `hicolor` once.
    public static func themeChain(
        startTheme: String,
        iconDirs: [URL],
        cache: ThemeCache = globalCache
    ) -> [(name: String, index: ThemeIndex)] {
        var queue: [String] = []
        var qHead = 0
        var visited: Set<String> = []
        var order: [(String, ThemeIndex)] = []
        let deferHicolor = startTheme.lowercased() != "hicolor"
        if isSafeThemeName(startTheme) {
            queue.append(startTheme)
            visited.insert(startTheme)
        }
        while qHead < queue.count {
            if order.count >= maxChainLength { break }
            let name = queue[qHead]
            qHead += 1
            let index = cache.getOrLoad(theme: name, iconDirs: iconDirs)
            for parent in index.inherits {
                if deferHicolor && parent == "hicolor" { continue }
                if visited.insert(parent).inserted {
                    queue.append(parent)
                }
            }
            order.append((name, index))
        }
        if deferHicolor && order.count < maxChainLength && visited.insert("hicolor").inserted {
            order.append(("hicolor", cache.getOrLoad(theme: "hicolor", iconDirs: iconDirs)))
        }
        return order
    }

    public static func detectDesktopThemeFrom(
        configHome: URL?,
        home: URL?,
        currentDesktop: String?
    ) -> String? {
        let configDir = configHome ?? home?.appendingPathComponent(".config", isDirectory: true)
        let preferKDE = currentDesktop?.split(separator: ":").contains {
            $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("KDE") == .orderedSame
        } ?? false

        func readKDE() -> String? {
            guard let cfg = configDir, let text = readBoundedText(cfg.appendingPathComponent("kdeglobals")) else { return nil }
            return parseINIKey(text, wantedGroup: "Icons", wantedKey: "Theme")
        }
        func readGTK() -> String? {
            if let cfg = configDir {
                for rel in ["gtk-4.0/settings.ini", "gtk-3.0/settings.ini"] {
                    if let text = readBoundedText(cfg.appendingPathComponent(rel)),
                       let theme = parseINIKey(text, wantedGroup: "Settings", wantedKey: "gtk-icon-theme-name") {
                        return theme
                    }
                }
            }
            if let home, let text = readBoundedText(home.appendingPathComponent(".gtkrc-2.0")) {
                return parseINIKey(text, wantedGroup: nil, wantedKey: "gtk-icon-theme-name")
            }
            return nil
        }
        return preferKDE ? (readKDE() ?? readGTK()) : (readGTK() ?? readKDE())
    }

    public static func detectDesktopTheme() -> String? {
        let env = ProcessInfo.processInfo.environment
        let configHome = env["XDG_CONFIG_HOME"].flatMap { !$0.isEmpty && $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        let home = env["HOME"].flatMap { !$0.isEmpty ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        let desktop = env["XDG_CURRENT_DESKTOP"]
        return detectDesktopThemeFrom(configHome: configHome, home: home, currentDesktop: desktop)
    }

    public static func dataDirs() -> [URL] {
        let env = ProcessInfo.processInfo.environment
        let home = env["HOME"].flatMap { !$0.isEmpty ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        let xdgHome = env["XDG_DATA_HOME"].flatMap { !$0.isEmpty && $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? home?.appendingPathComponent(".local/share", isDirectory: true)
        let systemRaw = env["XDG_DATA_DIRS"].flatMap { !$0.isEmpty ? $0 : nil } ?? "/usr/local/share:/usr/share"
        var dirs: [URL] = []
        if let xdgHome { dirs.append(xdgHome) }
        for part in systemRaw.split(separator: ":") where !part.isEmpty {
            dirs.append(URL(fileURLWithPath: String(part), isDirectory: true))
        }
        return dirs
    }

    public static func iconDirs(from dataDirs: [URL], home: URL?) -> [URL] {
        var out: [URL] = []
        if let home { out.append(home.appendingPathComponent(".icons", isDirectory: true)) }
        out.append(contentsOf: dataDirs.map { $0.appendingPathComponent("icons", isDirectory: true) })
        return out
    }

    public static func pixmapDirs(from dataDirs: [URL]) -> [URL] {
        dataDirs.map { $0.appendingPathComponent("pixmaps", isDirectory: true) }
    }

    /// Extracts the `Icon=` key from the `[Desktop Entry]` group of a `.desktop` file.
    public static func iconName(inDesktopEntry entry: String) -> String? {
        var group = ""
        for rawLine in entry.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") { group = line; continue }
            guard group == "[Desktop Entry]", let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            if key == "Icon" {
                let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    /// Resolves the first matching icon file from `names` across `iconDirs` and `pixmapDirs`.
    public static func findIconInDirs(
        names: [String],
        theme: String?,
        size: UInt32,
        scale: UInt32,
        iconDirs: [URL],
        pixmapDirs: [URL],
        cache: ThemeCache = globalCache
    ) -> URL? {
        let detected = theme == nil ? detectDesktopTheme() : nil
        let start = theme?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? detected ?? "Adwaita"
        let chain = themeChain(startTheme: start, iconDirs: iconDirs, cache: cache)
        let effScale = max(1, scale)
        let fm = FileManager.default

        for raw in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("/") {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: trimmed, isDirectory: &isDir), !isDir.boolValue {
                    return URL(fileURLWithPath: trimmed)
                }
                continue
            }
            let stem = stripIconExtension(trimmed)
            guard isSafeThemeName(stem) else { continue }
            for (_, index) in chain {
                if let found = lookupInTheme(index: index, stem: stem, size: size, scale: effScale) {
                    return found
                }
            }
            for dir in pixmapDirs {
                for ext in ["png", "svg"] {
                    let cand = dir.appendingPathComponent("\(stem).\(ext)")
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: cand.path, isDirectory: &isDir), !isDir.boolValue {
                        return cand
                    }
                }
            }
        }
        return nil
    }

    /// Rasterizes the best matching Linux freedesktop themed icon, returning straight-alpha sRGB RGBA8.
    /// Returns `nil` when no matching icon exists (and on non-Linux platforms).
    public static func themedIconRGBA(
        names: [String],
        theme: String? = nil,
        px: UInt32,
        scale: UInt32 = 1
    ) throws -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        guard px >= 1 && px <= 1024 else {
            throw ImageLoadError("themed icon size must be 1..=1024 pixels")
        }
        guard scale >= 1 else {
            throw ImageLoadError("themed icon scale must be at least 1")
        }
        #if os(Linux)
        let dirs = dataDirs()
        let env = ProcessInfo.processInfo.environment
        let home = env["HOME"].flatMap { !$0.isEmpty ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        return try themedIconRGBAIn(names: names, theme: theme, px: px, scale: scale, dataDirs: dirs, home: home)
        #else
        _ = (names, theme)
        return nil
        #endif
    }

    /// Testable entry point accepting injected `dataDirs` and `home` on any platform.
    public static func themedIconRGBAIn(
        names: [String],
        theme: String?,
        px: UInt32,
        scale: UInt32,
        dataDirs: [URL],
        home: URL? = nil,
        cache: ThemeCache = globalCache
    ) throws -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        guard px >= 1 && px <= 1024 else {
            throw ImageLoadError("themed icon size must be 1..=1024 pixels")
        }
        guard scale >= 1 else {
            throw ImageLoadError("themed icon scale must be at least 1")
        }
        let iconDirs = self.iconDirs(from: dataDirs, home: home)
        let pixmapDirs = self.pixmapDirs(from: dataDirs)
        guard let file = findIconInDirs(names: names, theme: theme, size: px, scale: scale, iconDirs: iconDirs, pixmapDirs: pixmapDirs, cache: cache) else {
            return nil
        }
        let rasterPx = min(max(px.saturatingMul(scale), 1), 1024)
        let decoded = try decodeIconFile(file, rasterPx: rasterPx)
        return (decoded.width, decoded.height, decoded.rgba)
    }

    internal static func decodeThemedIconIn(
        names: [String],
        theme: String?,
        nominalPx: UInt32,
        scale: UInt32,
        rasterPx: UInt32,
        dataDirs: [URL],
        home: URL? = nil,
        cache: ThemeCache = globalCache
    ) -> Result<DecodedImage, DecodeFailure> {
        let iconDirs = self.iconDirs(from: dataDirs, home: home)
        let pixmapDirs = self.pixmapDirs(from: dataDirs)
        guard let file = findIconInDirs(names: names, theme: theme, size: nominalPx, scale: scale, iconDirs: iconDirs, pixmapDirs: pixmapDirs, cache: cache) else {
            let label = names.isEmpty ? "<empty>" : names.joined(separator: ", ")
            return .failure(.notFound("no themed icon for \(label)"))
        }
        do {
            let (w, h, intrinsic, rgba) = try decodeIconFile(file, rasterPx: rasterPx)
            let mips = DecodedImage.generateMipChain(width: w, height: h, rgba: Data(rgba))
            let img = DecodedImage(
                id: file.path,
                width: w,
                height: h,
                mips: mips,
                frames: [AnimatedImageFrame(width: w, height: h, rgba: Data(rgba), durationSeconds: 0)],
                loopCount: 0,
                intrinsicSize: intrinsic
            )
            return .success(img)
        } catch let failure as DecodeFailure {
            return .failure(failure)
        } catch let loadErr as ImageLoadError {
            return .failure(DecodeFailure(loadErr, isNotFound: false))
        } catch {
            return .failure(DecodeFailure(error.localizedDescription, isNotFound: false))
        }
    }

    private static func decodeIconFile(_ file: URL, rasterPx: UInt32) throws -> (width: UInt32, height: UInt32, intrinsic: (Float, Float)?, rgba: [UInt8]) {
        let data = try readBoundedBytes(file, maxBytes: maxIconFileBytes)
        let ext = file.pathExtension.lowercased()
        if ext == "svg" || ext == "svgz" || ImageCache.isSVGContent(data) {
            let (w, h, intrinsic, rgba) = try ImageCache.rasterizeSVGWithIntrinsic(data, targetMaxSide: rasterPx, limits: .new())
            return (w, h, intrinsic, Array(rgba))
        }
        let limits = ImageLimits.new().withMaxSide(maxIconSide).withMaxAlloc(maxIconFileBytes)
        let decoded = try DecodedImage.decode(data: data, id: file.path, maxDimension: Int(maxIconSide), limits: limits)
        guard decoded.width <= maxIconSide && decoded.height <= maxIconSide else {
            throw DecodeFailure("\(file.path) is too large for an icon", isNotFound: false)
        }
        let straight = decoded.frames.first.map { Array($0.rgba) } ?? LinearMipGenerator.straightRGBA(Array(decoded.mips.first?.rgba ?? Data()))
        return (decoded.width, decoded.height, nil, straight)
    }

    private static func lookupInTheme(index: ThemeIndex, stem: String, size: UInt32, scale: UInt32) -> URL? {
        guard !index.themeRoots.isEmpty && !index.directories.isEmpty else { return nil }
        let fm = FileManager.default
        func checkDir(_ dir: ThemeDir) -> URL? {
            for root in index.themeRoots {
                let base = root.appendingPathComponent(dir.relPath, isDirectory: true)
                for ext in ["png", "svg"] {
                    let cand = base.appendingPathComponent("\(stem).\(ext)")
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: cand.path, isDirectory: &isDir), !isDir.boolValue {
                        return cand
                    }
                }
            }
            return nil
        }
        for dir in index.directories where dir.matchesSize(size, scale: scale) {
            if let found = checkDir(dir) { return found }
        }
        let ranked = index.directories.indices.sorted { i, j in
            let a = index.directories[i]
            let b = index.directories[j]
            let da = a.sizeDistance(size, scale: scale)
            let db = b.sizeDistance(size, scale: scale)
            if da != db { return da < db }
            let ca = !a.covers(size, scale: scale)
            let cb = !b.covers(size, scale: scale)
            if ca != cb { return !ca }
            let sa = a.scale != scale
            let sb = b.scale != scale
            if sa != sb { return !sa }
            return i < j
        }
        for i in ranked {
            if let found = checkDir(index.directories[i]) { return found }
        }
        return nil
    }

    private static func stripIconExtension(_ name: String) -> String {
        let lower = name.lowercased()
        for ext in [".png", ".svg", ".xpm"] where lower.hasSuffix(ext) && name.count > ext.count {
            return String(name.dropLast(ext.count))
        }
        return name
    }

    private static func parseINIKey(_ text: String, wantedGroup: String?, wantedKey: String) -> String? {
        var group = ""
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") && line.count >= 2 {
                group = String(line.dropFirst().dropLast())
                continue
            }
            if let wantedGroup, group != wantedGroup { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard k == wantedKey else { continue }
            var v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if v.count >= 2 && ((v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'"))) {
                v = String(v.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            }
            if isSafeThemeName(v) { return v }
        }
        return nil
    }

    private static func readBoundedBytes(_ url: URL, maxBytes: UInt64) throws -> Data {
        let fm = FileManager.default
        let resolved = url.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolved.path) else {
            throw DecodeFailure.notFound("\(url.path): file not found")
        }
        let attrs = try fm.attributesOfItem(atPath: resolved.path)
        guard let fileType = attrs[.type] as? FileAttributeType, fileType == .typeRegular else {
            throw DecodeFailure("\(url.path): not a regular file", isNotFound: false)
        }
        if let fileSize = (attrs[.size] as? NSNumber)?.uint64Value, fileSize > maxBytes {
            throw DecodeFailure("\(url.path) is too large for an icon", isNotFound: false)
        }
        let data = try Data(contentsOf: resolved)
        if UInt64(data.count) > maxBytes {
            throw DecodeFailure("\(url.path) is too large for an icon", isNotFound: false)
        }
        return data
    }

    private static func readBoundedText(_ url: URL) -> String? {
        guard let data = try? readBoundedBytes(url, maxBytes: maxTextFileBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private extension UInt32 {
    func saturatingAdd(_ other: UInt32) -> UInt32 {
        let (v, ov) = addingReportingOverflow(other)
        return ov ? UInt32.max : v
    }

    func saturatingMul(_ other: UInt32) -> UInt32 {
        let (v, ov) = multipliedReportingOverflow(by: other)
        return ov ? UInt32.max : v
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
