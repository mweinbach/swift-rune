import Foundation

/// UIKit receives a nested menu and returns the identifier of a leaf. Keep
/// the path and command list together so a stale callback can never address
/// a newer menu at the same location.
struct IOSContextMenu: Equatable {
    struct Preview: Equatable {
        let rect: [Float]
        let radius: Float

        init?(_ rect: [Float], radius: Float) {
            guard rect.count == 4, rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else { return nil }
            self.rect = rect
            self.radius = radius.isFinite && radius > 0 ? min(radius, min(rect[2], rect[3]) * 0.5) : 0
        }

        func clipped(to bounds: Vec2) -> Self? {
            guard bounds.x.isFinite, bounds.x > 0, bounds.y.isFinite, bounds.y > 0 else { return nil }
            let x = max(0, rect[0]), y = max(0, rect[1])
            let right = min(bounds.x, rect[0] + rect[2])
            let bottom = min(bounds.y, rect[1] + rect[3])
            return Self([x, y, right - x, bottom - y], radius: radius)
        }
    }

    struct Action: Equatable {
        let id: String
        let title: String
        let symbol: String?
        let enabled: Bool
        let destructive: Bool
        let checked: Bool
    }

    enum Node: Equatable {
        case action(Int)
        case submenu(title: String, enabled: Bool, sections: [[Node]])
    }

    let path: String
    let preview: Preview
    let actions: [Action]
    let sections: [[Node]]

    init?(path: String, menu: PopupMenu, rect: [Float], radius: Float) {
        guard let preview = Preview(rect, radius: radius) else { return nil }
        var actions: [Action] = []
        func sections(_ menu: PopupMenu, enabled: Bool) -> [[Node]] {
            var groups: [[Node]] = []
            var current: [Node] = []
            for entry in menu.entries {
                switch entry {
                case .separator:
                    if !current.isEmpty { groups.append(current); current = [] }
                case .item(let item):
                    let image = item.symbolName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    current.append(.action(actions.count))
                    actions.append(.init(id: item.id, title: item.title, symbol: image?.isEmpty == false ? image : nil,
                                         enabled: enabled && item.enabled, destructive: item.isDestructive,
                                         checked: item.checked))
                case .submenu(let title, let child, let active):
                    let nested = sections(child, enabled: active && enabled)
                    if !nested.isEmpty {
                        current.append(.submenu(title: title, enabled: active && enabled, sections: nested))
                    }
                }
            }
            if !current.isEmpty { groups.append(current) }
            return groups
        }
        let planned = sections(menu, enabled: true)
        guard !planned.isEmpty else { return nil }
        self.path = path
        self.preview = preview
        self.sections = planned
        self.actions = actions
    }

    struct Registry {
        private(set) var generation: UInt64 = 0
        private var active: IOSContextMenu?
        private var consumed = false

        static func parse(_ identifier: String) -> UInt64? {
            let prefix = "rune-ctx:"
            guard identifier.hasPrefix(prefix),
                  let value = UInt64(identifier.dropFirst(prefix.count)), value != 0 else { return nil }
            return value
        }

        mutating func clear() {
            generation &+= 1
            if generation == 0 { generation = 1 }
            active = nil
            consumed = false
        }

        mutating func begin(_ plan: IOSContextMenu) -> String {
            clear()
            active = plan
            return "rune-ctx:\(generation)"
        }

        func preview(for identifier: String) -> Preview? {
            Self.parse(identifier) == generation ? active?.preview : nil
        }

        mutating func resolve(_ index: Int, generation id: UInt64) -> (path: String, action: String)? {
            guard let active, generation == id, !consumed, active.actions.indices.contains(index),
                  active.actions[index].enabled else { return nil }
            consumed = true
            return (active.path, active.actions[index].id)
        }
    }
}
