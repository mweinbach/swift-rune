#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune

/// Bind each date or time column separately while reporting a single civil
/// value. Finish the value edit before invoking the application callback so
/// the callback can read, replace, or reset the composite picker.
struct WheelColumns<State, Model, Value> {
    let model: Model
    let lens: Headless.Lens<Model>?
    let change: ((inout State, Value, inout Tx) -> Void)?
    let style: WheelStyle
    let keys: [String]

    func column<Option: Equatable>(
        _ kit: Kit, _ column: Int, _ path: WritableKeyPath<Model, WheelPickerState>,
        _ items: [WheelOption<Option>], _ value: Option, label: String,
        looping: Bool, tabular: Bool = true,
        edit: @escaping (inout Model, Option) -> Value,
        fallback: @escaping (Option) -> Value
    ) -> El<State> {
        var picker = WheelPicker<State, Option>(model[keyPath: path], items)
            .key(keys[column]).value(value).label(label).looping(looping).tabularNums(tabular)
        picker.wheelStyle = style
        picker.horizontalKey = wheelColumnFocus(keys, column)
        if let lens { picker = picker.onEdit(lens: lens.appending(path)) }
        return picker.onChangeTx { [change, lens] app, option, tx in
            let next = lens?.update(&app) { edit(&$0, option) } ?? fallback(option)
            change?(&app, next, &tx)
        }.build(kit)
    }
}

func twoDigitWheelLabel(_ value: UInt8) -> String {
    value < 10 ? "0\(value)" : String(value)
}
#endif
