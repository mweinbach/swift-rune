// Full-window canvases have a stable layout viewport, even when the keyboard
// changes visualViewport. Editors in embedded and document canvases scroll
// with the page and do not participate in this translation.
export function keyboardShift(caret, visual, appHandlesKeyboard) {
    if (!caret || !visual || appHandlesKeyboard || visual[3] > 1.01) return 0;
    const [top, bottom, height] = visual;
    const y = caret[1], h = caret[3];
    if (![top, bottom, height, y, h].every(Number.isFinite) || bottom <= top || height - bottom <= 1) return 0;
    const pad = 16;
    return Math.max(0, Math.min(y + h + pad - bottom, y - top - pad, height - bottom));
}

export function mountWindowKeyboard(canvas, signal, pressed, onShift) {
    const win = canvas.ownerDocument.defaultView;
    const original = canvas.style.translate;
    let visual, caret, appHandlesKeyboard = false, resetting = false, shift = 0;
    function correctScroll() {
        if (!appHandlesKeyboard || resetting || signal.aborted || pressed() ||
            !Number.isFinite(win.scrollY) || Math.abs(win.scrollY) <= 0.5) return;
        resetting = true;
        try { win.scrollTo(0, 0); }
        finally { resetting = false; }
    }
    function update() {
        if (signal.aborted || pressed()) return;
        correctScroll();
        const next = keyboardShift(caret, visual, appHandlesKeyboard);
        if (Math.abs(next - shift) < 0.5 && (next === 0) === (shift === 0)) return;
        shift = next;
        // Preserve the transform used by the surrounding page and a11y scaler.
        const translate = shift > 0 ? '0 ' + -shift + 'px' : '';
        canvas.style.translate = translate || original;
        onShift(translate);
    }
    win.addEventListener('scroll', correctScroll, {passive: true, signal});
    signal.addEventListener('abort', () => {
        if (shift !== 0) {
            canvas.style.translate = original;
            onShift('');
        }
    }, {once: true});
    return {
        viewport(value) { visual = value; update(); },
        sync(field) {
            caret = field?.caret;
            if (field) appHandlesKeyboard = !!field.appHandlesKeyboard;
            update();
        },
        update
    };
}
