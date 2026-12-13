/// Unstyled controls share identity with RuneKit.Headless. Export the behavior
/// types alone, so importing RuneHeadless never selects a styled control.
import RuneKit

public typealias Headless = RuneKit.Headless
public typealias Acts<State> = RuneKit.Acts<State>
public typealias Grip<T: Sendable> = RuneKit.Grip<T>
public typealias Button<State> = Headless.Button<State>
public typealias Toggle<State> = Headless.Toggle<State>
public typealias Switch<State> = Headless.Switch<State>
public typealias Checkbox<State> = Headless.Checkbox<State>
public typealias Disclosure<State> = Headless.Disclosure<State>
public typealias DisclosurePhase = Headless.DisclosurePhase
public typealias DisclosureEvent = Headless.DisclosureEvent
public typealias DisclosureEffect = Headless.DisclosureEffect
public typealias DisclosureState = Headless.DisclosureState
public typealias Dismiss<State> = Headless.Dismiss<State>
public typealias FloatingPlacement = Headless.FloatingPlacement
public typealias FloatingRect = Headless.FloatingRect
public typealias ListNav = Headless.ListNav
public typealias RovingAxis = Headless.RovingAxis
public typealias RovingFocus = Headless.RovingFocus
public typealias RovingOutcome = Headless.RovingOutcome
public typealias ListboxItemState = Headless.ListboxItemState
public typealias ListboxItem<State> = Headless.ListboxItem<State>
public typealias MenuItem<State> = Headless.MenuItem<State>
public typealias Listbox<State> = Headless.Listbox<State>
public typealias Menu<State> = Headless.Menu<State>
public typealias Popover<State> = Headless.Popover<State>
public typealias TabActivation = Headless.TabActivation
public typealias TabState = Headless.TabState
public typealias TabItem<State> = Headless.TabItem<State>
public typealias Tabs<State> = Headless.Tabs<State>
public typealias EditActs<State> = Headless.EditActs<State>
public typealias FieldGroup<State> = Headless.FieldGroup<State>
public typealias TextField<State> = Headless.TextField<State>
public typealias SliderSpec = Headless.SliderSpec
public typealias Slider<State> = Headless.Slider<State>
public typealias SliderChangeHandler = Headless.SliderChangeHandler
public typealias RangeHandle = Headless.RangeHandle
public typealias RangeSliderSpec = Headless.RangeSliderSpec
public typealias RangeSlider<State> = Headless.RangeSlider<State>
public typealias RangeSliderChangeHandler = Headless.RangeSliderChangeHandler
public typealias NumberField<State> = Headless.NumberField<State>
public typealias NumberFieldWiring<State> = RuneKit.NumberFieldWiring<State>
public typealias NumberFieldState = RuneKit.NumberFieldState
public typealias NumberFieldSpec = RuneKit.NumberFieldSpec
public typealias NumberFieldLens = RuneKit.NumberFieldLens
public typealias NumberFieldValueHandler = RuneKit.NumberFieldValueHandler
public typealias NumberFieldTextHandler = RuneKit.NumberFieldTextHandler
public typealias NumberFieldScrubHandler = RuneKit.NumberFieldScrubHandler
public typealias NumberFieldScrubTextHandler = RuneKit.NumberFieldScrubTextHandler
public typealias NumberFieldCodec = RuneKit.NumberFieldCodec
public typealias NumberDraftKind = RuneKit.NumberDraftKind
public typealias NumberDraftState = RuneKit.NumberDraftState
public typealias NumberDraftEvent = RuneKit.NumberDraftEvent
public typealias NumberDraftEffect = RuneKit.NumberDraftEffect
public typealias NumberCommitOutcome = RuneKit.NumberCommitOutcome
public typealias NumberScrubState = RuneKit.NumberScrubState
public typealias NumberScrubContext = RuneKit.NumberScrubContext
public typealias NumberScrubEvent = RuneKit.NumberScrubEvent
public typealias NumberScrubEffect = RuneKit.NumberScrubEffect
public typealias ScrubPhase = RuneKit.ScrubPhase
public typealias CodecScrubState = RuneKit.CodecScrubState
public typealias CodecScrubContext = RuneKit.CodecScrubContext
public typealias CodecScrubEffect = RuneKit.CodecScrubEffect
public typealias CodecDraft = RuneKit.CodecDraft
public typealias CodecCommitOutcome = RuneKit.CodecCommitOutcome
public typealias Int64Codec = RuneKit.Int64Codec
public typealias UInt64Codec = RuneKit.UInt64Codec
public typealias Uint64Codec = RuneKit.Uint64Codec
public typealias FixedDecimalCodec = RuneKit.FixedDecimalCodec
@_exported import func RuneKit.stepNumberDraft
@_exported import func RuneKit.stepNumberScrub
@_exported import func RuneKit.stepCodecScrub
@_exported import func RuneKit.normalizeNumberScrubRate
@_exported import func RuneKit.numberNormalizeZero
@_exported import func RuneKit.numberRoundToDecimals
@_exported import func RuneKit.numberFormat
@_exported import func RuneKit.numberParseDraft
@_exported import func RuneKit.numberParseCommit
@_exported import func RuneKit.applyCodecInputChange
@_exported import func RuneKit.applyCodecScrub
@_exported import func RuneKit.commitCodec
@_exported import func RuneKit.restoreCodecScrub
@_exported import func RuneKit.setCodecNumeric
@_exported import func RuneKit.stepCodecBy
@_exported import let RuneKit.numberDefaultScrubRate
@_exported import let RuneKit.numberScrubDeadZone
