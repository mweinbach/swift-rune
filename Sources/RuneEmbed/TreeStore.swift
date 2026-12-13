import Rune

struct ControlledInput: Sendable {
    var edit: TextEdit
    var seq: UInt64 = 0

    init(_ props: NodeProps) {
        edit = TextEdit(props.value ?? "", multiline: !props.singleLine)
        edit.isSecure = props.secure
    }

    mutating func updateFlags(_ props: NodeProps) {
        edit.multiline = !props.singleLine
        edit.isSecure = props.secure
    }

    func accepts(_ acknowledgement: UInt64?) -> Bool {
        acknowledgement.map { $0 >= seq } ?? true
    }

    @discardableResult
    mutating func sync(_ value: String, selection: SIMD2<UInt>? = nil) -> Bool {
        let changed = !edit.text.utf8.elementsEqual(value.utf8)
        if changed { edit.replaceText(value) }
        guard let selection else { return changed }
        let previous = (edit.anchor, edit.cursor)
        edit.setSelection(anchor: Int(clamping: selection.x), focus: Int(clamping: selection.y))
        return changed || previous != (edit.anchor, edit.cursor)
    }
}

struct RetainedNode: Sendable {
    let kind: NodeKind
    var key: String?
    var props: NodeProps
    var parent: NodeID?
    var children: [NodeID] = []
    var version: UInt64
    var inputCount: Int
}

/// Flat retained tree. A replacement is atomic. A patch keeps successful operations
/// preceding a failure, with the failing index reported by PatchError.atOp.
public struct TreeStore: Sendable {
    public let limits: Limits
    public private(set) var revision: UInt64 = 1
    public private(set) var root: NodeID?
    var nodes: [NodeID: RetainedNode] = [:]
    var inputs: [NodeID: ControlledInput] = [:]
    var pending: [TreeOp] = []
    private var observed: Set<NodeID> = []

    public init(limits: Limits = .init()) { self.limits = limits }
    public var count: Int { nodes.count }
    public var isEmpty: Bool { nodes.isEmpty }
    public func contains(_ id: NodeID) -> Bool { nodes[id] != nil }
    public func nodeKey(_ id: NodeID) -> String? { nodes[id]?.key }
    public func nodeKind(_ id: NodeID) -> NodeKind? { nodes[id]?.kind }
    public func parent(of id: NodeID) -> NodeID? { nodes[id]?.parent }
    public func children(of id: NodeID) -> [NodeID]? { nodes[id]?.children }
    public func props(of id: NodeID) -> NodeProps? { nodes[id]?.props }
    public func subtreeVersion(_ id: NodeID) -> UInt64? { nodes[id]?.version }
    public func inputDescendants(_ id: NodeID) -> Int? { nodes[id]?.inputCount }
    public func inputSeq(_ id: NodeID) -> UInt64? { inputs[id]?.seq }
    public func inputValue(_ id: NodeID) -> String? { inputs[id]?.edit.text }
    public func wantsRect(_ id: NodeID) -> Bool { observed.contains(id) || nodes[id]?.props.wantRect == true }

    mutating func nextRevision() {
        revision = max(1, revision &+ 1)
    }

    mutating func bump(_ id: NodeID, delta: Int = 0) {
        nextRevision()
        var cursor: NodeID? = id
        while let current = cursor {
            nodes[current]?.version = revision
            if delta != 0 { nodes[current]?.inputCount += delta }
            cursor = nodes[current]?.parent
        }
    }

    mutating func recordChange(_ id: NodeID) -> EmbedEvent? {
        guard let field = inputs[id], let node = nodes[id] else { return nil }
        let seq = field.seq == .max ? UInt64.max : field.seq + 1
        inputs[id]?.seq = seq
        bump(id)
        guard node.props.onInput else { return nil }
        return .input(id: id, key: node.key, value: field.edit.text, seq: seq,
                      anchor: field.edit.anchor, focus: field.edit.cursor)
    }

    public mutating func replaceTree(_ tree: TreeSpec) throws {
        // Do not copy a whole previous tree for validation, or recurse on host input.
        var next: [NodeID: RetainedNode] = [:]
        var fields: [NodeID: ControlledInput] = [:]
        var order: [NodeID] = []
        var stack: [(TreeSpec, NodeID?, Int)] = [(tree, nil, 0)]
        let rev = max(1, revision &+ 1)
        while let (spec, parent, depth) = stack.popLast() {
            let id = spec.id
            if depth > limits.maxDepth { throw PatchError.limitExceeded(what: "tree depth", limit: limits.maxDepth) }
            if next[id] != nil { throw PatchError.duplicateNode(id) }
            if next.count >= limits.maxNodes { throw PatchError.limitExceeded(what: "nodes", limit: limits.maxNodes) }
            if !spec.kind.isContainer && !spec.children.isEmpty { throw PatchError.notAContainer(id) }
            if spec.children.count > limits.maxChildrenPerNode {
                throw PatchError.limitExceeded(what: "children", limit: limits.maxChildrenPerNode)
            }
            try limits.check(spec.key, "key")
            var props = spec.props
            try props.validateAndSanitize(limits)
            if spec.kind == .textInput {
                var field = inputs[id] ?? ControlledInput(props)
                field.updateFlags(props)
                if let value = props.value, field.accepts(props.ackSeq) { field.sync(value) }
                fields[id] = field
            }
            next[id] = RetainedNode(kind: spec.kind, key: spec.key, props: props, parent: parent,
                                    children: spec.children.map(\.id), version: rev, inputCount: spec.kind == .textInput ? 1 : 0)
            order.append(id)
            for child in spec.children.reversed() { stack.append((child, id, depth + 1)) }
        }
        for id in order.reversed() {
            if let node = next[id], node.inputCount > 0, let parent = node.parent {
                next[parent]?.inputCount += node.inputCount
            }
        }
        nodes = next
        inputs = fields
        revision = rev
        root = tree.id
    }

    @discardableResult
    public mutating func applyPatch(_ patch: Patch) throws -> Bool { try applyOps(patch.ops) }

    @discardableResult
    public mutating func applyOps(_ ops: [TreeOp]) throws -> Bool {
        guard ops.count <= limits.maxOpsPerPatch else {
            throw PatchError.limitExceeded(what: "patch ops", limit: limits.maxOpsPerPatch)
        }
        var changed = false
        for (i, op) in ops.enumerated() {
            do { if try applyOp(op) { changed = true } }
            catch let error as PatchError { throw PatchError.atOp(index: i, source: error) }
        }
        return changed
    }

    @discardableResult
    public mutating func setWantRects(_ ids: some Sequence<NodeID>) throws -> Bool {
        var next: Set<NodeID> = []
        for id in ids {
            next.insert(id)
            if next.count > limits.maxNodes { throw PatchError.limitExceeded(what: "want_rects", limit: limits.maxNodes) }
        }
        var changed = false
        for id in next.symmetricDifference(observed) where contains(id) {
            bump(id)
            changed = true
        }
        observed = next
        return changed
    }

    func require(_ id: NodeID) throws -> RetainedNode {
        guard let node = nodes[id] else { throw PatchError.unknownNode(id) }
        return node
    }

    @discardableResult
    public mutating func applyOp(_ op: TreeOp) throws -> Bool {
        switch op {
        case .clear:
            guard !nodes.isEmpty || root != nil else { return false }
            root = nil
            nodes.removeAll()
            inputs.removeAll()
            nextRevision()
        case .setRoot(let id):
            if let id { _ = try require(id) }
            guard id != root else { return false }
            root = id
            nextRevision()
        case let .create(id, kind, key, source):
            guard nodes[id] == nil else { throw PatchError.duplicateNode(id) }
            guard nodes.count < limits.maxNodes else { throw PatchError.limitExceeded(what: "nodes", limit: limits.maxNodes) }
            try limits.check(key, "key")
            var props = source
            try props.validateAndSanitize(limits)
            nextRevision()
            if kind == .textInput { inputs[id] = ControlledInput(props) }
            nodes[id] = RetainedNode(kind: kind, key: key, props: props, version: revision,
                                     inputCount: kind == .textInput ? 1 : 0)
        case let .setKey(id, key):
            try limits.check(key, "key")
            guard try require(id).key != key else { return false }
            nodes[id]?.key = key
            bump(id)
        case let .setProps(id, props):
            return try updateProperties(id, props, value: props.value, ack: props.ackSeq)
        case let .patchProps(id, patch):
            var props = try require(id).props
            props.apply(patch, applyValue: true)
            let ack: UInt64? = if case .set(let seq) = patch.ackSeq { seq } else { nil }
            let value: String? = if case .set(let text) = patch.value { text } else { nil }
            return try updateProperties(id, props, value: value, ack: ack)
        case let .setText(id, text):
            try limits.check(text, "text")
            let node = try require(id)
            guard node.kind == .text else { throw PatchError.notText(id) }
            guard node.props.text?.utf8.elementsEqual(text.utf8) != true else { return false }
            nodes[id]?.props.text = text
            bump(id)
        case let .setValue(id, value, ack, selection):
            try limits.check(value, "value")
            guard try require(id).kind == .textInput else { throw PatchError.notTextInput(id) }
            guard inputs[id]?.accepts(ack) == true else { return false }
            nodes[id]?.props.value = value
            nodes[id]?.props.ackSeq = ack
            guard inputs[id]?.sync(value, selection: selection) == true else { return false }
            bump(id)
        case let .setChildren(parent, children):
            return try replaceChildren(parent, children)
        case let .insertChild(parent, child, index):
            return try insert(parent: parent, child: child, index: index)
        case let .removeChild(parent, child):
            _ = try container(parent)
            guard try require(child).parent == parent else { throw PatchError.childNotFound(parent: parent, child: child) }
            detach(child)
        case let .moveChild(parent, child, index):
            return try move(parent: parent, child: child, index: index)
        case let .remove(id, recursive):
            _ = try require(id)
            detach(id)
            if root == id { root = nil; nextRevision() }
            var stack = [id]
            while let current = stack.popLast() {
                inputs[current] = nil
                guard let node = nodes.removeValue(forKey: current) else { continue }
                if recursive { stack.append(contentsOf: node.children) }
                else { for child in node.children { nodes[child]?.parent = nil } }
            }
        case .wantRects(let ids):
            return try setWantRects(ids)
        case .focus(let id, _), .scrollIntoView(let id):
            _ = try require(id)
            pending.append(op)
            return false
        case .blur:
            pending.append(op)
            return false
        case let .scrollTo(id, x, y, instant):
            _ = try require(id)
            pending.append(.scrollTo(id: id, x: x.isFinite ? x : 0, y: y.isFinite ? y : 0, instant: instant))
            return false
        }
        return true
    }

    private mutating func updateProperties(_ id: NodeID, _ proposed: NodeProps, value: String?, ack: UInt64?) throws -> Bool {
        let previous = try require(id).props
        var props = proposed
        try props.validateAndSanitize(limits)
        var inputChanged = false
        if var field = inputs[id] {
            field.updateFlags(props)
            if let value {
                if field.accepts(ack) { inputChanged = field.sync(value) }
                else {
                    props.value = previous.value
                    props.ackSeq = previous.ackSeq
                }
            }
            inputs[id] = field
        }
        guard inputChanged || props != previous else { return false }
        nodes[id]?.props = props
        bump(id)
        return true
    }
}
