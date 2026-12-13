import RuneKit

public typealias TabDragState = Headless.TabDragState
public typealias TabDragCommit = Headless.TabDragCommit
public typealias TabDragPhase = Headless.TabDragPhase
public typealias TabReorderHandler = Headless.TabReorderHandler
public typealias TabStripItemState = Headless.TabStripItemState
public typealias TabStripItem<State> = Headless.TabStripItem<State>
public typealias TabStrip<State> = Headless.TabStrip<State>

@_exported import let RuneKit.TAB_DRAG_SLOP
@_exported import func RuneKit.tabsBuilder
@_exported import func RuneKit.selectTabIndex
@_exported import func RuneKit.nextActiveAfterClose
@_exported import func RuneKit.nextEnabledAfterClose
@_exported import func RuneKit.nextActiveAfterCloseID
@_exported import func RuneKit.partitionBounds
@_exported import func RuneKit.normalizeGroupRanges
@_exported import func RuneKit.laneDeltaBounds
@_exported import func RuneKit.isOverLane
@_exported import func RuneKit.resolveReorderSlot
@_exported import func RuneKit.groupReorderDestination
@_exported import func RuneKit.applyTabReorder
@_exported import func RuneKit.applyGroupReorder
@_exported import func RuneKit.landingSlotAlong
@_exported import func RuneKit.shrinkTabWidth
@_exported import func RuneKit.clampTabWidth
@_exported import func RuneKit.ariaTabList
@_exported import func RuneKit.ariaTab
@_exported import func RuneKit.ariaTabClose
@_exported import func RuneKit.tabPartitionForGroups
@_exported import func RuneKit.tabStripDragAutoScroll
