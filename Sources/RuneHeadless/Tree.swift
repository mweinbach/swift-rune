import RuneKit

public typealias Tree<State> = Headless.Tree<State>
public typealias TreeState = Headless.TreeState
public typealias TreeKey = Headless.TreeKey
public typealias TreeRow = Headless.TreeRow
public typealias TreeNavAction = Headless.TreeNavAction
public typealias TreeNodeState = Headless.TreeNodeState
public typealias VisibleTreeRow = Headless.VisibleTreeRow
public typealias TreeItemAria = Headless.TreeItemAria
public typealias TreeStateRef = Headless.TreeStateRef
public typealias TreeToggleHandler = Headless.TreeToggleHandler
public typealias TreeRowRender<State> = Headless.TreeRowRender<State>
public typealias TreeRowRenderState = Headless.TreeRowRenderState
public typealias TreeDropPosition = Headless.TreeDropPosition
public typealias TreeDropTarget = Headless.TreeDropTarget

@_exported import let RuneKit.DEFAULT_TREE_DROP_EDGE_FRACTION
@_exported import func RuneKit.flattenVisible
@_exported import func RuneKit.decodeTreeKey
@_exported import func RuneKit.ariaTree
@_exported import func RuneKit.ariaTreeItem
@_exported import func RuneKit.treeItemKey
@_exported import func RuneKit.resolveTreeDrop
@_exported import func RuneKit.canDropTreeNode
@_exported import func RuneKit.resolveTreeReparent
