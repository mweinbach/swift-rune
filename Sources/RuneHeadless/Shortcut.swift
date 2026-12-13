import RuneKit
@_exported import let RuneKit.DEFAULT_PLACEHOLDER
@_exported import let RuneKit.DEFAULT_RECORDING_PLACEHOLDER
@_exported import let RuneKit.DEFAULT_RECORDING_DESCRIPTION
@_exported import func RuneKit.shortcutErrorMessage
@_exported import func RuneKit.shortcutRejectionMessage

public typealias ShortcutRecorderState = RuneKit.ShortcutRecorderState
public typealias ShortcutChord = RuneKit.ShortcutChord
public typealias ShortcutModifiers = RuneKit.ShortcutModifiers
public typealias ShortcutRejection = RuneKit.ShortcutRejection
public typealias ShortcutStep = RuneKit.ShortcutStep
public typealias ShortcutAccess<State> = Headless.ShortcutAccess<State>
public typealias ShortcutChange<State> = Headless.ShortcutChange<State>
public typealias ShortcutValidate<State> = Headless.ShortcutValidate<State>
public typealias ShortcutChangeHandler = Headless.ShortcutChangeHandler
public typealias ShortcutValidateHandler = Headless.ShortcutValidateHandler
public typealias ShortcutRecorder<State> = Headless.ShortcutRecorder<State>
public typealias ErasedShortcutRecorder<State> = Headless.ErasedShortcutRecorder<State>
