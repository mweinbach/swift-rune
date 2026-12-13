#if os(iOS) && canImport(UIKit)
import UIKit

@MainActor
final class IOSContextMenuDelegate: NSObject, UIContextMenuInteractionDelegate {
    private var registry = IOSContextMenu.Registry()
    private var lookup: ((CGPoint) -> IOSContextMenu?)?
    private var invoke: ((String, String) -> Void)?

    func attach<State>(to view: RuneIOSView<State>) {
        lookup = { [weak view] point in
            guard let view, view.lifetime.isWakeAlive, view.window != nil else { return nil }
            return view.readHost {
                guard let target = view.runtime.systemContextMenuAtWindow(Float(point.x), Float(point.y)) else { return nil }
                return IOSContextMenu(path: target.path, menu: target.menu, rect: target.rect, radius: target.cornerRadius)
            }
        }
        invoke = { [weak view] path, action in
            guard let view, view.lifetime.isWakeAlive, view.window != nil else { return }
            if view.runtime.invokeSystemContextMenuAction(path, actionID: action) { view.wake() }
        }
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    func clear() { registry.clear() }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let plan = lookup?(location) else { return nil }
        let id = registry.begin(plan)
        let generation = registry.generation
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self, self.registry.generation == generation else { return nil }
            return UIMenu(children: self.elements(plan.sections, actions: plan.actions, generation: generation))
        }
    }

    private func elements(_ sections: [[IOSContextMenu.Node]], actions: [IOSContextMenu.Action],
                          generation: UInt64) -> [UIMenuElement] {
        func make(_ node: IOSContextMenu.Node) -> UIMenuElement {
            switch node {
            case .action(let index):
                let item = actions[index]
                let image = item.symbol.flatMap { UIImage(systemName: $0) }
                var flags: UIMenuElement.Attributes = []
                if !item.enabled { flags.insert(.disabled) }
                if item.destructive { flags.insert(.destructive) }
                return UIAction(title: item.title, image: image, attributes: flags,
                                state: item.checked ? .on : .off) { [weak self] _ in
                    guard let self, let entry = self.registry.resolve(index, generation: generation) else { return }
                    self.invoke?(entry.path, entry.action)
                }
            case .submenu(let title, _, let nested):
                // UIKit does not expose enabled state on UIMenu. Every child
                // inherits the parent state when the menu plan is created.
                return UIMenu(title: title, children: elements(nested, actions: actions, generation: generation))
            }
        }
        if sections.count == 1 { return sections[0].map(make) }
        return sections.map { UIMenu(options: .displayInline, children: $0.map(make)) }
    }

    private func preview(_ interaction: UIContextMenuInteraction,
                         _ configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let view = interaction.view, view.window != nil,
              let id = configuration.identifier as? String,
              let geometry = registry.preview(for: id)?.clipped(to: Vec2(Float(view.bounds.width), Float(view.bounds.height)))
        else { return nil }
        let rect = geometry.rect
        let box = CGRect(x: CGFloat(rect[0]), y: CGFloat(rect[1]), width: CGFloat(rect[2]), height: CGFloat(rect[3]))
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: box, cornerRadius: CGFloat(geometry.radius))
        return UITargetedPreview(view: view, parameters: parameters)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        preview(interaction, configuration)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        preview(interaction, configuration)
    }
}
#endif
