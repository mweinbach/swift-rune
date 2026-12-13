import RuneKit

public typealias Combobox<State> = Headless.Combobox<State>
public typealias ErasedCombobox<State> = Headless.ErasedCombobox<State>
public typealias ComboboxOption = RuneKit.ComboboxItem
public typealias ComboboxOptionState = RuneKit.ComboboxOptionState
public typealias ComboboxPhase = RuneKit.ComboboxPhase
public typealias ComboboxState = RuneKit.ComboboxState
public typealias ComboboxEvent = RuneKit.ComboboxEvent
public typealias ComboboxEffect = RuneKit.ComboboxEffect
public typealias ComboboxFilter = RuneKit.ComboboxFilter
public typealias ComboboxKeyOutcome = RuneKit.ComboboxKeyOutcome
public typealias ComboboxSearchKeyConfig = RuneKit.ComboboxSearchKeyConfig
public typealias ComboboxSearchKeyOutcome = RuneKit.ComboboxSearchKeyOutcome
public typealias ComboboxFilterFn = RuneKit.ComboboxFilterFn

@_exported import func RuneKit.comboboxOptionKey
@_exported import func RuneKit.comboboxChipKey
@_exported import func RuneKit.comboboxChipRemoveKey
@_exported import func RuneKit.resolveComboboxSelectedLabels
@_exported import func RuneKit.resolveComboboxMultiTriggerValue
@_exported import func RuneKit.handleComboboxSearchKeyWith
@_exported import func RuneKit.scoreComboboxMatch
@_exported import func RuneKit.filterComboboxOptions
@_exported import func RuneKit.toggleCombobox
@_exported import func RuneKit.onComboboxSearchChange
@_exported import func RuneKit.handleComboboxSearchKey
@_exported import func RuneKit.onComboboxOptionHover
@_exported import func RuneKit.comboboxSearchLabel
@_exported import func RuneKit.resolveComboboxTriggerLabel
