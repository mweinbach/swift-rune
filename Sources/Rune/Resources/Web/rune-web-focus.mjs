// The host owns sequential focus outside an inline canvas. Use the canvas
// as the single entry and exit stop, leaving DOM order (including Shadow DOM,
// positive tabindex, inert subtrees and browser chrome) to the browser.
export function activeElementIn(canvas) {
    const root = canvas.getRootNode?.();
    let element = root?.activeElement ?? canvas.ownerDocument.activeElement;
    while (element?.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
    return element;
}

function targetOf(event) {
    return event.composedPath?.()[0] ?? event.target;
}

export function mountHostFocus(canvas, mirror, signal, send, editor, menuOpen,
    isNativeView = () => false, nativeLayer = () => null) {
    const doc = canvas.ownerDocument;
    const active = () => activeElementIn(canvas);
    let previous = null, focused = false, exiting = false, pending = null, shift = false;
    let restoreTimer, enterTimer, saved;
    function owns(target) {
        for (let el = target; el; el = el.getRootNode?.()?.host) {
            if (el === canvas || el === editor() || isNativeView(el) || mirror?.contains(el)) return true;
        }
        return false;
    }
    const clipboard = target => target?.hasAttribute?.('data-rune-clipboard');
    const host = target => target && target !== doc.body && target !== doc.documentElement &&
        !owns(target) && !clipboard(target) && target.isConnected !== false && !target.inert &&
        !target.disabled && typeof target.focus === 'function';
    function remember(target = active()) {
        if (host(target) && !menuOpen()) previous = target;
    }
    function release() {
        if (exiting) return;
        const prior = previous;
        previous = null;
        const current = active();
        if (signal.aborted || host(current) || clipboard(current) || menuOpen()) return;
        if (host(prior)) {
            try { prior.focus({preventScroll:true}); } catch {}
            if (active() === prior) return;
        }
        if (owns(current)) current.blur?.();
    }

    // The mirror and native-view layer can contain their own sequential stops.
    // Hide them from just this default Tab action. Restore each original value
    // before entry, even if the enclosing app had already made a layer inert.
    function restore() {
        clearTimeout(restoreTimer);
        if (saved) for (const [node, inert] of saved) node.inert = inert;
        saved = null;
        exiting = false;
    }
    function suspend() {
        saved ??= [mirror, nativeLayer()].filter(Boolean).map(node => [node, Boolean(node.inert)]);
        for (const [node] of saved) node.inert = true;
        clearTimeout(restoreTimer);
        restoreTimer = setTimeout(restore, 0);
    }
    function handoff() {
        previous = null;
        exiting = true;
        const before = active();
        try { canvas.focus({preventScroll:true}); } catch {}
        if (before && before !== canvas && active() === before) before.blur?.();
        suspend();
    }
    function clearPending() {
        clearTimeout(enterTimer);
        pending = null;
    }

    const capture = {signal, capture:true};
    doc.addEventListener('keydown', event => {
        shift = event.shiftKey;
        clearPending();
        if (event.key !== 'Tab' || event.ctrlKey || event.metaKey || event.altKey ||
            event.defaultPrevented || event.isComposing || menuOpen() || owns(targetOf(event))) return;
        pending = Boolean(event.shiftKey);
        enterTimer = setTimeout(clearPending, 0);
        suspend();
    }, capture);
    doc.addEventListener('keyup', event => { shift = event.shiftKey; }, capture);
    doc.addEventListener('pointerdown', () => { clearPending(); restore(); }, capture);
    canvas.addEventListener('focus', event => {
        const direction = pending;
        clearPending();
        if (exiting) return;
        restore();
        remember(event.relatedTarget);
        if (focused || editor() || menuOpen()) return;
        // Browser chrome can enter a page without a DOM keydown.
        const backward = direction ?? (event.relatedTarget == null && canvas.matches?.(':focus-visible') ? shift : null);
        if (backward !== null) send({kind:'tab_enter', backward});
    }, {signal});
    doc.addEventListener('focusin', event => {
        if (owns(targetOf(event))) remember(event.relatedTarget);
    }, capture);
    doc.addEventListener('focusout', event => {
        if (exiting || !owns(targetOf(event)) || owns(event.relatedTarget) || clipboard(event.relatedTarget)) return;
        queueMicrotask(() => {
            const current = active();
            if (exiting || signal.aborted || doc.hasFocus?.() === false || menuOpen() || owns(current) || clipboard(current)) return;
            if (host(current)) previous = null;
            // Text proxies have their own keyed blur and composition reconciliation.
            if (focused && !editor()) send({kind:'canvasBlur'});
        });
    }, capture);
    signal.addEventListener('abort', () => { clearPending(); restore(); }, {once:true});
    return {
        remember, release,
        get focused() { return focused; },
        get exiting() { return exiting; },
        sync(next, event, used) {
            const was = focused;
            focused = Boolean(next);
            const tab = event?.kind === 'key' && event.key === 'Tab' && !event.ctrl && !event.cmd && !event.alt;
            const nativeTab = event?.kind === 'native_view_focus' && event.event === 'tabbed_out';
            if (!focused && !menuOpen() && ((tab && !used) || (nativeTab && used))) {
                handoff();
            } else if (was && !focused && owns(active()) && !editor()) {
                release();
            }
        },
        activate() {
            if (!focused || menuOpen() || editor() || owns(active())) return;
            remember();
            canvas.focus({preventScroll:true});
        },
        escape(event, used) {
            if (used || menuOpen() || event.key !== 'Escape' || event.ctrl || event.cmd || event.alt) return used;
            if (focused) send({kind:'canvasBlur', escape:true});
            if (focused) return true; // The blur or exit hook redirected the key.
            if (owns(active())) release();
            return false;
        }
    };
}
