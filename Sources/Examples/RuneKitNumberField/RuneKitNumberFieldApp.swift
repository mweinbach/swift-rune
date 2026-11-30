import Foundation
import Rune
import RuneKit

/// Editable number fields: a bounded whole-number interval next to an optional decimal field
/// (`crates/rune-kit/examples/number_field.rs`).
public struct NumberFieldDemoState: Sendable, Equatable {
    public var interval: NumberFieldState
    public var threshold: NumberFieldState

    public init(
        interval: NumberFieldState = NumberFieldState(15.0),
        threshold: NumberFieldState = .empty()
    ) {
        self.interval = interval
        self.threshold = threshold
    }
}

@main
public enum RuneKitNumberFieldApp {
    public static func view(_ s: NumberFieldDemoState, _ cx: inout Cx<NumberFieldDemoState>) -> El<NumberFieldDemoState> {
        let k = Kit.neutral(dark: true)
        let intervalSummary: String = s.interval.asInt64.map { "\($0) s" } ?? "unset"
        let thresholdSummary: String = s.threshold.value.map { "\($0)" } ?? "auto (empty)"
        return col()
            .wFull()
            .hFull()
            .p(24.0)
            .gap(16.0)
            .bg(k.c.page)
            .child(
                row()
                    .wFull()
                    .gap(16.0)
                    .child(
                        Field<NumberFieldDemoState>()
                            .label("Poll interval")
                            .suffix("Whole seconds between 1 and 60.")
                            .control(
                                NumberField<NumberFieldDemoState>(s.interval)
                                    .label("Poll interval")
                                    .range(1.0...60.0)
                                    .step(1.0)
                                    .pageStep(5.0)
                                    .integer()
                                    .allowEmpty(false)
                                    .suffix("s")
                                    .stepper(true)
                                    .width(nil)
                                    .onEdit(\.interval)
                                    .build(k, cx: cx)
                                    .key("interval")
                            )
                            .build(k)
                    )
                    .child(
                        Field<NumberFieldDemoState>()
                            .label("Alert threshold")
                            .suffix("Leave empty for automatic; 0 is distinct from empty.")
                            .control(
                                NumberField<NumberFieldDemoState>(s.threshold)
                                    .label("Alert threshold")
                                    .placeholder("Auto")
                                    .step(0.25)
                                    .decimals(2)
                                    .stepper(true)
                                    .width(nil)
                                    .onEdit(\.threshold)
                                    .build(k, cx: cx)
                                    .key("threshold")
                            )
                            .build(k)
                    )
            )
            .child(
                text("Interval: \(intervalSummary)  |  Threshold: \(thresholdSummary)")
                    .font(k.ty.uiCompact)
                    .color(k.c.textMuted)
            )
    }

    public static func makeApp() -> App<NumberFieldDemoState> {
        App(
            "Number field",
            size: Vec2(520.0, 180.0),
            init: { NumberFieldDemoState() },
            view: view
        )
    }

    public static func main() throws {
        try makeApp().run()
    }
}
