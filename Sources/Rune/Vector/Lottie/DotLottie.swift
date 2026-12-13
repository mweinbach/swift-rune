// rune-core/src/vector/lottie/dotlottie.rs
import Foundation

public enum DotLottieVersion: Sendable, Hashable { case v1, v2 }

public struct DotLottieAnimationInfo: Sendable, Equatable {
    public let id: String
    public let name: String?
    public let speed: Double?
    public let loopAnimation: Bool?
    public let direction: Int8?
    public let initialTheme: String?
    public let themes: [String]
}

public struct DotLottieManifest: Sendable, Equatable {
    public let version: DotLottieVersion
    public let generator, author, initialAnimation, initialStateMachine: String?
    public let animations: [DotLottieAnimationInfo]
    public let themes, stateMachines: [String]

    public var defaultAnimationId: String? {
        if let initialAnimation, animation(initialAnimation) != nil { return initialAnimation }
        return animations.first?.id
    }
    public func animation(_ id: String) -> DotLottieAnimationInfo? { animations.first { $0.id == id } }

    fileprivate static func validId(_ id: String) throws -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256, trimmed != ".", trimmed != "..",
              !trimmed.utf8.contains(where: { $0 < 32 || $0 == 127 || $0 == 47 || $0 == 92 || $0 == 58 }) else {
            throw LottieError.archivePathTraversal("unsafe animation id in .lottie archive: \(id.debugDescription)")
        }
        return trimmed
    }

    private static func ids(_ value: LottieJSON?, objects: Bool = true) -> [String] {
        (value?.array ?? []).compactMap { item in
            if let s = item.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
            return objects ? item.object?.trimmed("id") : nil
        }
    }

    fileprivate init(_ bytes: [UInt8], _ entries: LottieZIP, _ limits: DotLottieLimits) throws {
        var bounds = limits.lottie
        bounds.maxBytes = limits.maxManifestBytes
        bounds.maxJsonDepth = 32
        bounds.maxJsonValues = 32_768
        let value: LottieJSON
        do { value = try LottieJSON.parse(bytes, limits: bounds) }
        catch { throw LottieError.invalidManifest(String(describing: error)) }
        guard let root = value.object else { throw LottieError.invalidManifest("manifest.json root must be an object") }
        guard let list = root["animations"]?.array else {
            throw LottieError.invalidManifest("manifest.json missing `animations` array")
        }
        guard !list.isEmpty else { throw LottieError.invalidManifest("manifest.json `animations` array is empty") }
        guard list.count <= limits.maxEntries else {
            throw LottieError.archiveEntryLimitExceeded(count: list.count, max: limits.maxEntries)
        }
        var seen: Set<String> = []
        animations = try list.map { entry in
            guard let o = entry.object else { throw LottieError.invalidManifest("animation entry must be an object") }
            guard let raw = o["id"]?.string else { throw LottieError.invalidManifest("animation entry missing string `id`") }
            let id = try Self.validId(raw)
            guard seen.insert(id).inserted else { throw LottieError.invalidManifest("duplicate animation id in manifest.json: \(id)") }
            let speed = o["speed"]?.double.flatMap { $0 > 0 ? $0 : nil }
            let direction = o["direction"]?.int.flatMap { $0 == 1 || $0 == -1 ? Int8($0) : nil }
            return DotLottieAnimationInfo(id: id, name: o.trimmed("name"), speed: speed, loopAnimation: o["loop"]?.bool,
                                          direction: direction, initialTheme: o.trimmed("initialTheme"),
                                          themes: Self.ids(o["themes"], objects: false))
        }
        let initial = root["initial"]?.object
        initialAnimation = try initial?["animation"]?.string.map(Self.validId)
        initialStateMachine = initial?.trimmed("stateMachine")
        themes = Self.ids(root["themes"])
        stateMachines = Self.ids(root["stateMachines"])
        let v2 = root.trimmed("version")?.hasPrefix("2") == true || (root["version"]?.double ?? 0) >= 2
        version = v2 || initial != nil || entries.order.contains { $0.hasPrefix("a/") } ? .v2 : .v1
        generator = root.trimmed("generator")
        author = root.trimmed("author")
    }
}

public struct DotLottieArchive: Sendable {
    public let manifest: DotLottieManifest
    private let entries: LottieZIP
    private let limits: DotLottieLimits

    public static func open(_ bytes: [UInt8], limits: DotLottieLimits = .init()) throws -> Self {
        let entries = try LottieZIP(bytes, limits)
        guard let doc = entries.files["manifest.json"] else {
            throw LottieError.invalidManifest("missing manifest.json in .lottie archive")
        }
        guard doc.count <= limits.maxManifestBytes else {
            throw LottieError.archiveSizeLimitExceeded(bytes: doc.count, max: limits.maxManifestBytes)
        }
        return try Self(manifest: DotLottieManifest(doc, entries, limits), entries: entries, limits: limits)
    }

    public var version: DotLottieVersion { manifest.version }
    public var animationIds: [String] { manifest.animations.map(\.id) }
    public var defaultAnimationId: String? { manifest.defaultAnimationId }
    public var totalDecompressedBytes: Int { entries.total }
    public var entryNames: [String] { entries.order }
    public var imagePaths: [String] { entries.order.filter { $0.hasPrefix("i/") || $0.hasPrefix("images/") } }

    public func animationJson(_ id: String) throws -> [UInt8] {
        let clean = try DotLottieManifest.validId(id)
        for prefix in version == .v2 ? ["a/", "animations/"] : ["animations/", "a/"] {
            if let bytes = entries.files[prefix + clean + ".json"] { return bytes }
        }
        throw LottieError.animationNotFound(clean)
    }

    public func imageBytes(_ path: String) throws -> [UInt8]? {
        let clean = try lottieRelativePath(path)
        if let bytes = entries.files[clean] { return bytes }
        let name = clean.split(separator: "/").last.map(String.init) ?? clean
        for prefix in version == .v2 ? ["i/", "images/"] : ["images/", "i/"] {
            if let bytes = entries.files[prefix + name] { return bytes }
        }
        return nil
    }

    public func loadDefault(limits: LottieLimits? = nil) throws -> LottieAnimation {
        guard let id = defaultAnimationId else { throw LottieError.invalidManifest("manifest declares no animations") }
        return try loadAnimation(id, limits: limits)
    }

    public func loadAnimation(_ id: String, limits: LottieLimits? = nil,
                              resolver: (LottieImageAsset) -> [UInt8]? = { _ in nil }) throws -> LottieAnimation {
        let bytes = try animationJson(id)
        return try LottieLowering(limits ?? self.limits.lottie).parse(bytes, archive: self.limits) { image in
            if let relative = image.relativePath, let data = try? imageBytes(relative) { return data }
            if !image.path.isEmpty, let data = try? imageBytes(image.path) { return data }
            return resolver(image)
        }
    }
}

public func isDotLottieBytes(_ bytes: [UInt8]) -> Bool { LottieAnimation.isDotLottieBytes(bytes) }

extension LottieAnimation {
    public static func isDotLottieBytes(_ bytes: [UInt8]) -> Bool {
        bytes.starts(with: [80, 75, 3, 4]) || bytes.starts(with: [80, 75, 5, 6])
    }

    public static func fromBytes(_ bytes: [UInt8], limits: DotLottieLimits = .init(), animationId: String? = nil,
                                 resolver: (LottieImageAsset) -> [UInt8]? = { _ in nil }) throws -> LottieAnimation {
        if isDotLottieBytes(bytes) {
            let archive = try DotLottieArchive.open(bytes, limits: limits)
            guard let id = animationId ?? archive.defaultAnimationId else {
                throw LottieError.invalidManifest("manifest declares no animations")
            }
            return try archive.loadAnimation(id, resolver: resolver)
        }
        if let animationId {
            throw LottieError.animationNotFound("animation id `\(animationId)` requested, but input is a plain Lottie JSON document")
        }
        return try LottieLowering(limits.lottie).parse(bytes, archive: limits, resolver: resolver)
    }

    public static func fromDotLottie(_ bytes: [UInt8], id: String? = nil,
                                     limits: DotLottieLimits = .init()) throws -> LottieAnimation {
        let archive = try DotLottieArchive.open(bytes, limits: limits)
        if let id { return try archive.loadAnimation(id) }
        return try archive.loadDefault()
    }

    public static func fromJsonWithResolver(_ bytes: [UInt8], limits: LottieLimits = .init(),
                                            resolver: (LottieImageAsset) -> [UInt8]?) throws -> LottieAnimation {
        try LottieLowering(limits).parse(bytes, resolver: resolver)
    }
}
