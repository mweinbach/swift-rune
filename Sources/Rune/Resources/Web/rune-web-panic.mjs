// Browser health events for a recoverable Swift panic or a terminal Wasm trap.
const reactors = new WeakMap();

function state(memory) {
    let entry = reactors.get(memory);
    if (!entry) reactors.set(memory, entry = { targets: new Set(), cleanups: new Set(), failure: null, detail: null, cleaning: false });
    return entry;
}

export function dispatchPanic(canvas, message, location, phase) {
    const win = canvas?.ownerDocument?.defaultView ?? globalThis.window;
    const target = canvas ?? win;
    const element = canvas ?? win?.document?.documentElement ?? globalThis.document?.documentElement;
    const EventType = win?.CustomEvent ?? globalThis.CustomEvent;
    try {
        element?.setAttribute?.('data-rune-panicked', 'true');
        if (!target?.dispatchEvent || !EventType) return false;
        const event = new EventType('runepanic', {
            bubbles: true, cancelable: true,
            detail: {
                message: typeof message === 'string' ? message : '',
                location: typeof location === 'string' ? location : null,
                phase: typeof phase === 'string' ? phase : 'update'
            }
        });
        return target.dispatchEvent(event) === false || event.defaultPrevented;
    } catch (error) {
        globalThis.console?.error?.(error);
        return false;
    }
}

// Swift can publish the message before fatalError traps. Defer event delivery
// until the call has returned to JavaScript to avoid reentering a failed guest.
export function recordPanic(memory, message, location, phase) {
    const entry = state(memory);
    entry.detail ??= {message, location: location || null, phase: phase || null};
}

function phaseFor(name) {
    if (/^rune_web_(scene|frame|cpu_frame)$/.test(name)) return 'view';
    if (name === 'rune_web_event') return 'handler';
    if (name === 'rune_web_poll') return 'poll';
    return 'update';
}

// Cleanup must only touch JavaScript. A trap can happen while Swift holds the
// window, so no listener or disposer may call back into the failed reactor.
export function registerRunePanicCleanup(memory, cleanup) {
    const entry = state(memory);
    entry.cleanups.add(cleanup);
    return () => entry.cleanups.delete(cleanup);
}

function teardown(entry) {
    entry.cleaning = true;
    const pending = [...entry.cleanups];
    entry.cleanups.clear();
    entry.targets.clear();
    try {
        for (const cleanup of pending) {
            try { cleanup(); }
            catch (error) { globalThis.console?.error?.('Rune listener cleanup failed', error); }
        }
    } finally {
        entry.cleaning = false;
    }
}

export function guardRuneExports(exports, canvas) {
    if (!exports.memory) return exports;
    const entry = state(exports.memory);
    const guarded = {};
    for (const [name, original] of Object.entries(exports)) {
        if (typeof original !== 'function') { guarded[name] = original; continue; }
        guarded[name] = (...args) => {
            if (name === 'rune_web_dispose') {
                entry.targets.delete(canvas);
                if (entry.failure) return;
            }
            if (entry.cleaning) return 0;
            if (entry.failure) throw entry.failure;
            try { return original(...args); }
            catch (error) {
                if (!entry.failure && (entry.detail || error instanceof WebAssembly.RuntimeError)) {
                    entry.failure = error;
                    const info = entry.detail ?? {};
                    const message = info.message ?? error.message;
                    const phase = info.phase ?? phaseFor(name);
                    const location = info.location ?? null;
                    try {
                        const targets = [...entry.targets].map(resolve => resolve()).filter(Boolean);
                        for (const node of targets) node.setAttribute?.('data-rune-panicked', 'true');
                        dispatchPanic(targets[0] ?? canvas?.(), message, location, phase);
                    } finally {
                        teardown(entry);
                    }
                    globalThis.console?.error?.('rune panicked (' + phase + ')' +
                        (location ? ' at ' + location : '') + (message ? ': ' + message : ''), error);
                }
                throw error;
            }
        };
    }
    if (canvas) {
        entry.targets.add(canvas);
        guarded.rune_web_dispose ??= () => { entry.targets.delete(canvas); };
    }
    return guarded;
}
