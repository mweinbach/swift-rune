/// Deterministic fixtures declare every external input before recording.
/// An explicitly empty response list is distinct from an omitted list.
public struct ExternalEffects: Sendable, Equatable {
    public var clockDTSeconds: [Double]?
    public var seed: UInt64?
    public var networkResponses: [SyntheticResponse]?
    public var ipcResponses: [SyntheticResponse]?
    public var assets: [DeclaredAsset]?

    public init(clockDTSeconds: [Double]? = nil, seed: UInt64? = nil, networkResponses: [SyntheticResponse]? = nil,
                ipcResponses: [SyntheticResponse]? = nil, assets: [DeclaredAsset]? = nil) {
        self.clockDTSeconds = clockDTSeconds
        self.seed = seed
        self.networkResponses = networkResponses
        self.ipcResponses = ipcResponses
        self.assets = assets
    }

    public static func pureWithClock(seed: UInt64, clockDTSeconds: [Double]) -> Self {
        .init(clockDTSeconds: clockDTSeconds, seed: seed, networkResponses: [], ipcResponses: [], assets: [])
    }

    public var missing: [MissingEffect] {
        var values: [MissingEffect] = []
        if clockDTSeconds == nil { values.append(.clock) }
        if seed == nil { values.append(.seed) }
        if networkResponses == nil { values.append(.networkResponses) }
        if ipcResponses == nil { values.append(.ipcResponses) }
        if assets == nil { values.append(.assets) }
        return values
    }

    public func provider() throws(ReplayOutcome) -> EffectProvider {
        guard let seed, let networkResponses, let ipcResponses, let assets, clockDTSeconds != nil else {
            throw .missingExternalEffects(missing)
        }
        guard networkResponses.count <= ReplayPlan.maxResponses, ipcResponses.count <= ReplayPlan.maxResponses,
              assets.count <= ReplayPlan.maxAssets else {
            throw .invalidPlan(reason: "Replay effect count exceeds the v1 limit")
        }
        return .init(seed: seed, network: networkResponses, ipc: ipcResponses, assets: assets)
    }
}

public enum MissingEffect: String, Sendable, Equatable {
    case clock, seed
    case networkResponses = "network_responses"
    case ipcResponses = "ipc_responses"
    case assets
}

public struct SyntheticResponse: Sendable, Equatable {
    public var key: String
    public var status: UInt16
    public var body: [UInt8]
    public init(key: String, status: UInt16, body: [UInt8] = []) {
        self.key = key
        self.status = status
        self.body = body
    }
}

public struct DeclaredAsset: Sendable, Equatable {
    public var id: String
    public var blake3Hex: String
    public init(id: String, blake3Hex: String) {
        self.id = id
        self.blake3Hex = blake3Hex
    }
}

public struct UndeclaredEffect: Error, Sendable, Equatable, CustomStringConvertible {
    public let category: String
    public let key: String

    public init(category: String, key: String) {
        self.category = category
        self.key = key
    }

    public var description: String { "Undeclared \(category) effect requested for \(String(reflecting: key))" }
}

public struct EffectProvider: Sendable {
    private struct Responses: Sendable {
        let responses: [SyntheticResponse]
        var used: [Bool]

        init(_ responses: [SyntheticResponse]) {
            self.responses = responses
            used = Array(repeating: false, count: responses.count)
        }

        mutating func take(_ key: String, category: String) throws(UndeclaredEffect) -> SyntheticResponse {
            for (index, response) in responses.enumerated() where !used[index] && response.key.utf8.elementsEqual(key.utf8) {
                used[index] = true
                return response
            }
            throw UndeclaredEffect(category: category, key: key)
        }
    }

    public let seed: UInt64
    public internal(set) var nowSeconds: Double = 0
    private var rng: UInt64
    private var networkTable: Responses
    private var ipcTable: Responses
    private let assets: [DeclaredAsset]

    fileprivate init(seed: UInt64, network: [SyntheticResponse], ipc: [SyntheticResponse], assets: [DeclaredAsset]) {
        self.seed = seed
        rng = seed
        networkTable = Responses(network)
        ipcTable = Responses(ipc)
        self.assets = assets
    }

    /// SplitMix64, matching Rust fixtures bit for bit.
    public mutating func nextUInt64() -> UInt64 {
        rng &+= 0x9E37_79B9_7F4A_7C15
        var z = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func network(_ key: String) throws(UndeclaredEffect) -> SyntheticResponse {
        try networkTable.take(key, category: "network")
    }

    public mutating func ipc(_ key: String) throws(UndeclaredEffect) -> SyntheticResponse {
        try ipcTable.take(key, category: "ipc")
    }

    public func assetDigest(_ id: String) throws(UndeclaredEffect) -> String {
        guard let asset = assets.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else {
            throw UndeclaredEffect(category: "asset", key: id)
        }
        return asset.blake3Hex
    }
}

/// Application-defined fixture parameters retain the exact spelling of each
/// JSON key. Iteration uses the same UTF-8 order as the serialized plan.
public struct ReplayObject: Sendable, Equatable, ExpressibleByDictionaryLiteral, Sequence {
    private var fields: [TextUTF8Key: ReplayValue] = [:]

    public init(_ dictionary: [String: ReplayValue] = [:]) {
        for (key, value) in dictionary { self[key] = value }
    }

    public init(dictionaryLiteral elements: (String, ReplayValue)...) {
        for (key, value) in elements { self[key] = value }
    }

    public subscript(key: String) -> ReplayValue? {
        get { fields[TextUTF8Key(key)] }
        set { fields[TextUTF8Key(key)] = newValue }
    }

    public var count: Int { fields.count }
    public var isEmpty: Bool { fields.isEmpty }
    public var keys: [String] {
        fields.keys.map(\.source).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    public struct Iterator: IteratorProtocol {
        fileprivate let object: ReplayObject
        fileprivate var names: [String].Iterator

        public mutating func next() -> (key: String, value: ReplayValue)? {
            guard let key = names.next(), let value = object[key] else { return nil }
            return (key, value)
        }
    }

    public func makeIterator() -> Iterator { .init(object: self, names: keys.makeIterator()) }
}

public enum ReplayValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int64)
    case unsigned(UInt64)
    case double(Double)
    case string(String)
    case object(ReplayObject)
    case array([ReplayValue])

    @_disfavoredOverload
    public static func object(_ dictionary: [String: ReplayValue]) -> Self {
        .object(ReplayObject(dictionary))
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case (.bool(let a), .bool(let b)): a == b
        case (.integer(let a), .integer(let b)): a == b
        case (.unsigned(let a), .unsigned(let b)): a == b
        case (.double(let a), .double(let b)): a == b
        case (.string(let a), .string(let b)): TextUTF8Key.equalBytes(a, b)
        case (.object(let a), .object(let b)): a == b
        case (.array(let a), .array(let b)): a == b
        default: false
        }
    }

    public subscript(key: String) -> ReplayValue? {
        guard case .object(let fields) = self else { return nil }
        return fields[key]
    }
}

public struct ReplayStep: Sendable, Equatable {
    public var tag: String
    public var params: ReplayValue

    public init(tag: String, params: ReplayValue = .null) {
        self.tag = tag
        self.params = params
    }

    public static func tick() -> Self { .init(tag: "tick") }
    public static func tagged(_ tag: String, params: ReplayValue = .null) -> Self { .init(tag: tag, params: params) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        TextUTF8Key.equalBytes(lhs.tag, rhs.tag) && lhs.params == rhs.params
    }
}

public struct ReplayPlan: Sendable, Equatable {
    public static let version: UInt16 = 1
    public static let maxSteps = 16_384
    public static let maxResponses = 4_096
    public static let maxAssets = 4_096

    public var schemaVersion = Self.version
    public var fixtureID: String
    public var expectedBuildID: String?
    public var effects: ExternalEffects
    public var steps: [ReplayStep]
    public var expectedRevisions: [Runecap.SemanticSnapshot]

    public init(fixtureID: String, expectedBuildID: String? = nil, effects: ExternalEffects,
                steps: [ReplayStep], expectedRevisions: [Runecap.SemanticSnapshot]) {
        self.fixtureID = fixtureID
        self.expectedBuildID = expectedBuildID
        self.effects = effects
        self.steps = steps
        self.expectedRevisions = expectedRevisions
    }
}

public enum ReplayOutcome: Error, Sendable, Equatable {
    case matched(stepsExecuted: Int, revisionsChecked: Int, finalRevision: UInt64, buildNote: String?)
    case diverged(stepIndex: Int, actualRevision: UInt64, expectedRevision: UInt64,
                  firstDiff: Runecap.SemanticDivergence, buildNote: String?)
    case missingExternalEffects([MissingEffect])
    case undeclaredEffectAccessed(stepIndex: Int?, effect: UndeclaredEffect)
    case invalidPlan(reason: String)
}
