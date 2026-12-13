// A replacement must contain complete Unicode scalars. Include the entire
// marked range even if parts of a reconverted word match the model already.
export function fieldReplacement(previous, value, marked, caret) {
    const split = at => at > 0 && at < previous.length
        && previous.charCodeAt(at - 1) >> 10 === 0x36 && previous.charCodeAt(at) >> 10 === 0x37;
    let first = 0;
    while (first < previous.length && first < value.length && previous[first] === value[first]) first++;
    if (split(first)) first--;
    const delta = value.length - previous.length;
    let last = previous.length;
    while (last > first && last + delta > first && previous[last - 1] === value[last + delta - 1]) last--;
    if (split(last)) last++;
    if (marked && caret >= marked.length && value.slice(caret - marked.length, caret) === marked) {
        const begin = caret - marked.length, end = caret - delta;
        if (begin <= end && end <= previous.length && !split(begin) && !split(end)) {
            first = Math.min(first, begin);
            last = value === previous ? end : Math.max(last, end);
        }
    }
    return { start: first, end: last, text: value.slice(first, last + delta) };
}

// Browser IME for an app-painted editor. The proxy contains the IME's
// marked text only. Rune owns the document, its selection and history.
export function mountAppIme(canvas, field, send, isMac) {
    let target = false;
    let enabled = false;
    let caret = null;
    let generation = 0;
    let preedit = null;
    let justEnded = null;

    function reset() {
        generation += 1;
        preedit = null;
        justEnded = null;
    }

    function report(active) {
        const next = target && active;
        if (enabled === next) return;
        enabled = next;
        if (!next) reset();
        send({ kind: 'ime', phase: next ? 'enabled' : 'disabled' });
    }

    function position() {
        const valid = target && caret?.length === 4 && caret.every(Number.isFinite);
        const bounds = valid && canvas.getBoundingClientRect();
        field.style.left = valid ? (bounds.left + caret[0]) + 'px' : '0px';
        field.style.top = valid ? (bounds.top + caret[1] + caret[3] - 1) + 'px' : '0px';
    }

    function mark(text) {
        // DOM Text controls report selection in UTF-16 units. If the browser
        // hasn't populated the control yet, place the caret after the preedit.
        if (!text) {
            if (!preedit) return;
            preedit = null;
            send({ kind: 'ime', phase: 'preedit', text: '' });
            return;
        }
        const offset = index => field.value === text && Number.isInteger(index)
            ? Math.max(0, Math.min(index, text.length)) : text.length;
        const a = offset(field.selectionStart);
        const b = offset(field.selectionEnd);
        const start = Math.min(a, b);
        const end = Math.max(a, b);
        if (preedit?.text === text && preedit.start === start && preedit.end === end) return;
        preedit = { text, start, end };
        send({ kind: 'ime', phase: 'preedit', ...preedit });
    }

    function commit(text) {
        preedit = null;
        if (text) send({ kind: 'ime', phase: 'commit', text });
    }

    return {
        owns(element) { return target && element === field; },
        sync(next) {
            const wasTarget = target;
            target = Boolean(next?.appIme && !next.key && !next.secure);
            if (target !== wasTarget) {
                reset();
                if (!target) report(false);
            }
            caret = next?.caret;
            if (target || wasTarget) position();
        },
        position() { if (target) position(); },
        report,
        start: reset,
        update(text) {
            // Some IMEs send compositionupdate alone. Prefer a same-turn
            // input event when available since its selection is up to date.
            const pending = ++generation;
            queueMicrotask(() => {
                if (pending === generation && target) mark(text ?? '');
            });
        },
        end(event) {
            const text = typeof event.data === 'string' ? event.data : field.value;
            generation += 1;
            field.value = '';
            justEnded = text;
            queueMicrotask(() => { justEnded = null; });
            if (text) commit(text);
            else mark('');
        },
        input(event, composing) {
            generation += 1;
            if (composing || event.isComposing) {
                mark(field.value);
                return;
            }
            const value = field.value;
            field.value = '';
            // Chromium reports an empty inputType for insertFromComposition.
            // Suppress just the trailing copy of this turn's commit.
            if (justEnded !== null && (event.inputType === 'insertFromComposition'
                || (!event.inputType && justEnded === (event.data || value)))) {
                justEnded = null;
                return;
            }
            if (!event.inputType || ['insertText', 'insertReplacementText', 'insertFromComposition'].includes(event.inputType)) {
                commit(event.data || value);
            }
        },
        beforeInput(event) {
            const type = event.inputType;
            if (type === 'insertLineBreak' || type === 'insertParagraph' || type?.startsWith('delete')) {
                const code = type.startsWith('insert') ? 'Enter' : type.endsWith('Forward') ? 'Delete' : 'Backspace';
                event.preventDefault();
                send({ kind: 'key', key: code, code, field: true, isMac, alt: type.includes('Word') });
            } else if ((type === 'insertText' || type === 'insertReplacementText') && event.data && event.cancelable) {
                event.preventDefault();
                commit(event.data);
            }
        }
    };
}
