import Foundation

/// Android reserves the low action bit set and framework resource IDs.
/// Each live accessibility adapter owns a stable namespace for app actions.
public struct AndroidCustomActionIDMap: Sendable {
    public static let prefix: Int32 = 0x3f00_0000
    public static let mask: Int32 = 0x00ff_ffff
    private let capacity: Int
    private var ids: [Int32: Int32] = [:]
    private var reverse: [Int32] = []

    public init(capacity: Int = 0x0100_0000) {
        self.capacity = min(max(0, capacity), Int(Self.mask) + 1)
    }

    public static func isCustomActionID(_ id: Int32) -> Bool { id & ~mask == prefix }

    public mutating func getOrAssign(_ id: Int32) -> Int32? {
        if let existing = ids[id] { return existing }
        guard reverse.count < capacity else { return nil }
        let native = Self.prefix | Int32(reverse.count)
        ids[id] = native
        reverse.append(id)
        return native
    }

    public func actionID(_ native: Int32) -> Int32? {
        let index = Int(native & Self.mask)
        guard Self.isCustomActionID(native), reverse.indices.contains(index) else { return nil }
        return reverse[index]
    }

    public func androidID(_ id: Int32) -> Int32? { ids[id] }
}

public struct AndroidCustomAction: Equatable, Sendable, Encodable {
    public let androidID: Int32
    public let actionID: Int32
    public let label: String

    public func encode(to encoder: Encoder) throws {
        var array = encoder.unkeyedContainer()
        try array.encode(androidID)
        try array.encode(label)
    }
}

public struct AndroidCollectionInfo: Sendable, Equatable, Encodable {
    public let rowCount: Int32
    public let columnCount: Int32
    public let hierarchical: Bool
    public let selectionMode: Int32

    public func encode(to encoder: Encoder) throws {
        var array = encoder.unkeyedContainer()
        try array.encode(rowCount)
        try array.encode(columnCount)
        try array.encode(hierarchical)
        try array.encode(selectionMode)
    }
}

public struct AndroidCollectionItemInfo: Sendable, Equatable, Encodable {
    public let rowIndex: Int32
    public let rowSpan: Int32
    public let columnIndex: Int32
    public let columnSpan: Int32
    public let heading: Bool
    public let selected: Bool

    public func encode(to encoder: Encoder) throws {
        var array = encoder.unkeyedContainer()
        try array.encode(rowIndex)
        try array.encode(rowSpan)
        try array.encode(columnIndex)
        try array.encode(columnSpan)
        try array.encode(heading)
        try array.encode(selected)
    }
}

public struct AndroidPaneEvent: Sendable, Equatable, Encodable {
    public static let titleChanged: Int32 = 1 << 3
    public static let appeared: Int32 = 1 << 4
    public static let disappeared: Int32 = 1 << 5

    public let virtualViewID: Int32
    public let changeType: Int32
    public let title: String
    public let className: String
}

public struct AndroidNodeSemantics: Sendable, Equatable, Encodable {
    public internal(set) var flags: Int32 = 0
    public internal(set) var collection: AndroidCollectionInfo?
    public internal(set) var collectionItem: AndroidCollectionItemInfo?
    public internal(set) var paneTitle: String?
    public internal(set) var customActions: [AndroidCustomAction] = []

    public var isEmpty: Bool {
        flags == 0 && collection == nil && collectionItem == nil && paneTitle == nil && customActions.isEmpty
    }

    private enum CodingKeys: String, CodingKey { case f, c, i, p, a }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if flags != 0 { try values.encode(flags, forKey: .f) }
        try values.encodeIfPresent(collection, forKey: .c)
        try values.encodeIfPresent(collectionItem, forKey: .i)
        try values.encodeIfPresent(paneTitle, forKey: .p)
        if !customActions.isEmpty { try values.encode(customActions, forKey: .a) }
    }

    public func toJSON() -> String? {
        guard !isEmpty, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

public struct AndroidCustomActionRequest: Sendable, Equatable {
    public let nodeID: UInt64
    public let actionID: Int32
}

struct AndroidCollectionContext {
    let role: AndroidA11yRole
    var horizontal = false
    var table = false
    var rowIndex: Int32?
}

struct AndroidPane {
    let id: UInt64
    let isRoot: Bool
    let title: String
    let className: String
}

extension AndroidA11yNodeData {
    init(_ node: AccessibilityNode, label: String, children: [UInt64]) {
        let role: AndroidA11yRole
        switch node.roleNameOverride {
        case "paragraph": role = .paragraph
        case "pane": role = .pane
        case "log": role = .log
        case "feed": role = .feed
        default: role = .init(elementRole: node.role)
        }
        var actions = Set<AndroidA11yAction>()
        if node.acceptsAccessibilityFocus { actions.insert(.focus) }
        if node.actions.contains(.press) { actions.insert(.click) }
        if node.actions.contains(.increment) { actions.insert(.increment) }
        if node.actions.contains(.decrement) { actions.insert(.decrement) }
        if !node.customActions.isEmpty { actions.insert(.customAction) }
        self.init(role: role, label: label.isEmpty ? nil : label, value: node.isSecure ? nil : node.value,
                  children: children, actions: actions, customActions: node.customActions,
                  isDisabled: node.isDisabled, isSelected: node.isSelected, isMultiselectable: node.isMultiselectable,
                  orientation: node.orientation,
                  positionInSet: node.positionInSet.flatMap { $0 > 0 ? $0 - 1 : nil },
                  sizeOfSet: node.sizeOfSet, rowCount: node.rowCount, columnCount: node.columnCount,
                  rowIndex: node.rowIndex, columnIndex: node.columnIndex, rowSpan: node.rowSpan, columnSpan: node.columnSpan)
    }

    func customActions(using ids: inout AndroidCustomActionIDMap) -> [AndroidCustomAction] {
        guard !isDisabled, actions.contains(.customAction), !customActions.isEmpty else { return [] }
        var result: [AndroidCustomAction] = []
        result.reserveCapacity(customActions.count)
        for action in customActions {
            guard !action.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let androidID = ids.getOrAssign(action.id),
                  !result.contains(where: { $0.androidID == androidID }) else { continue }
            result.append(.init(androidID: androidID, actionID: action.id, label: action.description))
        }
        return result
    }

    func titleForPane(_ nodes: [UInt64: Self]) -> String? {
        guard role == .dialog || role == .alertDialog || role == .pane || role == .window else { return nil }
        if let title = label?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        var title = ""
        for id in labelledBy {
            guard let other = nodes[id] else { continue }
            let source = other.role == .label ? other.value : other.label
            guard let part = source?.trimmingCharacters(in: .whitespacesAndNewlines), !part.isEmpty else { continue }
            if !title.isEmpty { title += " " }
            title += part
        }
        return title.isEmpty ? nil : title
    }
}

private extension AndroidA11yRole {
    var isCell: Bool { self == .cell || self == .gridCell || self == .columnHeader || self == .rowHeader }

    var explicitCollection: Bool {
        switch self {
        case .list, .listBox, .descriptionList, .feed, .menu, .menuBar, .radioGroup, .tabList, .tree: return true
        default: return false
        }
    }

    var implicitCollection: Bool { self == .group || self == .log || self == .region || self == .scrollView }

    func isItem(in container: Self) -> Bool {
        switch self {
        case .article, .listItem, .listBoxOption, .menuItem, .menuItemCheckBox, .menuItemRadio,
             .radioButton, .tab, .treeItem: return true
        case .row: return container.explicitCollection
        case .term: return container == .descriptionList
        default: return false
        }
    }

    func selectionMode(multiple: Bool) -> Int32 {
        if multiple { return 2 }
        switch self {
        case .listBox, .tabList, .radioGroup, .tree, .treeGrid, .grid, .menu, .menuBar: return 1
        default: return 0
        }
    }
}

/// Computes collection and item information during the same depth-first
/// traversal as Android's focusability index. Large virtual collections carry
/// a logical count independently of the number of children on screen.
struct AndroidCollectionProjection {
    private let nodes: [UInt64: AndroidA11yNodeData]
    private let focus: UInt64?

    init(nodes: [UInt64: AndroidA11yNodeData], focus: UInt64?) {
        self.nodes = nodes
        self.focus = focus
    }

    private func visible(_ id: UInt64) -> AndroidA11yNodeData? {
        guard let n = nodes[id], !n.isHidden || id == focus else { return nil }
        return n
    }

    private func number(_ value: Int) -> Int32 { Int32(clamping: max(0, value)) }
    private func span(_ value: Int?) -> Int32 { max(1, number(value ?? 1)) }
    private func add(_ a: Int32, _ b: Int32) -> Int32 { a > Int32.max - b ? .max : a + b }

    private func countCellSlots(_ ids: [UInt64], depth: Int) -> Int32 {
        guard depth < nodes.count else { return 0 }
        var result: Int32 = 0
        for id in ids {
            guard let node = visible(id) else { continue }
            if node.role.isCell { result = add(result, span(node.columnSpan)) }
            else if node.role == .genericContainer {
                result = add(result, countCellSlots(node.children, depth: depth + 1))
            }
        }
        return result
    }

    private func tableRows(_ ids: [UInt64], count: inout Int, columns: inout Int, depth: Int = 0) {
        guard depth < nodes.count else { return }
        for id in ids {
            guard let row = visible(id) else { continue }
            switch row.role {
            case .row:
                count += 1
                columns = max(columns, Int(countCellSlots(row.children, depth: depth + 1)))
            case .genericContainer, .rowGroup:
                tableRows(row.children, count: &count, columns: &columns, depth: depth + 1)
            default: continue
            }
        }
    }

    private struct ListScan {
        var count = 0
        var positioned = false
        var total: Int?
    }

    private func scan(_ ids: [UInt64], container: AndroidA11yRole, into result: inout ListScan, depth: Int = 0) {
        guard depth < nodes.count else { return }
        for id in ids {
            guard let child = visible(id) else { continue }
            if child.role == .genericContainer || child.role == .rowGroup
                || (child.role == .group && child.sizeOfSet == nil) {
                scan(child.children, container: container, into: &result, depth: depth + 1)
            } else if child.role.isItem(in: container) || child.positionInSet != nil {
                result.count += 1
                if child.positionInSet != nil { result.positioned = true }
                if result.total == nil { result.total = child.sizeOfSet }
            }
        }
    }

    private func collection(_ node: AndroidA11yNodeData, parent: AndroidCollectionContext?)
        -> (AndroidCollectionInfo, AndroidCollectionContext)? {
        let role = node.role
        let mode = role.selectionMode(multiple: node.isMultiselectable)
        if role == .grid || role == .table || role == .treeGrid {
            var countedRows = 0, countedCols = 0
            tableRows(node.children, count: &countedRows, columns: &countedCols)
            let rows = number(node.rowCount ?? node.sizeOfSet ?? countedRows)
            let fallbackCols = role == .treeGrid && rows > 0 ? max(1, countedCols) : countedCols
            let cols = number(node.columnCount ?? fallbackCols)
            guard rows > 0 || cols > 0 else { return nil }
            return (.init(rowCount: rows, columnCount: cols, hierarchical: role == .treeGrid, selectionMode: mode),
                    .init(role: role, table: true))
        }
        let explicit = role.explicitCollection
        guard explicit || (role.implicitCollection && (node.sizeOfSet != nil || parent == nil)) else { return nil }
        var list = ListScan()
        scan(node.children, container: role, into: &list)
        guard explicit || node.sizeOfSet != nil || list.positioned else { return nil }
        let count = node.sizeOfSet.map(number) ?? (list.positioned ? (list.total.map(number) ?? -1) : number(list.count))
        guard count != 0 else { return nil }
        let horizontal = node.orientation.map { $0 == .horizontal } ?? (role == .tabList || role == .menuBar)
        return (.init(rowCount: horizontal ? 1 : count, columnCount: horizontal ? count : 1,
                      hierarchical: role == .tree, selectionMode: mode),
                .init(role: role, horizontal: horizontal))
    }

    func resolve(_ node: AndroidA11yNodeData, children: [UInt64], parent: AndroidCollectionContext?,
                 ordinal: inout Int32, into result: inout AndroidNodeSemantics)
        -> (context: AndroidCollectionContext?, restart: Bool) {
        if let (info, context) = collection(node, parent: parent) {
            result.collection = info
            return (context, true)
        }
        let role = node.role
        if role.isCell {
            let row = node.rowIndex.map(number) ?? parent?.rowIndex ?? 0
            let column = node.columnIndex.map(number) ?? ordinal
            let width = span(node.columnSpan)
            ordinal = add(max(ordinal, column), width)
            result.collectionItem = .init(rowIndex: row, rowSpan: span(node.rowSpan), columnIndex: column,
                                          columnSpan: width, heading: role == .columnHeader || role == .rowHeader,
                                          selected: node.isSelected)
        } else if role == .row {
            let row = (node.positionInSet ?? node.rowIndex).map(number) ?? ordinal
            let height = span(node.rowSpan)
            ordinal = max(add(row, height), add(ordinal, 1))
            if children.contains(where: { nodes[$0]?.role.isCell == true }) {
                return (.init(role: parent?.role ?? .table, table: true, rowIndex: row), true)
            }
            if parent != nil || node.positionInSet != nil || node.rowIndex != nil {
                result.collectionItem = .init(rowIndex: row, rowSpan: height, columnIndex: 0, columnSpan: 1,
                                              heading: false, selected: node.isSelected)
            }
        } else if role == .rowGroup || (role == .group && parent != nil) {
            return (parent, false)
        } else if node.positionInSet != nil || parent.map({ !$0.table && role.isItem(in: $0.role) }) == true {
            let index = node.positionInSet.map(number) ?? ordinal
            ordinal = add(max(ordinal, index), 1)
            let horizontal = parent?.horizontal == true
            result.collectionItem = .init(rowIndex: horizontal ? 0 : index, rowSpan: 1,
                                          columnIndex: horizontal ? index : 0, columnSpan: 1,
                                          heading: false, selected: node.isSelected)
        }
        return (nil, false)
    }
}
