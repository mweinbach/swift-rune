import RuneKit

public typealias FileDiff = RuneKit.FileDiff
public typealias FileStatus = RuneKit.FileStatus
public typealias DiffBacking = RuneKit.DiffBacking
public typealias DiffOptions = RuneKit.DiffOptions
public typealias DiffMode = RuneKit.DiffMode
public typealias Hunk = RuneKit.DiffHunk
public typealias Line = RuneKit.DiffLine
public typealias LineKind = RuneKit.DiffLineKind
public typealias LineRef = RuneKit.DiffLineRef
public typealias Side = RuneKit.DiffSide
public typealias SplitRow = RuneKit.DiffSplitRow
public typealias DiffLineRef = Headless.DiffLineRef
public typealias DiffLineRange = Headless.DiffLineRange
public typealias DiffVisibleRow = Headless.DiffVisibleRow
public typealias DiffHighlight = Headless.DiffHighlight
public typealias DiffKeyAction = Headless.DiffKeyAction
public typealias DiffState = Headless.DiffState
public typealias DiffStateRef = Headless.DiffStateRef
public typealias DiffActionHandler = Headless.DiffActionHandler
public typealias DiffRowRender<State> = Headless.DiffRowRender<State>
public typealias HeadlessDiff<State> = Headless.Diff<State>

@_exported import func RuneKit.pairLines
@_exported import func RuneKit.ariaDiffRegion
@_exported import func RuneKit.ariaDiffFile
@_exported import func RuneKit.ariaDiffLine

public func parse(_ patch: String) -> [FileDiff] { FileDiff.parse(patch) }
public func parseFolded(_ patch: String, context: Int) -> [FileDiff] { FileDiff.parseFolded(patch, context: context) }
public func wordDiff(_ old: String, _ new: String) -> (old: Range<Int>?, new: Range<Int>?) {
    RuneKit.DiffWords.words(old: old, new: new)
}
