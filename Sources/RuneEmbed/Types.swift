import Foundation
import Rune

/// Stable wire IDs are independent of the runtime's hashed element paths.
public struct NodeID: Sendable, Hashable, Codable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public let rawValue: UInt32
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt32) { self.init(value) }
    public init(from decoder: Decoder) throws { try self.init(decoder.singleValueContainer().decode(UInt32.self)) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { String(rawValue) }
    public var elementKey: String { "embed:\(rawValue)" }
}

public enum NodeKind: String, Sendable, Codable {
    case box, row, col, spacer, text
    case textInput = "text_input"
    public var isContainer: Bool { self == .box || self == .row || self == .col }
}

public enum ColorSpec: Sendable, Equatable, Codable {
    case hex(String)
    case srgba(SIMD4<Float>)

    public func toColor() throws -> Color {
        switch self {
        case let .hex(string):
            guard let color = Color.hex(string) else { throw PatchError.invalidColor(string) }
            return color
        case let .srgba(c):
            guard c.x.isFinite, c.y.isFinite, c.z.isFinite, c.w.isFinite else {
                throw PatchError.invalidColor("non-finite srgba \(c)")
            }
            func clamp(_ value: Float) -> Float { min(1, max(0, value)) }
            return .srgb(clamp(c.x), clamp(c.y), clamp(c.z), clamp(c.w))
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let hex = try? c.decode(String.self) { self = .hex(hex) }
        else { self = .srgba(try c.decode(SIMD4<Float>.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .hex(let s): try c.encode(s)
        case .srgba(let v): try c.encode(v)
        }
    }
}

public enum ItemsAlign: String, Sendable, Codable { case start, center, end, stretch, baseline }
public enum Justify: String, Sendable, Codable { case start, center, end, between, around, evenly }
public enum TextAlign: String, Sendable, Codable { case start, center, end }
public enum ScrollMode: String, Sendable, Codable {
    case vertical, verticalStickBottom = "vertical_stick_bottom", horizontal, both
}
public enum CursorKind: String, Sendable, Codable {
    case `default`, pointer, text, grab, grabbing, notAllowed = "not_allowed", move, allScroll = "all_scroll"
    case resizeColumn = "resize_column", resizeRow = "resize_row", resizeEw = "resize_ew", resizeNs = "resize_ns"
}
public enum InputModeKind: String, Sendable, Codable {
    case text, email, url, search, numeric, decimal, tel, none
}
public enum RoleKind: String, Sendable, Codable {
    case group, button, text, heading, link, textbox, searchbox, checkbox, `switch`, radio, list, listItem = "list_item"
    case listbox, option, tab, tabList = "tab_list", tabPanel = "tab_panel", dialog, region, main, navigation
    case toolbar, status, alert, separator, none
    var roleName: String { rawValue.replacingOccurrences(of: "_", with: "") }
}

public struct TreeSpec: Sendable, Equatable, Codable {
    public var id: NodeID
    public var kind: NodeKind
    public var key: String?
    public var props: NodeProps
    public var children: [Self]

    public init(id: NodeID, kind: NodeKind, key: String? = nil, props: NodeProps = .init(), children: [Self] = []) {
        self.id = id
        self.kind = kind
        self.key = key
        self.props = props
        self.children = children
    }
    public func child(_ node: Self) -> Self {
        var result = self
        result.children.append(node)
        return result
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(NodeID.self, forKey: .id)
        kind = try c.decode(NodeKind.self, forKey: .kind)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        props = try c.decodeIfPresent(NodeProps.self, forKey: .props) ?? .init()
        children = try c.decodeIfPresent([Self].self, forKey: .children) ?? []
    }
}

public struct Patch: Sendable, Codable, Equatable {
    public var ops: [TreeOp]
    public init(ops: [TreeOp] = []) { self.ops = ops }
    public var isEmpty: Bool { ops.isEmpty }
    public func push(_ op: TreeOp) -> Self {
        var patch = self
        patch.ops.append(op)
        return patch
    }
}

public struct Limits: Sendable, Equatable {
    public var maxNodes = 100_000
    public var maxDepth = 128
    public var maxOpsPerPatch = 100_000
    public var maxChildrenPerNode = 100_000
    public var maxEventsQueued = 16_384
    public var maxStringBytes = 4 * 1024 * 1024

    public init() {}

    func check(_ string: String?, _ what: String) throws {
        if let string, string.utf8.count > maxStringBytes {
            throw PatchError.limitExceeded(what: what, limit: maxStringBytes)
        }
    }
}

public enum PatchError: Error, Equatable, CustomStringConvertible {
    case duplicateNode(NodeID), unknownNode(NodeID), notAContainer(NodeID), notText(NodeID), notTextInput(NodeID)
    case cycleDetected(parent: NodeID, child: NodeID)
    case duplicateChild(parent: NodeID, child: NodeID)
    case childNotFound(parent: NodeID, child: NodeID)
    case indexOutOfBounds(parent: NodeID, index: Int, len: Int)
    case limitExceeded(what: String, limit: Int)
    case invalidColor(String), invalidJSON(String)
    indirect case atOp(index: Int, source: PatchError)

    public var description: String {
        switch self {
        case .duplicateNode(let id): "duplicate node id \(id)"
        case .unknownNode(let id): "unknown node id \(id)"
        case .notAContainer(let id): "node \(id) is not a container"
        case .notText(let id): "node \(id) is not a text node"
        case .notTextInput(let id): "node \(id) is not a text_input node"
        case let .cycleDetected(parent, child): "attaching child \(child) to parent \(parent) would create a cycle"
        case let .duplicateChild(parent, child): "duplicate child \(child) in parent \(parent)"
        case let .childNotFound(parent, child): "child \(child) is not a direct child of parent \(parent)"
        case let .indexOutOfBounds(parent, index, len): "index \(index) out of bounds for parent \(parent) with \(len) children"
        case let .limitExceeded(what, limit): "\(what) exceeds configured limit (\(limit))"
        case .invalidColor(let raw): "invalid colour specification: \(raw)"
        case .invalidJSON(let message): "invalid JSON payload: \(message)"
        case let .atOp(index, error): "patch op \(index): \(error)"
        }
    }
}
