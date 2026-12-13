import Rune

/// Changing a slider or swatch replaces both field drafts. Typing a complete
/// code previews it without rewriting the editor, so selections, shorthand
/// and letter case survive until the user submits or leaves the field.
internal struct ColorPickerWiring {
    let live: ColorChannel<Hsv>
    let change: Headless.Notify<Hsv>?
    let commit: Headless.Notify<Hsv>?
    let cancel: Headless.Notify<Hsv>?
    let hex: EditLens?
    let inputs: Headless.Lens<ColorInputState>?

    func emit(_ state: inout StateAccess, _ color: Hsv, _ outcome: ColorOutcome, _ tx: inout Tx) {
        live.set(color)
        hex?.tryCall(&state) { syncHex(&$0, color) }
        inputs?.call(&state) { $0.sync(color) }
        change?.call(&state, color, &tx)
        switch outcome {
        case .live: break
        case .commit: commit?.call(&state, color, &tx)
        case .cancel: cancel?.call(&state, color, &tx)
        }
    }

    func formatToggle<State>(_ button: Button<State>, _ lens: Headless.Lens<ColorInputState>) -> Button<State> {
        button.onPress(.fromErased { [live] state, _ in
            lens.call(&state) {
                $0.sync(live.get())
                $0.toggleFormat()
            }
        })
    }

    func wireHex<State>(_ field: TextInput<State>) -> TextInput<State> {
        let lens: EditLens
        if let inputs {
            lens = .fromErased(get: { inputs.call(&$0).hex }, set: { state, edit in
                inputs.call(&state) { $0.hex = edit }
            })
        } else if let hex {
            lens = hex
        } else {
            return field
        }
        return field.onEditLens(lens)
            .onChangeHandler(.fromErased { state, tx in
                let current = live.get()
                inputs?.call(&state) { stepHex(&$0.hexDraft, .edited) }
                guard let text = lens.tryCall(&state)?.text, let parsed = Hsv.fromHex(text) else { return }
                let next = parsed.keepHue(from: current)
                guard next.hex() != current.hex() else { return }
                inputs?.call(&state) { $0.syncRGB(next) }
                live.set(next)
                change?.call(&state, next, &tx)
            })
            .onSubmitHandler(commitHex(lens, force: true))
            .onBlurHandler(commitHex(lens, force: false))
    }

    private func commitHex(_ lens: EditLens, force: Bool) -> TxHandler {
        .fromErased { state, tx in
            let current = live.get()
            let parsed: Hsv?
            if let inputs {
                parsed = inputs.call(&state) { value -> Hsv? in
                    guard !stepHex(&value.hexDraft, .commitAsked(force: force)).isEmpty else { return nil }
                    let color = Hsv.fromHex(value.hex.text)?.keepHue(from: current)
                    let code = (color ?? current).hex()
                    if value.hex.text != code { value.hex.replaceText(code) }
                    if let color { value.syncRGB(color) }
                    stepHex(&value.hexDraft, .settled)
                    return color
                }
            } else {
                parsed = lens.tryCall(&state) { edit -> Hsv? in
                    guard force || edit.text != current.hex() else { return nil }
                    let color = Hsv.fromHex(edit.text)?.keepHue(from: current)
                    edit.replaceText((color ?? current).hex())
                    return color
                } ?? nil
            }
            guard let parsed else { return }
            live.set(parsed)
            if parsed.hex() != current.hex() { change?.call(&state, parsed, &tx) }
            commit?.call(&state, parsed, &tx)
        }
    }

    func wireRGB<State>(
        _ field: NumberField<State>, _ lens: Headless.Lens<ColorInputState>, _ channel: Int
    ) -> NumberField<State> {
        let numeric = NumberFieldLens.fromErased(
            get: { lens.call(&$0).rgb[channel] },
            set: { state, field in lens.call(&state) { $0.rgb[channel] = field } }
        )
        func handler(committing: Bool) -> NumberFieldValueHandler {
            .fromErased { state, value, tx in
                guard let value else { return }
                let current = live.get()
                let (r, g, b) = current.toSRGB8()
                var rgb = [r, g, b]
                let component = clampChannelU8(value)
                let changed = rgb[channel] != component
                guard committing || changed else { return }
                rgb[channel] = component
                let next = changed ? Hsv.fromSRGB8(rgb[0], rgb[1], rgb[2]).keepHue(from: current) : current
                live.set(next)
                lens.call(&state) { $0.syncHex(next) }
                (committing ? commit : change)?.call(&state, next, &tx)
            }
        }
        return field.onEditLens(numeric)
            .onChangeHandler(handler(committing: false))
            .onCommitHandler(handler(committing: true))
    }
}
