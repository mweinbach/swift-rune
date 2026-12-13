// Hit boxes arrive in logical window points. Convert client coordinates using the same
// backing-store scale as localPoint in rune-web.mjs, including CSS-resized canvases.
export function clickThroughPointHits(rects, x, y) {
    if (!Number.isFinite(x) || !Number.isFinite(y)) return false;
    for (let i = 0; i + 3 < rects.length; i += 4) {
        if (x >= rects[i] && x < rects[i + 2] && y >= rects[i + 1] && y < rects[i + 3]) return true;
    }
    return false;
}

// A first tap or wheel can arrive with no preceding hover. Route that event through the
// ordinary canvas listener, then own the entire pointer sequence even outside the hit box.
export function mountClickThrough(canvas, mirror, signal, localPoint, leave, autoscroll = () => false) {
    const doc = canvas.ownerDocument, win = doc.defaultView;
    const prior = canvas.style.pointerEvents;
    const pointers = new Set(), touches = new Set();
    let capture = false, rects = [], last, intercept = false, forwarding = false;
    let suppressUntil = 0;
    canvas.style.pointerEvents = 'none';
    const owns = target => target === canvas || mirror?.contains(target) || target?.closest?.('[data-rune-menu]');
    const hits = event => {
        if (autoscroll() || capture || pointers.size || doc.pointerLockElement === canvas) return true;
        const point = event && localPoint(event);
        return point && clickThroughPointHits(rects, point.x, point.y);
    };
    function update(event) {
        if (event) last = {clientX: event.clientX, clientY: event.clientY};
        const next = Boolean(hits(last));
        if (next === intercept) return;
        intercept = next;
        canvas.style.pointerEvents = next ? 'auto' : 'none';
        if (!next) queueMicrotask(() => { if (!signal.aborted && !intercept) leave(); });
    }
    function forward(event) {
        // DOM event constructors read the source event's WebIDL dictionary fields, including
        // modifiers and pointer id. The synchronous redispatch must not be captured twice.
        forwarding = true;
        try {
            const type = event.type === 'wheel' ? win.WheelEvent : win.PointerEvent;
            const copy = new type(event.type, event);
            canvas.dispatchEvent(copy);
            if (copy.defaultPrevented || event.type !== 'wheel') {
                event.preventDefault();
                event.stopPropagation();
            }
        } finally { forwarding = false; }
    }
    function listen(type, fn, passive = false) {
        win.addEventListener(type, event => {
            if (!forwarding) fn(event);
        }, {capture: true, passive, signal});
    }
    listen('pointermove', event => {
        const entering = !intercept;
        update(event);
        if (event.target !== canvas && (pointers.has(event.pointerId) ||
            (entering && intercept && event.pointerType !== 'touch' && !owns(event.target)))) forward(event);
    });
    listen('pointerdown', event => {
        suppressUntil = 0;
        update(event);
        if (event.target !== canvas && (owns(event.target) || !intercept)) return;
        pointers.add(event.pointerId);
        update(event);
        if (event.target !== canvas) forward(event);
    });
    for (const type of ['pointerup', 'pointercancel']) {
        listen(type, event => {
            if (!pointers.delete(event.pointerId)) return;
            if (event.target !== canvas) forward(event);
            if (type === 'pointerup') suppressUntil = performance.now() + 500;
            if (event.pointerType === 'touch') last = undefined;
            update(event.pointerType === 'touch' ? undefined : event);
        });
    }
    // Native compatibility mouse events can still target the host after a forwarded press.
    // Start this window at release so even a long press cannot click the host.
    for (const type of ['mousedown', 'mouseup', 'click', 'auxclick', 'contextmenu']) {
        listen(type, event => {
            if (owns(event.target) || (!pointers.size && performance.now() >= suppressUntil)) return;
            event.preventDefault();
            event.stopPropagation();
            if (type !== 'mousedown' && type !== 'mouseup') suppressUntil = 0;
        });
    }
    // A touch that began on the page keeps the page's touch-action even after pointer capture.
    // Cancel browser panning only for sequences that actually began on a Rune hit.
    listen('touchstart', event => {
        if (owns(event.target)) return;
        for (const touch of event.changedTouches) {
            if (hits(touch)) touches.add(touch.identifier);
        }
        if (touches.size && event.cancelable) event.preventDefault();
    });
    listen('touchmove', event => {
        if (event.cancelable && Array.from(event.changedTouches).some(t => touches.has(t.identifier))) event.preventDefault();
    });
    for (const type of ['touchend', 'touchcancel']) {
        listen(type, event => {
            for (const touch of event.changedTouches) touches.delete(touch.identifier);
        }, true);
    }
    listen('wheel', event => {
        update(event);
        if (intercept && !owns(event.target)) forward(event);
    });
    listen('pointerout', event => {
        if (event.relatedTarget == null) { last = undefined; update(); }
    }, true);
    for (const type of ['dragenter', 'dragover']) listen(type, update, true);
    for (const type of ['scroll', 'resize']) listen(type, () => update(), true);
    function reset() {
        last = undefined;
        suppressUntil = 0;
        capture = false;
        pointers.clear();
        touches.clear();
        update();
    }
    win.addEventListener('blur', reset, {signal});
    doc.addEventListener('visibilitychange', () => { if (doc.hidden) reset(); }, {signal});
    signal.addEventListener('abort', () => { canvas.style.pointerEvents = prior; }, {once: true});
    return snapshot => {
        if (!snapshot) { update(); return; }
        ({capture, rects} = snapshot);
        update();
    };
}
