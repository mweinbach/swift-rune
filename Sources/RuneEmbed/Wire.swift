import Foundation

public enum ClipMode: Equatable, Sendable, Codable {
    case rounded(radius: Float)
    case soft(fade: Float)
    case x
    case y

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: WireKey.self)
        switch try c.decode(String.self, forKey: .mode) {
        case "rounded":
            self = try .rounded(radius: c.decode(Float.self, forKey: .radius))
        case "soft":
            self = try .soft(fade: c.decode(Float.self, forKey: .fade))
        case "x":
            self = .x
        case "y":
            self = .y
        default:
            throw DecodingError.dataCorruptedError(forKey: .mode, in: c, debugDescription: "Unknown ClipMode")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: WireKey.self)
        switch self {
        case let .rounded(radius):
            try c.encode("rounded", forKey: .mode)
            try c.encode(radius, forKey: .radius)
        case let .soft(fade):
            try c.encode("soft", forKey: .mode)
            try c.encode(fade, forKey: .fade)
        case .x:
            try c.encode("x", forKey: .mode)
        case .y:
            try c.encode("y", forKey: .mode)
        }
    }
}

public enum TreeOp: Equatable, Sendable, Codable {
    case clear
    case setRoot(id: NodeID? = nil)
    indirect case create(id: NodeID, kind: NodeKind, key: String? = nil, props: NodeProps = .init())
    case setKey(id: NodeID, key: String? = nil)
    indirect case setProps(id: NodeID, props: NodeProps)
    indirect case patchProps(id: NodeID, patch: PropsPatch)
    case setText(id: NodeID, text: String)
    case setValue(id: NodeID, value: String, ackSeq: UInt64? = nil, selection: SIMD2<UInt>? = nil)
    case setChildren(parent: NodeID, children: [NodeID])
    case insertChild(parent: NodeID, child: NodeID, index: Int? = nil)
    case removeChild(parent: NodeID, child: NodeID)
    case moveChild(parent: NodeID, child: NodeID, index: Int)
    case remove(id: NodeID, recursive: Bool = false)
    case wantRects(ids: [NodeID])
    case focus(id: NodeID, ring: Bool = false)
    case blur
    case scrollTo(id: NodeID, x: Float, y: Float, instant: Bool = false)
    case scrollIntoView(id: NodeID)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: WireKey.self)
        switch try c.decode(String.self, forKey: .op) {
        case "clear":
            self = .clear
        case "set_root":
            self = try .setRoot(id: c.decodeIfPresent(NodeID.self, forKey: .id))
        case "create":
            self = try .create(
                id: c.decode(NodeID.self, forKey: .id),
                kind: c.decode(NodeKind.self, forKey: .kind),
                key: c.decodeIfPresent(String.self, forKey: .key),
                props: c.decodeIfPresent(NodeProps.self, forKey: .props) ?? .init()
            )
        case "set_key":
            self = try .setKey(id: c.decode(NodeID.self, forKey: .id), key: c.decodeIfPresent(String.self, forKey: .key))
        case "set_props":
            self = try .setProps(id: c.decode(NodeID.self, forKey: .id), props: c.decode(NodeProps.self, forKey: .props))
        case "patch_props":
            self = try .patchProps(id: c.decode(NodeID.self, forKey: .id), patch: c.decode(PropsPatch.self, forKey: .patch))
        case "set_text":
            self = try .setText(id: c.decode(NodeID.self, forKey: .id), text: c.decode(String.self, forKey: .text))
        case "set_value":
            self = try .setValue(
                id: c.decode(NodeID.self, forKey: .id),
                value: c.decode(String.self, forKey: .value),
                ackSeq: c.decodeIfPresent(UInt64.self, forKey: .ackSeq),
                selection: c.decodeIfPresent(SIMD2<UInt>.self, forKey: .selection)
            )
        case "set_children":
            self = try .setChildren(
                parent: c.decode(NodeID.self, forKey: .parent),
                children: c.decode([NodeID].self, forKey: .children)
            )
        case "insert_child":
            self = try .insertChild(
                parent: c.decode(NodeID.self, forKey: .parent),
                child: c.decode(NodeID.self, forKey: .child),
                index: c.decodeIfPresent(Int.self, forKey: .index).map { try nonnegative($0, in: c, key: .index) }
            )
        case "remove_child":
            self = try .removeChild(parent: c.decode(NodeID.self, forKey: .parent), child: c.decode(NodeID.self, forKey: .child))
        case "move_child":
            self = try .moveChild(
                parent: c.decode(NodeID.self, forKey: .parent),
                child: c.decode(NodeID.self, forKey: .child),
                index: nonnegative(c.decode(Int.self, forKey: .index), in: c, key: .index)
            )
        case "remove":
            self = try .remove(
                id: c.decode(NodeID.self, forKey: .id),
                recursive: c.decodeIfPresent(Bool.self, forKey: .recursive) ?? false
            )
        case "want_rects":
            self = try .wantRects(ids: c.decode([NodeID].self, forKey: .ids))
        case "focus":
            self = try .focus(
                id: c.decode(NodeID.self, forKey: .id),
                ring: c.decodeIfPresent(Bool.self, forKey: .ring) ?? false
            )
        case "blur":
            self = .blur
        case "scroll_to":
            self = try .scrollTo(
                id: c.decode(NodeID.self, forKey: .id),
                x: c.decode(Float.self, forKey: .x),
                y: c.decode(Float.self, forKey: .y),
                instant: c.decodeIfPresent(Bool.self, forKey: .instant) ?? false
            )
        case "scroll_into_view":
            self = try .scrollIntoView(id: c.decode(NodeID.self, forKey: .id))
        default:
            throw DecodingError.dataCorruptedError(forKey: .op, in: c, debugDescription: "Unknown TreeOp")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: WireKey.self)
        switch self {
        case .clear:
            try c.encode("clear", forKey: .op)
        case let .setRoot(id):
            try c.encode("set_root", forKey: .op)
            try c.encode(id, forKey: .id)
        case let .create(id, kind, key, props):
            try c.encode("create", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(key, forKey: .key)
            try c.encode(props, forKey: .props)
        case let .setKey(id, key):
            try c.encode("set_key", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(key, forKey: .key)
        case let .setProps(id, props):
            try c.encode("set_props", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(props, forKey: .props)
        case let .patchProps(id, patch):
            try c.encode("patch_props", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(patch, forKey: .patch)
        case let .setText(id, text):
            try c.encode("set_text", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(text, forKey: .text)
        case let .setValue(id, value, ackSeq, selection):
            try c.encode("set_value", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(value, forKey: .value)
            try c.encodeIfPresent(ackSeq, forKey: .ackSeq)
            try c.encodeIfPresent(selection, forKey: .selection)
        case let .setChildren(parent, children):
            try c.encode("set_children", forKey: .op)
            try c.encode(parent, forKey: .parent)
            try c.encode(children, forKey: .children)
        case let .insertChild(parent, child, index):
            try c.encode("insert_child", forKey: .op)
            try c.encode(parent, forKey: .parent)
            try c.encode(child, forKey: .child)
            try c.encodeIfPresent(index, forKey: .index)
        case let .removeChild(parent, child):
            try c.encode("remove_child", forKey: .op)
            try c.encode(parent, forKey: .parent)
            try c.encode(child, forKey: .child)
        case let .moveChild(parent, child, index):
            try c.encode("move_child", forKey: .op)
            try c.encode(parent, forKey: .parent)
            try c.encode(child, forKey: .child)
            try c.encode(index, forKey: .index)
        case let .remove(id, recursive):
            try c.encode("remove", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(recursive, forKey: .recursive)
        case let .wantRects(ids):
            try c.encode("want_rects", forKey: .op)
            try c.encode(ids, forKey: .ids)
        case let .focus(id, ring):
            try c.encode("focus", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(ring, forKey: .ring)
        case .blur:
            try c.encode("blur", forKey: .op)
        case let .scrollTo(id, x, y, instant):
            try c.encode("scroll_to", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
            try c.encode(instant, forKey: .instant)
        case let .scrollIntoView(id):
            try c.encode("scroll_into_view", forKey: .op)
            try c.encode(id, forKey: .id)
        }
    }
}

public enum EmbedEvent: Equatable, Sendable, Codable {
    case press(id: NodeID, key: String? = nil)
    case doublePress(id: NodeID, key: String? = nil)
    case input(id: NodeID, key: String? = nil, value: String, seq: UInt64, anchor: Int, focus: Int)
    case submit(id: NodeID, key: String? = nil, value: String, seq: UInt64)
    case focus(id: NodeID, key: String? = nil, focused: Bool)
    case hover(id: NodeID, key: String? = nil, hovered: Bool)
    case layoutRect(id: NodeID, key: String? = nil, rect: SIMD4<Float>, scale: Float)
    case error(message: String)
    case unmounted

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: WireKey.self)
        switch try c.decode(String.self, forKey: .type) {
        case "press":
            self = try .press(id: c.decode(NodeID.self, forKey: .id), key: c.decodeIfPresent(String.self, forKey: .key))
        case "double_press":
            self = try .doublePress(id: c.decode(NodeID.self, forKey: .id), key: c.decodeIfPresent(String.self, forKey: .key))
        case "input":
            self = try .input(
                id: c.decode(NodeID.self, forKey: .id),
                key: c.decodeIfPresent(String.self, forKey: .key),
                value: c.decode(String.self, forKey: .value),
                seq: c.decode(UInt64.self, forKey: .seq),
                anchor: nonnegative(c.decode(Int.self, forKey: .anchor), in: c, key: .anchor),
                focus: nonnegative(c.decode(Int.self, forKey: .focus), in: c, key: .focus)
            )
        case "submit":
            self = try .submit(
                id: c.decode(NodeID.self, forKey: .id),
                key: c.decodeIfPresent(String.self, forKey: .key),
                value: c.decode(String.self, forKey: .value),
                seq: c.decode(UInt64.self, forKey: .seq)
            )
        case "focus":
            self = try .focus(
                id: c.decode(NodeID.self, forKey: .id),
                key: c.decodeIfPresent(String.self, forKey: .key),
                focused: c.decode(Bool.self, forKey: .focused)
            )
        case "hover":
            self = try .hover(
                id: c.decode(NodeID.self, forKey: .id),
                key: c.decodeIfPresent(String.self, forKey: .key),
                hovered: c.decode(Bool.self, forKey: .hovered)
            )
        case "layout_rect":
            self = try .layoutRect(
                id: c.decode(NodeID.self, forKey: .id),
                key: c.decodeIfPresent(String.self, forKey: .key),
                rect: c.decode(SIMD4<Float>.self, forKey: .rect),
                scale: c.decode(Float.self, forKey: .scale)
            )
        case "error":
            self = try .error(message: c.decode(String.self, forKey: .message))
        case "unmounted":
            self = .unmounted
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown EmbedEvent")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: WireKey.self)
        switch self {
        case let .press(id, key):
            try c.encode("press", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
        case let .doublePress(id, key):
            try c.encode("double_press", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
        case let .input(id, key, value, seq, anchor, focus):
            try c.encode("input", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
            try c.encode(value, forKey: .value)
            try c.encode(seq, forKey: .seq)
            try c.encode(anchor, forKey: .anchor)
            try c.encode(focus, forKey: .focus)
        case let .submit(id, key, value, seq):
            try c.encode("submit", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
            try c.encode(value, forKey: .value)
            try c.encode(seq, forKey: .seq)
        case let .focus(id, key, focused):
            try c.encode("focus", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
            try c.encode(focused, forKey: .focused)
        case let .hover(id, key, hovered):
            try c.encode("hover", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
            try c.encode(hovered, forKey: .hovered)
        case let .layoutRect(id, key, rect, scale):
            try c.encode("layout_rect", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(key, forKey: .key)
            try c.encode(rect, forKey: .rect)
            try c.encode(scale, forKey: .scale)
        case let .error(message):
            try c.encode("error", forKey: .type)
            try c.encode(message, forKey: .message)
        case .unmounted:
            try c.encode("unmounted", forKey: .type)
        }
    }
}

public enum HostCommand: Equatable, Sendable, Codable {
    case replaceTree(tree: TreeSpec)
    case patch(ops: [TreeOp])
    case wantRects(ids: [NodeID])
    case focus(id: NodeID, ring: Bool = false)
    case blur
    case scrollTo(id: NodeID, x: Float, y: Float, instant: Bool = false)
    case scrollIntoView(id: NodeID)
    case unmount

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: WireKey.self)
        switch try c.decode(String.self, forKey: .cmd) {
        case "replace_tree":
            self = try .replaceTree(tree: c.decode(TreeSpec.self, forKey: .tree))
        case "patch":
            self = try .patch(ops: c.decode([TreeOp].self, forKey: .ops))
        case "want_rects":
            self = try .wantRects(ids: c.decode([NodeID].self, forKey: .ids))
        case "focus":
            self = try .focus(
                id: c.decode(NodeID.self, forKey: .id),
                ring: c.decodeIfPresent(Bool.self, forKey: .ring) ?? false
            )
        case "blur":
            self = .blur
        case "scroll_to":
            self = try .scrollTo(
                id: c.decode(NodeID.self, forKey: .id),
                x: c.decode(Float.self, forKey: .x),
                y: c.decode(Float.self, forKey: .y),
                instant: c.decodeIfPresent(Bool.self, forKey: .instant) ?? false
            )
        case "scroll_into_view":
            self = try .scrollIntoView(id: c.decode(NodeID.self, forKey: .id))
        case "unmount":
            self = .unmount
        default:
            throw DecodingError.dataCorruptedError(forKey: .cmd, in: c, debugDescription: "Unknown HostCommand")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: WireKey.self)
        switch self {
        case let .replaceTree(tree):
            try c.encode("replace_tree", forKey: .cmd)
            try c.encode(tree, forKey: .tree)
        case let .patch(ops):
            try c.encode("patch", forKey: .cmd)
            try c.encode(ops, forKey: .ops)
        case let .wantRects(ids):
            try c.encode("want_rects", forKey: .cmd)
            try c.encode(ids, forKey: .ids)
        case let .focus(id, ring):
            try c.encode("focus", forKey: .cmd)
            try c.encode(id, forKey: .id)
            try c.encode(ring, forKey: .ring)
        case .blur:
            try c.encode("blur", forKey: .cmd)
        case let .scrollTo(id, x, y, instant):
            try c.encode("scroll_to", forKey: .cmd)
            try c.encode(id, forKey: .id)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
            try c.encode(instant, forKey: .instant)
        case let .scrollIntoView(id):
            try c.encode("scroll_into_view", forKey: .cmd)
            try c.encode(id, forKey: .id)
        case .unmount:
            try c.encode("unmount", forKey: .cmd)
        }
    }
}

private enum WireKey: String, CodingKey {
    case mode
    case radius
    case fade
    case op
    case id
    case kind
    case key
    case props
    case patch
    case text
    case value
    case ackSeq = "ack_seq"
    case selection
    case parent
    case children
    case child
    case index
    case recursive
    case ids
    case ring
    case x
    case y
    case instant
    case type
    case seq
    case anchor
    case focus
    case focused
    case hovered
    case rect
    case scale
    case message
    case cmd
    case tree
    case ops
}

private func nonnegative(_ n: Int, in container: KeyedDecodingContainer<WireKey>, key: WireKey) throws -> Int {
    guard n >= 0 else {
        throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Expected a non-negative integer")
    }
    return n
}
