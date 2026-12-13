// Dev-only reload state bridge for web builds (`App.devState`, upstream 2f975a394
// `platform/web/dev_state.js`). Stores bounded base64 payloads in `sessionStorage` and exposes
// `window.__runeDevSave` (called by a dev server's reload script right before
// `location.reload()`) plus a `pagehide` listener so manual reloads also carry state across.

const saveCallbacks = new Set();
// A page can start several independent app canvases before any of their save
// hooks mount. The early import identifies a reactor with startup restoration,
// including all of its scoped island exports sharing this memory.
const startupReactors = new WeakSet();
const maxEncodedBytes = 4 * 1024 * 1024;

// Early debug-reactor handshake. Retain only the sized result between calls,
// since allocating its destination in WASM may grow and replace the buffer.
export function createRuneDevStateImports(getMemory) {
    let pending;
    return {
        devStateLength(keyPointer, keyLength) {
            pending = undefined;
            let value;
            if (!keyPointer && !keyLength) {
                value = devStatePathname();
            } else {
                const memory = getMemory();
                const bytes = new Uint8Array(memory.buffer, keyPointer >>> 0, keyLength >>> 0);
                const key = new TextDecoder().decode(bytes);
                if (!/^rune\.dev_state\.v1:[0-9a-f]{32}$/.test(key)) return -1;
                startupReactors.add(memory);
                value = takeDevState(key);
            }
            if (value === undefined || value.length > maxEncodedBytes) return -1;
            const bytes = new TextEncoder().encode(value);
            if (bytes.length > maxEncodedBytes) return -1;
            pending = bytes;
            return bytes.length;
        },
        devStateRead(output, length) {
            const bytes = pending;
            pending = undefined;
            if (bytes === undefined || bytes.length !== length) return 0;
            if (length) new Uint8Array(getMemory().buffer, output >>> 0, length).set(bytes);
            return 1;
        },
    };
}
let activeHook = null;
let pageHideListener = null;

function runSaveCallbacks() {
    for (const cb of [...saveCallbacks]) {
        try {
            cb();
        } catch {}
    }
}

export function devStatePathname() {
    try {
        return typeof globalThis.location?.pathname === 'string'
            ? globalThis.location.pathname
            : '';
    } catch {
        return '';
    }
}

// Reads and immediately clears `key` from `sessionStorage` so a broken snapshot cannot cause a
// crash loop across reloads. Silently returns `undefined` if storage is unavailable or throws.
export function takeDevState(key) {
    try {
        const storage = globalThis.sessionStorage;
        if (!storage) return undefined;
        const value = storage.getItem(key);
        if (value !== null) storage.removeItem(key);
        return value === null ? undefined : value;
    } catch {
        return undefined;
    }
}

// Writes `value` to `sessionStorage` under `key`, silently ignoring quota/security errors.
// On write failure, clears any stale entry under `key` so reload does not restore old state.
export function writeDevState(key, value) {
    try {
        const storage = globalThis.sessionStorage;
        if (!storage) return false;
        storage.setItem(key, value);
        return true;
    } catch {
        clearDevState(key);
        return false;
    }
}

export function clearDevState(key) {
    try {
        globalThis.sessionStorage?.removeItem(key);
    } catch {}
}

// Registers `callback` for `window.__runeDevSave` and `pagehide`, returning a dispose function
// that unregisters it and removes the global hook and listener once no callbacks remain.
export function installDevStateSave(callback) {
    saveCallbacks.add(callback);
    if (!activeHook) {
        activeHook = () => {
            runSaveCallbacks();
        };
        try {
            globalThis.__runeDevSave = activeHook;
        } catch {}
    }
    if (!pageHideListener && typeof globalThis.addEventListener === 'function') {
        pageHideListener = () => {
            runSaveCallbacks();
        };
        try {
            globalThis.addEventListener('pagehide', pageHideListener);
        } catch {
            pageHideListener = null;
        }
    }
    let disposed = false;
    return () => {
        if (disposed) return;
        disposed = true;
        saveCallbacks.delete(callback);
        if (saveCallbacks.size === 0) {
            if (activeHook) {
                try {
                    if (globalThis.__runeDevSave === activeHook) {
                        delete globalThis.__runeDevSave;
                    }
                } catch {}
                activeHook = null;
            }
            if (pageHideListener && typeof globalThis.removeEventListener === 'function') {
                try {
                    globalThis.removeEventListener('pagehide', pageHideListener);
                } catch {}
                pageHideListener = null;
            }
        }
    };
}

// Swift reactor glue (the Rust host's `dev_state::install`): asks the reactor for this app's key
// (`rune_web_dev_state_key`, 0 when the app set no `App.devState`), restores and clears a stored
// snapshot before the first frame, and saves on `__runeDevSave` / `pagehide`. Returns a dispose
// function, or `null` when the reactor has no dev state.
export function mountRuneDevState(wasm, { pathname = devStatePathname(), encoder = new TextEncoder(), decoder = new TextDecoder() } = {}) {
    if (typeof wasm?.rune_web_dev_state_key !== 'function') return null;
    const write = text => {
        const bytes = encoder.encode(text);
        const pointer = wasm.rune_web_buffer(bytes.length);
        if (bytes.length) new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
        return bytes.length;
    };
    const read = length => decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), length));
    const keyLength = wasm.rune_web_dev_state_key(write(pathname));
    if (!(keyLength > 0)) return null;
    const key = read(keyLength);
    if (!startupReactors.has(wasm.memory)) {
        const stored = takeDevState(key);
        if (stored !== undefined && stored.length <= maxEncodedBytes) wasm.rune_web_dev_state_restore?.(write(stored));
    }
    return installDevStateSave(() => {
        const length = wasm.rune_web_dev_state_save?.() ?? -1;
        if (length < 0) clearDevState(key);
        else writeDevState(key, length ? read(length) : '');
    });
}
