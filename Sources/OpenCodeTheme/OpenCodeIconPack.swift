import Foundation
import Rune

/// Malformed JSON, invalid icon artwork, unresolved references or a full registry.
public struct IconPackError: Error, LocalizedError, Equatable, CustomStringConvertible {
    public let description: String
    public var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}

/// Limits match the Rust theme's registration contract on both native and wasm32.
enum IconPack {
    static let maxBytes = 2 * 1_024 * 1_024
    static let maxName = 128
    static let maxBody = 64 * 1_024
    static let maxIcons = 1_024
    static let maxMappings = 2_048
    static let maxAliasDepth = 64
    // Two borrowed strings and a padded Float in Rune's ABI. Shared bodies
    // are charged only to the definition that owns them.
    static let recordBytes = 5 * MemoryLayout<UInt>.size

    static func name(_ text: String, _ kind: String) throws {
        guard !text.isEmpty && text.utf8.count <= maxName else {
            throw IconPackError("\(kind) must contain 1 to \(maxName) UTF-8 bytes")
        }
    }

    #if !OpenCodeSlimWebIcons
    static func export<T: Encodable>(_ catalog: T) -> String {
        // Only the generated finite tables are exported. A failed encoding
        // means a malformed source catalog escaped generation.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return String(decoding: try encoder.encode(catalog), as: UTF8.self)
        } catch {
            preconditionFailure("Invalid bundled icon catalog. \(error)")
        }
    }
    #endif

    struct Definition: Encodable {
        var view: Float
        var body: String

        init(_ icon: OpenCodeIconData) {
            view = icon.viewBox
            body = icon.body
        }
    }

    /// Each pack validates in a temporary copy. Publishing after the last
    /// reference resolves makes a failed registration invisible to readers.
    struct Table {
        private(set) var icons: [String: OpenCodeIconData] = [:]
        private(set) var bytes = 0

        mutating func insert(_ icon: OpenCodeIconData, alias: Bool = false) throws {
            guard icons.count < maxIcons else {
                throw IconPackError("Icon registry exceeds \(maxIcons) dynamic icons")
            }
            let charge = recordBytes + icon.name.utf8.count + (alias ? 0 : icon.body.utf8.count)
            guard bytes + charge <= maxBytes else {
                throw IconPackError("Icon registry exceeds \(maxBytes) dynamic bytes")
            }
            icons[icon.name] = icon
            bytes += charge
        }
    }

    final class Registry<State>: @unchecked Sendable {
        private let lock = NSLock()
        private var current: State

        init(_ state: State) { current = state }

        var snapshot: State { lock.withLock { current } }

        func register(_ update: (inout State) throws -> Int) throws -> Int {
            try lock.withLock {
                var next = current
                let added = try update(&next)
                current = next
                return added
            }
        }
    }
}

extension OpenCodeIconData {
    /// Generated marks keep Swift's path and stroke fields as well as the
    /// original SVG. Derive paths lazily from the one compiled body string.
    init(mark name: String, view: Float, stroke: Float?, body: String, paths: [String]? = nil) {
        var svg = SVGIcon(name: name, view: view, body: body)
        svg.paths = paths ?? body.components(separatedBy: " d=\"").dropFirst().map {
            String($0.prefix { $0 != "\"" })
        }
        svg.strokeWidth = stroke
        self.init(name: name, viewBox: view, body: body, svgIcon: svg)
    }

    init(_ name: String, sharingMark target: OpenCodeIconData) {
        self.init(mark: name, view: target.viewBox, stroke: target.svgIcon.strokeWidth,
                  body: target.body, paths: target.svgIcon.paths)
    }
}
