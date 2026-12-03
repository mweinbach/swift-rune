import assert from 'node:assert/strict';
import test from 'node:test';
import {
    clearDevState,
    devStatePathname,
    installDevStateSave,
    mountRuneDevState,
    takeDevState,
    writeDevState,
} from '../../Sources/Rune/Resources/Web/rune-web-dev-state.mjs';

// Mirrors upstream platform/web/dev_state.test.mjs (2f975a394) against the Swift reactor glue.

function fakeStorage({ failWrites = false } = {}) {
    const map = new Map();
    return {
        map,
        getItem: key => (map.has(key) ? map.get(key) : null),
        setItem: (key, value) => {
            if (failWrites) throw new Error('QuotaExceededError');
            map.set(key, String(value));
        },
        removeItem: key => { map.delete(key); },
    };
}

function withGlobals(storage, body) {
    const listeners = new Map();
    const saved = {
        sessionStorage: Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage'),
        addEventListener: globalThis.addEventListener,
        removeEventListener: globalThis.removeEventListener,
        location: Object.getOwnPropertyDescriptor(globalThis, 'location'),
    };
    Object.defineProperty(globalThis, 'sessionStorage', { value: storage, configurable: true, writable: true });
    globalThis.addEventListener = (name, fn) => { listeners.set(name, fn); };
    globalThis.removeEventListener = (name, fn) => { if (listeners.get(name) === fn) listeners.delete(name); };
    try {
        return body(listeners);
    } finally {
        if (saved.sessionStorage) Object.defineProperty(globalThis, 'sessionStorage', saved.sessionStorage);
        else delete globalThis.sessionStorage;
        if (saved.location) Object.defineProperty(globalThis, 'location', saved.location);
        else delete globalThis.location;
        globalThis.addEventListener = saved.addEventListener;
        globalThis.removeEventListener = saved.removeEventListener;
        delete globalThis.__runeDevSave;
    }
}

test('takeDevState reads once and clears; missing storage or keys are undefined', () => {
    const storage = fakeStorage();
    withGlobals(storage, () => {
        storage.setItem('k', 'AAEC');
        assert.equal(takeDevState('k'), 'AAEC');
        assert.equal(storage.map.has('k'), false, 'a snapshot is cleared on read so a bad one cannot crash-loop');
        assert.equal(takeDevState('k'), undefined);
    });
    withGlobals(undefined, () => {
        assert.equal(takeDevState('k'), undefined);
        assert.equal(writeDevState('k', 'x'), false);
        clearDevState('k');
    });
});

test('writeDevState clears a stale entry when the write throws', () => {
    const storage = fakeStorage({ failWrites: true });
    withGlobals(storage, () => {
        storage.map.set('k', 'old');
        assert.equal(writeDevState('k', 'new'), false);
        assert.equal(storage.map.has('k'), false);
    });
});

test('installDevStateSave shares one global hook and pagehide listener and removes both after the last dispose', () => {
    withGlobals(fakeStorage(), listeners => {
        let a = 0, b = 0;
        const disposeA = installDevStateSave(() => { a++; });
        const disposeB = installDevStateSave(() => { b++; throw new Error('one callback failing does not stop others'); });
        assert.equal(typeof globalThis.__runeDevSave, 'function');
        globalThis.__runeDevSave();
        listeners.get('pagehide')();
        assert.deepEqual([a, b], [2, 2]);
        disposeA();
        disposeA();
        assert.equal(typeof globalThis.__runeDevSave, 'function', 'hook stays while a callback remains');
        disposeB();
        assert.equal(globalThis.__runeDevSave, undefined);
        assert.equal(listeners.has('pagehide'), false);
    });
});

test('devStatePathname reads location.pathname and tolerates a missing location', () => {
    withGlobals(fakeStorage(), () => {
        Object.defineProperty(globalThis, 'location', { value: { pathname: '/docs/app' }, configurable: true });
        assert.equal(devStatePathname(), '/docs/app');
        Object.defineProperty(globalThis, 'location', { value: undefined, configurable: true });
        assert.equal(devStatePathname(), '');
    });
});

// A fake reactor exposing the Swift exports over a linear memory exchange buffer.
function fakeReactor({ key = 'rune.dev_state.v1:abc', saved = 'c2F2ZWQ=', withState = true } = {}) {
    const memory = new WebAssembly.Memory({ initial: 1 });
    const enc = new TextEncoder(), dec = new TextDecoder();
    const calls = { pathname: null, restored: null, saves: 0 };
    let next = saved;
    const out = text => { const bytes = enc.encode(text); new Uint8Array(memory.buffer, 0, bytes.length).set(bytes); return bytes.length; };
    const input = length => dec.decode(new Uint8Array(memory.buffer, 0, length));
    const wasm = {
        memory,
        rune_web_buffer: () => 0,
        rune_web_dev_state_key: length => { calls.pathname = input(length); return withState ? out(key) : 0; },
        rune_web_dev_state_restore: length => { calls.restored = input(length); return 1; },
        rune_web_dev_state_save: () => { calls.saves++; return next === null ? -1 : out(next); },
    };
    return { wasm, calls, setNext: value => { next = value; } };
}

test('mountRuneDevState restores a stored snapshot once, then saves on reload and clears on oversize', () => {
    const storage = fakeStorage();
    withGlobals(storage, listeners => {
        storage.setItem('rune.dev_state.v1:abc', 'AAEC');
        const { wasm, calls, setNext } = fakeReactor();
        const dispose = mountRuneDevState(wasm, { pathname: '/app' });
        assert.equal(calls.pathname, '/app');
        assert.equal(calls.restored, 'AAEC');
        assert.equal(storage.map.has('rune.dev_state.v1:abc'), false);
        globalThis.__runeDevSave();
        assert.equal(storage.getItem('rune.dev_state.v1:abc'), 'c2F2ZWQ=');
        setNext(null);
        listeners.get('pagehide')();
        assert.equal(storage.map.has('rune.dev_state.v1:abc'), false, 'an oversized snapshot clears the stale entry');
        dispose();
        assert.equal(globalThis.__runeDevSave, undefined);
    });
});

test('mountRuneDevState installs nothing without App.devState or an old reactor', () => {
    withGlobals(fakeStorage(), () => {
        assert.equal(mountRuneDevState(fakeReactor({ withState: false }).wasm, { pathname: '/' }), null);
        assert.equal(mountRuneDevState({}, { pathname: '/' }), null);
        assert.equal(globalThis.__runeDevSave, undefined);
    });
});

test('without a stored snapshot nothing is restored', () => {
    withGlobals(fakeStorage(), () => {
        const { wasm, calls } = fakeReactor();
        const dispose = mountRuneDevState(wasm, { pathname: '/' });
        assert.equal(calls.restored, null);
        dispose();
    });
});
