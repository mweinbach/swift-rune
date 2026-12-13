import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import {
    createHighlightLoader, createRuneHighlightImports, disposeRuneHighlights,
    validateHighlightHeader, validateHighlightModule,
} from '../../Sources/Rune/Resources/Web/rune-web-highlights.mjs';

const bytes = await readFile(new URL('../../scripts/highlights/highlights.wasm', import.meta.url));
const guest = await WebAssembly.compile(bytes);
const tick = () => new Promise(resolve => setImmediate(resolve));

function fixture() {
    const started = [];
    let ready = 0;
    const loader = createHighlightLoader(() => { ready++; }, (url, signal) => new Promise((resolve, reject) => {
        started.push({url, signal, resolve, reject});
    }));
    return {loader, started, get ready() { return ready; }};
}

test('first request starts one fetch and a successful load notifies once', async () => {
    const state = fixture();
    const {loader, started} = state;
    assert.equal(loader.url, 'highlights.wasm');
    assert.equal(loader.phase, 'unloaded');
    assert.equal(loader.request(), null);
    assert.equal(loader.request(), null);
    assert.equal(loader.phase, 'loading');
    await tick();
    assert.equal(started.length, 1);
    started[0].resolve(guest);
    await tick();
    assert.equal(loader.phase, 'ready');
    assert.equal(loader.request(), guest);
    assert.equal(state.ready, 1);
    loader.setURL('highlights.wasm ');
    loader.setURL('    ');
    assert.equal(loader.request(), guest);
    loader.setURL(' next.wasm ');
    assert.equal(loader.url, 'next.wasm');
    assert.equal(loader.phase, 'unloaded');
    assert.equal(started.length, 1);
});

test('a changed URL supersedes a pending attempt and ignores stale results', async () => {
    const state = fixture();
    const {loader, started} = state;
    loader.setURL('/first.wasm');
    loader.request();
    loader.setURL('/new.wasm');
    await tick();
    assert.deepEqual(started.map(a => a.url), ['/first.wasm', '/new.wasm']);
    assert.equal(started[0].signal.aborted, true);
    started[0].resolve(guest);
    await tick();
    assert.equal(loader.phase, 'loading');
    assert.equal(state.ready, 0);
    started[1].resolve(guest);
    await tick();
    assert.equal(loader.request(), guest);
    assert.equal(state.ready, 1);
});

test('failed loads are sticky until a new URL and disposal cancels notification', async () => {
    const state = fixture();
    const {loader, started} = state;
    loader.request();
    await tick();
    started[0].reject(Error('offline'));
    await tick();
    assert.equal(loader.phase, 'failed');
    loader.setURL('highlights.wasm');
    assert.equal(loader.request(), null);
    await tick();
    assert.equal(started.length, 1);
    loader.setURL('retry.wasm');
    loader.request();
    await tick();
    assert.equal(started.length, 2);
    loader.dispose();
    started[1].resolve(guest);
    await tick();
    assert.equal(loader.phase, 'disposed');
    assert.equal(loader.request(), null);
    assert.equal(state.ready, 0);
});

test('guest digest, import and export shapes and length boundaries', async () => {
    assert.equal(createHash('sha256').update(bytes).digest('hex'),
        'cf5fc4d83e7c1ddab19d163de096f787f87efe61504909aa469434f61ef51e2e');
    assert.equal(validateHighlightHeader(bytes), true);
    assert.equal(validateHighlightHeader(bytes.subarray(0, 7)), false);
    assert.equal(validateHighlightHeader(bytes.subarray(0, 8)), true);
    assert.equal(validateHighlightHeader(new Uint8Array(10)), false);
    const tooLarge = new Uint8Array(4 * 1024 * 1024 + 1);
    tooLarge.set(bytes.subarray(0, 8));
    assert.equal(validateHighlightHeader(tooLarge), false);
    assert.equal(validateHighlightHeader(tooLarge.subarray(1)), false);
    assert.equal(validateHighlightHeader(tooLarge.subarray(0, -1)), true);
    assert.equal(validateHighlightModule(guest), true);
    assert.equal(validateHighlightModule(await WebAssembly.compile(bytes.subarray(0, 8))), false);
    const bad = Buffer.from(bytes);
    bad.write('unknown', bad.indexOf('is_id_start'), 'ascii');
    assert.equal(validateHighlightModule(await WebAssembly.compile(bad)), false);
});

test('guest instances isolate memory, reject invalid ranges and become inert on disposal', async () => {
    const memory = new WebAssembly.Memory({initial: 4});
    let resolve;
    const ready = new Promise(r => { resolve = r; });
    const {highlights} = createRuneHighlightImports(() => memory, resolve);
    const url = URL.createObjectURL(new Blob([bytes], {type: 'application/wasm'}));
    try {
        const input = new TextEncoder().encode(url);
        const storage = new Uint8Array(memory.buffer);
        storage.set(input);
        assert.equal(highlights(0, 21, 0, 0, 0, 0, input.length), 0);
        assert.equal(highlights(0, 15), 0);
        await ready;
        const first = highlights(0, 15);
        const second = highlights(0, 15);
        assert.ok(first > 0 && second > first);
        assert.ok(highlights(first, 17) >= 65536);
        storage.set([77, 0, 0, 0], 10);
        assert.equal(highlights(first, 19, 42, 0, 0, 10, 4), 0);
        assert.equal(highlights(first, 20, 42, 0, 0, 14, 4), 0);
        assert.equal(storage[14], 77);
        assert.equal(highlights(second, 20, 42, 0, 0, 18, 4), 0);
        assert.notEqual(storage[18], 77);
        assert.ok(highlights(first, 19, -1, 0, 0, 10, 4) < 0);
        assert.ok(highlights(first, 20, 0, 0, 0, -2, 4) < 0);
        assert.equal(highlights(first, 16), 0);
        assert.ok(highlights(first, 17) < 0);
        disposeRuneHighlights(memory);
        assert.ok(highlights(second, 17) < 0);
        assert.equal(highlights(0, 15), 0);
    } finally {
        disposeRuneHighlights(memory);
        URL.revokeObjectURL(url);
    }
});
