import Foundation
import Rune

/// OpenCode provider marks. The opt-in OpenCodeSlimWebIcons trait keeps
/// sixteen common marks inline and loads the rest from a runtime JSON pack.
public enum OpenCodeProviderIcons {
    public static let fallback: SVGIcon = synthetic
    public static let ids: [String] = allData.map(\.name)
    public static let all: [SVGIcon] = allData.map(\.svgIcon)

    private static let registry = IconPack.Registry(IconPack.Table())

    public static func data(named name: String) -> OpenCodeIconData? {
        inlineData(name) ?? registry.snapshot.icons[name]
    }

    public static func byName(_ name: String) -> SVGIcon? { data(named: name)?.svgIcon }
    public static func providerData(for id: String) -> OpenCodeIconData? { data(named: id) }
    public static func named(_ id: String) -> SVGIcon? { byName(id) }
    public static func hasRegisteredPack() -> Bool { !registry.snapshot.icons.isEmpty }

    /// Accepts a JSON object keyed by provider ID. Each value is an icon
    /// with a positive view size and an SVG body, or an alias string.
    /// Previously installed IDs are never replaced. Returns the number added.
    @discardableResult
    public static func registerProviderIconsJSON(_ json: String) throws -> Int {
        try register(json, into: registry)
    }

    static func register(_ json: String, into registry: IconPack.Registry<IconPack.Table>) throws -> Int {
        var input = try IconPackJSON(json, kind: "Provider")
        var definitions: [String: OpenCodeIconData] = [:]
        var links: [String: String] = [:]
        try input.object { scanner, name in
            try IconPack.name(name, "Provider icon id")
            // The last occurrence wins, even if it changes the entry kind.
            if scanner.atString {
                let target = try scanner.string()
                try IconPack.name(target, "Provider alias target")
                links[name] = target
                definitions.removeValue(forKey: name)
            } else {
                definitions[name] = try scanner.icon(name)
                links.removeValue(forKey: name)
            }
        }
        try input.finish()

        return try registry.register { table in
            let count = table.icons.count
            for (name, icon) in definitions where inlineData(name) == nil && table.icons[name] == nil {
                try table.insert(icon)
            }
            // Resolve every chain before inserting any aliases. Otherwise a
            // previously visited part of a long chain could evade the depth cap.
            var pending: [OpenCodeIconData] = []
            for (name, target) in links {
                var next = target
                var seen: Set<String> = [name]
                var resolved: OpenCodeIconData?
                for _ in 0..<IconPack.maxAliasDepth {
                    guard seen.insert(next).inserted else {
                        throw IconPackError("Provider \(name) has a cyclic alias involving \(next)")
                    }
                    if let root = inlineData(next) ?? table.icons[next] {
                        resolved = root
                        break
                    }
                    guard let descendant = links[next] else {
                        throw IconPackError("Provider \(name) aliases unknown icon \(next)")
                    }
                    next = descendant
                }
                guard let root = resolved else {
                    throw IconPackError("Provider \(name) exceeds the alias chain limit")
                }
                if inlineData(name) == nil, table.icons[name] == nil {
                    guard pending.count < IconPack.maxIcons - table.icons.count else {
                        throw IconPackError("Provider registry exceeds \(IconPack.maxIcons) dynamic icons")
                    }
                    pending.append(OpenCodeIconData(name, sharingMark: root))
                }
            }
            for alias in pending { try table.insert(alias, alias: true) }
            return table.icons.count - count
        }
    }

    #if !OpenCodeSlimWebIcons
    /// Export only the marks omitted in a slim build, sharing duplicate
    /// artwork with the same aliases as the original provider catalog.
    public static func exportExtraJSON() -> String {
        var extra: [String: Entry] = [:]
        for icon in allData where !coreNames.contains(icon.name) {
            extra[icon.name] = aliases[icon.name].map(Entry.alias) ?? .definition(.init(icon))
        }
        return IconPack.export(extra)
    }

    private enum Entry: Encodable {
        case definition(IconPack.Definition)
        case alias(String)

        func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case let .alias(target): try value.encode(target)
            case let .definition(icon): try value.encode(icon)
            }
        }
    }
    #endif
}
