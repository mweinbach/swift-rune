// Imports resolve their memory lazily; wrappers around an instance share the host of that memory.
const hosts = new WeakMap();

export function wakeRuneBrowser(memory, delay = 0) {
    const clocks = hosts.get(memory);
    if (!clocks) return;
    if (delay !== -1) {
        for (const request of clocks.keys()) request(delay);
        return;
    }
    // A Live publication can happen inside the frame currently drawing.
    // Wait until Swift returns before checking which canvases still need it.
    if (clocks.liveQueued) return;
    clocks.liveQueued = true;
    queueMicrotask(() => {
        clocks.liveQueued = false;
        for (const [request, pending] of clocks) if (pending()) request(0);
    });
}

// Visibility belongs to the document, but intersection belongs to each
// canvas. An observer can deliver queued records even after disconnection.
export function mountRuneCanvasCoverage(canvas, wasm, frames, surfaceChanged) {
    const doc = canvas.ownerDocument;
    let hidden = !!doc.hidden, offscreen = false, suspended = false, surfaceBlocked = false;
    let closed = false, covered = hidden, surfaceCovered = hidden;
    function sync() {
        if (closed) return;
        // A transient swap-chain failure blocks frame submission but is not
        // an instruction to free the context during acquisition retries.
        const nextSurface = hidden || offscreen || suspended;
        let repaint = false;
        if (nextSurface !== surfaceCovered) {
            surfaceCovered = nextSurface;
            repaint = surfaceChanged?.(surfaceCovered) ?? false;
        }
        const next = surfaceCovered || surfaceBlocked;
        if (covered === next) return;
        covered = next;
        const dirty = wasm.rune_web_occluded?.(covered ? 1 : 0);
        frames.setCovered(covered, repaint || dirty !== 0);
    }
    if (covered) wasm.rune_web_occluded?.(1);
    let observer;
    const Observer = doc.defaultView?.IntersectionObserver;
    if (Observer && wasm.rune_web_occluded && wasm.rune_web_poll_hidden) {
        observer = new Observer(entries => {
            if (closed) return;
            for (const entry of entries) {
                if (entry.target === canvas) offscreen = !entry.isIntersecting;
            }
            sync();
        });
        observer.observe(canvas);
    }
    return {
        get surfaceCovered() { return surfaceCovered; },
        setSuspended(value) { suspended = !!value; sync(); },
        setHidden(value) { hidden = !!value; sync(); },
        setSurfaceBlocked(value) { surfaceBlocked = !!value; sync(); },
        dispose() { closed = true; observer?.disconnect(); }
    };
}

// Compare elapsed calendar and monotonic time across tab suspension. A
// time-zone change takes precedence over a coincident clock correction.
export function sampleWallClock() {
    return {wall: Date.now(), mono: performance.now(), zone: new Date().getTimezoneOffset()};
}

export function clockChange(before, after) {
    if (before.zone !== after.zone) return 'time_zone';
    const elapsed = after.wall - before.wall;
    const drift = Math.abs(elapsed - (after.mono - before.mono));
    if (!Number.isFinite(drift) || drift < 2000) return null;
    return elapsed < 0 ? 'system_clock' : 'significant_time';
}

// At rest the page owns neither a timer nor a requestAnimationFrame. A timer wakes the next
// display frame; continuous motion re-arms directly at the display's own refresh rate.
export function mountRuneFrameClock(memory, draw, nextDelay, clock, livePending = () => true,
                                    {pollHidden, pollVisible, hidden = false} = {}) {
    let active = false, rendering = false, appPending = false, resizePending = false;
    let covered = !!hidden && typeof pollHidden === 'function';
    let epoch = 0;
    let frame = null, timer = null, due = Infinity;

    function clearTimer() {
        if (timer !== null) clearTimeout(timer);
        timer = null;
    }

    // An expired setTimeout followed by rAF can miss the desired vsync by a whole refresh.
    // Ask for display callbacks near the deadline and leave WASI asleep through early ones.
    const lead = 1000 / 60 + 1;
    function arm() {
        if (frame !== null) return;
        clearTimer();
        const remaining = due - clock();
        const ticket = ++epoch;
        if (covered) {
            timer = setTimeout(() => {
                if (ticket !== epoch) return;
                if (clock() + 0.5 < due) arm();
                else runCovered();
            }, Math.max(0, Math.min(0x7fffffff, Math.ceil(remaining))));
        } else if (pollVisible && remaining > lead) {
            // Long deadlines may be a quiet app poll or the idle rest sweep.
            // Resolve those on the timer before reserving a display callback.
            timer = setTimeout(() => {
                if (ticket !== epoch) return;
                timer = null;
                if (clock() + 0.1 < due) { arm(); return; }
                due = Infinity;
                prepareVisible();
            }, Math.min(0x7fffffff, Math.ceil(remaining)));
        } else if (remaining <= lead) {
            frame = requestAnimationFrame(() => { if (ticket === epoch) display(); });
        } else {
            timer = setTimeout(() => { if (ticket === epoch) arm(); },
                               Math.min(0x7fffffff, Math.ceil(remaining - lead)));
        }
    }

    function request(delay = 0) {
        if (!active || rendering || !Number.isFinite(delay)) return;
        const when = delay <= 0 ? -Infinity : clock() + delay * 1000;
        if (when >= due) return;
        due = when;
        arm();
    }

    // A display-scale change can arrive through matchMedia, the window and
    // ResizeObserver in the same turn. Use the last measurement, and let a
    // display callback that has already drawn it consume the request.
    function resize() {
        if (!active || rendering || resizePending) return;
        if (covered) { request(); return; }
        resizePending = true;
        queueMicrotask(() => {
            if (!resizePending) return;
            cancelScheduled();
            render();
        });
    }

    function prepareVisible() {
        if (!active || covered) return;
        rendering = true;
        let delay;
        try { delay = pollVisible(); } finally { rendering = false; }
        if (active) request(delay);
    }

    function wake(delay) {
        if (!pollVisible || covered || delay > 0) { request(delay); return; }
        // An import can wake the host while Swift still owns its shared
        // memory buffer. Defer the app-only poll to the end of this turn.
        if (!active || appPending || (frame !== null && due === -Infinity)) return;
        appPending = true;
        queueMicrotask(() => {
            if (!appPending) return;
            appPending = false;
            if (frame === null || due !== -Infinity) prepareVisible();
        });
    }

    function display() {
        frame = null;
        if (!active) return;
        if (clock() + (pollVisible ? 0.1 : 0.5) < due) { arm(); return; }
        const timed = Number.isFinite(due);
        due = Infinity;
        if (pollVisible && timed) {
            const delay = pollVisible();
            if (!active) return;
            if (delay > 0) { request(delay); return; }
        }
        render();
    }

    function render() {
        resizePending = false;
        rendering = true;
        try { draw(); } finally { rendering = false; }
        // Drawing can itself discover an unavailable surface. Enter
        // covered polling even when the visible frame had no deadline.
        if (active) request(covered ? 0 : nextDelay());
    }

    // A hidden document can leave an already requested rAF suspended
    // indefinitely. Service its poll deadlines without submitting pixels.
    function runCovered() {
        timer = null;
        if (!active || !covered) return;
        due = Infinity;
        rendering = true;
        let delay;
        try { delay = pollHidden(); } finally { rendering = false; }
        if (active && covered && Number.isFinite(delay)) request(Math.max(1 / 60, delay));
    }

    function setCovered(value, redraw = true) {
        value = !!value && typeof pollHidden === 'function';
        if (covered === value) return;
        covered = value;
        if (!active) return;
        // A queued rAF from the old visibility epoch must not steal
        // the deadline or draw into a covered canvas.
        cancelScheduled();
        request(covered || redraw ? 0 : nextDelay());
    }

    function pause() {
        active = false;
        cancelScheduled();
    }

    function cancelScheduled() {
        epoch++;
        resizePending = false;
        appPending = false;
        due = Infinity;
        if (frame !== null) cancelAnimationFrame(frame);
        frame = null;
        clearTimer();
    }

    let clocks = hosts.get(memory);
    if (!clocks) hosts.set(memory, clocks = new Map());
    clocks.set(wake, () => active && livePending());
    return {
        request, resize, pause, setCovered,
        start() { pause(); active = true; if (covered) runCovered(); else render(); },
        afterPresentation() { pause(); active = true; request(covered ? 0 : nextDelay()); },
        dispose() {
            pause();
            clocks.delete(wake);
            if (!clocks.size && hosts.get(memory) === clocks) hosts.delete(memory);
        }
    };
}
